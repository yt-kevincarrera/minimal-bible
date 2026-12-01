package dev.kevin.minimal_bible

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.Future
import javax.net.ssl.HttpsURLConnection

class UpdateDownloadService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val notifications get() = requireNotNull(getSystemService(NotificationManager::class.java))
    private var task: Future<*>? = null
    @Volatile private var generation = 0
    @Volatile private var connection: HttpsURLConnection? = null
    private var lastUpdate = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            START -> {
                val spec = Spec.from(intent) ?: return START_NOT_STICKY
                if (running) return START_REDELIVER_INTENT
                val previous = savedSpec(this)
                save(spec, "downloading")
                createChannel()
                running = true
                startForeground(NOTICE, notification(spec, "downloading"))
                emit(this)
                val token = ++generation
                task = executor.submit {
                    if (previous != null && previous.digest != spec.digest) part(this, previous.digest).delete()
                    runDownload(spec, token)
                }
                return START_REDELIVER_INTENT
            }
            PAUSE -> stopTransfer("paused")
            CANCEL -> stopTransfer("canceled")
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopTransfer("paused")
    }

    override fun onDestroy() {
        if (running) stopTransfer("paused", stop = false)
        super.onDestroy()
    }

    private fun stopTransfer(phase: String, stop: Boolean = true) {
        val spec = savedSpec(this)
        generation++
        task?.cancel(true)
        val activeConnection = connection
        if (activeConnection != null) Thread { activeConnection.disconnect() }.start()
        running = false
        if (spec != null) {
            save(spec, phase)
            if (phase == "canceled") {
                executor.submit {
                    part(this, spec.digest).delete()
                    main.post { emit(this) }
                }
            }
            emit(this)
        }
        removeForegroundNotice()
        if (phase == "canceled") notifications.cancel(NOTICE)
        if (phase == "paused" && spec != null) notify(spec, phase)
        if (stop) stopSelf()
    }

    private fun runDownload(spec: Spec, token: Int) {
        val file = part(this, spec.digest)
        file.parentFile?.mkdirs()
        var delay = 2000L
        while (generation == token && !Thread.currentThread().isInterrupted) {
            try {
                fetch(spec, file, token)
                checkActive(token)
                if (sha256(file, token) != spec.digest) {
                    file.delete()
                    end(spec, token, "failed")
                    return
                }
                end(spec, token, "ready")
                return
            } catch (_: InterruptedException) {
                return
            } catch (_: IOException) {
                postPhase(spec, token, "waiting")
                try {
                    Thread.sleep(delay)
                } catch (_: InterruptedException) {
                    return
                }
                delay = (delay * 2).coerceAtMost(60_000L)
            } catch (_: IllegalArgumentException) {
                end(spec, token, "failed")
                return
            }
        }
    }

    private fun fetch(spec: Spec, file: File, token: Int) {
        var received = file.length()
        if (received == spec.bytes) return
        if (received > spec.bytes) {
            file.delete()
            received = 0
        }
        try {
            val request = openDownload(URL(spec.url), received, token)
            when (val code = request.responseCode) {
                200 -> received = 0
                206 -> require(received > 0 && request.getHeaderField("Content-Range") ==
                    "bytes $received-${spec.bytes - 1}/${spec.bytes}")
                408, 429, in 500..599 -> throw IOException("HTTP $code")
                else -> throw IllegalArgumentException("HTTP $code")
            }
            checkActive(token)
            postPhase(spec, token, "downloading")
            request.inputStream.use { input ->
                RandomAccessFile(file, "rw").use { output ->
                    if (received == 0L) output.setLength(0L)
                    output.seek(received)
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        checkActive(token)
                        val size = input.read(buffer)
                        if (size < 0) break
                        checkActive(token)
                        require(received + size <= spec.bytes)
                        output.write(buffer, 0, size)
                        received += size
                        val now = SystemClock.elapsedRealtime()
                        if (now - lastUpdate >= 350L) {
                            lastUpdate = now
                            main.post {
                                if (generation == token) {
                                    emit(this)
                                    notify(spec, "downloading")
                                }
                            }
                        }
                    }
                    output.fd.sync()
                }
            }
            if (received != spec.bytes) throw IOException("Descarga interrumpida")
        } finally {
            connection?.disconnect()
            connection = null
        }
    }

    private fun openDownload(origin: URL, received: Long, token: Int): HttpsURLConnection {
        var current = origin
        repeat(4) { hop ->
            checkActive(token)
            val request = (current.openConnection() as HttpsURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = 25_000
                readTimeout = 25_000
                setRequestProperty("Accept-Encoding", "identity")
                if (received > 0) setRequestProperty("Range", "bytes=$received-")
            }
            connection = request
            if (request.responseCode !in listOf(301, 302, 303, 307, 308)) return request
            val location = requireNotNull(request.getHeaderField("Location"))
            val next = URL(current, location)
            require(hop < 3 && isReleaseRedirect(origin, next))
            request.disconnect()
            current = next
        }
        throw IllegalArgumentException("Demasiadas redirecciones")
    }

    private fun isReleaseRedirect(origin: URL, target: URL): Boolean {
        val repository = origin.path.split('/').take(4)
        return origin.host == "github.com" && origin.port in listOf(-1, 443) &&
            repository.size == 4 && repository.last() == "releases" &&
            target.protocol == "https" && target.port in listOf(-1, 443) &&
            target.userInfo == null &&
            (target.host == "release-assets.githubusercontent.com" ||
                (target.host == "github.com" && target.path.split('/').take(4) == repository))
    }

    private fun checkActive(token: Int) {
        if (generation != token || Thread.currentThread().isInterrupted) throw InterruptedException()
    }

    private fun sha256(file: File, token: Int): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                checkActive(token)
                val size = input.read(buffer)
                if (size < 0) break
                digest.update(buffer, 0, size)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun postPhase(spec: Spec, token: Int, phase: String) = main.post {
        if (generation == token) {
            save(spec, phase)
            emit(this)
            notify(spec, phase)
        }
    }

    private fun end(spec: Spec, token: Int, phase: String) = main.post {
        if (generation == token) {
            running = false
            save(spec, phase)
            removeForegroundNotice()
            emit(this)
            notify(spec, phase)
            stopSelf()
        }
    }

    private fun save(spec: Spec, phase: String) {
        prefs(this).edit().putString("digest", spec.digest).putString("url", spec.url)
            .putLong("bytes", spec.bytes).putString("phase", phase).apply()
    }

    @Suppress("DEPRECATION")
    private fun removeForegroundNotice() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else stopForeground(true)
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notifications.createNotificationChannel(
                NotificationChannel(CHANNEL, "Actualizaciones de La Biblia", NotificationManager.IMPORTANCE_LOW),
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun notify(spec: Spec, phase: String) {
        notifications.notify(NOTICE, notification(spec, phase))
    }

    private fun notification(spec: Spec, phase: String): Notification {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val content = PendingIntent.getActivity(this, NOTICE, intent, PendingIntent.FLAG_IMMUTABLE)
        val pct = (100 * part(this, spec.digest).length() / spec.bytes).coerceIn(0, 100).toInt()
        val active = phase == "downloading" || phase == "waiting"
        val notice = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Actualización de La Biblia")
            .setContentIntent(content)
            .setOnlyAlertOnce(true)
            .setOngoing(active)
            .setAutoCancel(!active)
            .setContentText(when (phase) {
                "ready" -> "Descarga lista para instalar"
                "paused" -> "Descarga en pausa · $pct %"
                "waiting" -> "Esperando conexión · $pct %"
                "failed" -> "No se pudo completar la descarga"
                else -> "$pct % descargado"
            })
        if (active) {
            notice.setProgress(100, pct, false)
                .addAction(android.R.drawable.ic_media_pause, "Pausar", pending(PAUSE, 1))
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Cancelar", pending(CANCEL, 2))
        }
        return notice.build()
    }

    private fun pending(action: String, code: Int): PendingIntent = PendingIntent.getService(
        this, code, Intent(this, UpdateDownloadService::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE,
    )

    private data class Spec(val digest: String, val url: String, val bytes: Long) {
        companion object {
            fun from(intent: Intent): Spec? {
                val digest = intent.getStringExtra("digest") ?: return null
                val url = intent.getStringExtra("url") ?: return null
                val bytes = intent.getLongExtra("bytes", 0)
                val parsed = runCatching { URL(url) }.getOrNull() ?: return null
                if (!digest.matches(Regex("[a-f0-9]{64}")) || parsed.protocol != "https" ||
                    parsed.host.isEmpty() || parsed.userInfo != null || bytes !in 1L..536870912L) return null
                return Spec(digest, url, bytes)
            }
        }
    }

    companion object {
        private const val START = "update.start"
        const val PAUSE = "update.pause"
        const val CANCEL = "update.cancel"
        private const val CHANNEL = "app-updates"
        private const val NOTICE = 410
        private val executor = Executors.newSingleThreadExecutor()
        private var running = false
        var onChanged: ((Map<String, Any?>) -> Unit)? = null

        private fun prefs(context: Context) = context.getSharedPreferences("app_update_transfer", MODE_PRIVATE)
        private fun part(context: Context, digest: String) = File(context.cacheDir, "app-updates/$digest.part")

        private fun savedSpec(context: Context): Spec? {
            val saved = prefs(context)
            return Spec.from(Intent()
                .putExtra("digest", saved.getString("digest", null))
                .putExtra("url", saved.getString("url", null))
                .putExtra("bytes", saved.getLong("bytes", 0)))
        }

        private fun emit(context: Context) { onChanged?.invoke(snapshot(context)) }

        fun snapshot(context: Context): Map<String, Any?> {
            val spec = savedSpec(context) ?: return emptyMap()
            val saved = prefs(context).getString("phase", null)
            val phase = if (!running && (saved == "downloading" || saved == "waiting")) "paused" else saved
            val received = if (phase == "canceled") 0L else part(context, spec.digest).length()
            return mapOf("phase" to phase, "digest" to spec.digest, "received" to received, "total" to spec.bytes)
        }

        fun start(context: Context, url: String, digest: String, bytes: Long) {
            val request = Intent(context, UpdateDownloadService::class.java).setAction(START)
                .putExtra("digest", digest).putExtra("url", url).putExtra("bytes", bytes)
            require(Spec.from(request) != null)
            ContextCompat.startForegroundService(context, request)
        }

        fun control(context: Context, action: String) {
            context.startService(Intent(context, UpdateDownloadService::class.java).setAction(action))
        }
    }
}

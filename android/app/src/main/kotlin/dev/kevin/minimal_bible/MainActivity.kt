package dev.kevin.minimal_bible

import android.Manifest
import android.app.UiModeManager
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.view.KeyEvent
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipFile

// Extiende AudioServiceActivity (subclase de FlutterActivity) para que la
// lectura en voz alta en segundo plano y los controles de la notificación
// funcionen aunque la app se relance desde la notificación.
class MainActivity : AudioServiceActivity() {
    private val channel = "minimal_bible/tts"
    private var tvChannel: MethodChannel? = null
    private var documentResult: MethodChannel.Result? = null
    private var exportContent: String? = null

    private fun isTelevision(): Boolean =
        (getSystemService(UI_MODE_SERVICE) as UiModeManager).currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature("android.hardware.type.television")

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val command = when (event.keyCode) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> "toggle"
            KeyEvent.KEYCODE_MEDIA_PLAY -> "play"
            KeyEvent.KEYCODE_MEDIA_PAUSE -> "pause"
            KeyEvent.KEYCODE_MEDIA_STOP -> "stop"
            KeyEvent.KEYCODE_MEDIA_NEXT -> "next"
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "previous"
            else -> null
        }
        if (isTelevision() && command != null && tvChannel != null) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                tvChannel?.invokeMethod("mediaKey", command)
            }
            return true // Foreground TV handles it once; background uses audio_service.
        }
        return super.dispatchKeyEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        tvChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "minimal_bible/tv")
        tvChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "isTelevision" -> result.success(isTelevision())
                "voiceStatus" -> voiceStatus(result)
                "exportBackup", "importBackup" -> {
                    if (documentResult != null) {
                        result.error("busy", "A file operation is already open", null)
                    } else {
                        val exporting = call.method == "exportBackup"
                        val intent = Intent(if (exporting) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE).setType("application/json")
                        if (exporting) intent.putExtra(Intent.EXTRA_TITLE, "LaBiblia-respaldo.json")
                        documentResult = result
                        exportContent = if (exporting) call.arguments as? String else null
                        try { startActivityForResult(intent, if (exporting) 50441 else 50442) }
                        catch (_: Exception) { documentResult = null; exportContent = null; result.error("no_picker", "No file picker available", null) }
                    }
                }
                "openVoiceSetup" -> {
                    val intents = listOf(
                        Intent("android.speech.tts.engine.INSTALL_TTS_DATA"),
                        Intent("com.android.settings.TTS_SETTINGS"),
                        Intent(Intent.ACTION_VIEW, android.net.Uri.parse("market://details?id=com.google.android.tts")),
                    )
                    var opened = false
                    for (intent in intents) {
                        try { startActivity(intent); opened = true; break } catch (_: Exception) { }
                    }
                    result.success(opened)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openTtsSettings" -> result.success(openTtsSettings())
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "minimal_bible/updates")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "transfer" -> result.success(UpdateDownloadService.snapshot(this))
                    "startDownload" -> {
                        try {
                            UpdateDownloadService.start(this,
                                requireNotNull(call.argument<String>("url")),
                                requireNotNull(call.argument<String>("digest")),
                                requireNotNull(call.argument<Number>("bytes")).toLong())
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                                !getPreferences(MODE_PRIVATE).getBoolean("update_notice_requested", false)) {
                                getPreferences(MODE_PRIVATE).edit().putBoolean("update_notice_requested", true).apply()
                                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 410)
                            }
                            result.success(null)
                        } catch (error: Exception) {
                            result.error("download_unavailable", error.message, null)
                        }
                    }
                    "pauseDownload", "cancelDownload" -> {
                        try {
                            UpdateDownloadService.control(this,
                                if (call.method == "pauseDownload") UpdateDownloadService.PAUSE
                                else UpdateDownloadService.CANCEL)
                            result.success(null)
                        } catch (error: Exception) {
                            result.error("download_control", error.message, null)
                        }
                    }
                    "installed" -> {
                        try {
                            result.success(installedApp())
                        } catch (error: Exception) {
                            result.error("installed_info", error.message, null)
                        }
                    }
                    "install" -> {
                        val path = call.argument<String>("path")
                        val version = call.argument<Number>("versionCode")?.toLong()
                        if (path == null || version == null) {
                            result.error("invalid_update", "Datos de actualización incompletos", null)
                        } else {
                            openUpdate(File(path), version, result)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "minimal_bible/update_progress")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    UpdateDownloadService.onChanged = { events.success(it) }
                    events.success(UpdateDownloadService.snapshot(this@MainActivity))
                }

                override fun onCancel(arguments: Any?) {
                    UpdateDownloadService.onChanged = null
                }
            })
    }

    private fun installedApp(): Map<String, Any> {
        val source = applicationInfo.sourceDir
        val bundledAbis = ZipFile(source).use { zip ->
            Build.SUPPORTED_ABIS.filter { zip.getEntry("lib/$it/libflutter.so") != null }
        }
        return mapOf(
            "path" to source,
            "versionCode" to versionCode(packageManager.getPackageInfo(packageName, 0)),
            "abis" to bundledAbis.ifEmpty { Build.SUPPORTED_ABIS.toList() },
        )
    }

    private fun openUpdate(file: File, version: Long, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                result.success("settings")
            } catch (error: Exception) {
                result.error("install_permission", error.message, null)
            }
            return
        }

        // Reading and verifying archive metadata can be slow on older phones and TVs.
        Thread {
            try {
                val apk = file.canonicalFile
                val directory = File(cacheDir, "app-updates").canonicalFile
                require(apk.parentFile == directory && apk.isFile && apk.extension == "apk")
                verifyUpdate(apk, version)
                runOnUiThread {
                    try {
                        val uri = FileProvider.getUriForFile(this, "$packageName.updates", apk)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        result.success("opened")
                    } catch (error: Exception) {
                        result.error("install_unavailable", error.message, null)
                    }
                }
            } catch (error: Exception) {
                runOnUiThread { result.error("invalid_update", error.message, null) }
            }
        }.start()
    }

    @Suppress("DEPRECATION")
    private fun verifyUpdate(file: File, expectedVersion: Long) {
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val installed = packageManager.getPackageInfo(packageName, flags)
        val candidate = requireNotNull(packageManager.getPackageArchiveInfo(file.path, flags)) {
            "No se pudo identificar la actualización"
        }
        require(candidate.packageName == packageName &&
            versionCode(candidate) == expectedVersion &&
            versionCode(candidate) > versionCode(installed)) {
            "La actualización no corresponde a esta aplicación"
        }
        val signingKeys = signatures(installed)
        require(signingKeys.isNotEmpty() &&
            (signingKeys == signatures(candidate) || rotatedFrom(candidate, signingKeys))) {
            "La firma de la actualización no coincide con la aplicación instalada"
        }
    }

    /**
     * Whether [candidate] carries a signing lineage that includes the [installed] key, so it
     * replaces that key with a newer one. Android checks the lineage again when it installs.
     */
    private fun rotatedFrom(candidate: PackageInfo, installed: Set<Signature>): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        val info = candidate.signingInfo ?: return false
        if (info.hasMultipleSigners() || !info.hasPastSigningCertificates()) return false
        return info.signingCertificateHistory.orEmpty().toSet().containsAll(installed)
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signatures(info: PackageInfo) =
        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.signingInfo?.apkContentsSigners
        else info.signatures)?.toSet().orEmpty()

    @Deprecated("Platform activity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 50441 && requestCode != 50442) return
        val result = documentResult ?: return
        val content = exportContent
        documentResult = null; exportContent = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) { result.success(null); return }
        try {
            if (requestCode == 50441) {
                val stream = contentResolver.openOutputStream(uri, "wt") ?: error("Destination unavailable")
                stream.bufferedWriter(Charsets.UTF_8).use { it.write(content ?: error("Missing backup")) }
                result.success(true)
            } else {
                val stream = contentResolver.openInputStream(uri) ?: error("File unavailable")
                val bytes = java.io.ByteArrayOutputStream()
                stream.use { input ->
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (bytes.size() + count > 5 * 1024 * 1024) error("Backup exceeds size limit")
                        bytes.write(buffer, 0, count)
                    }
                }
                result.success(bytes.toString("UTF-8"))
            }
        } catch (_: Exception) { result.error("file_error", "Could not read or write backup", null) }
    }

    private fun voiceStatus(result: MethodChannel.Result) {
        val engines = packageManager.queryIntentServices(Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE), 0)
        if (engines.isEmpty()) {
            result.success(mapOf("status" to "missing_engine"))
            return
        }
        val handler = Handler(Looper.getMainLooper())
        var completed = false
        var tts: TextToSpeech? = null
        fun finish(value: Map<String, Any>) {
            if (completed) return
            completed = true
            tts?.shutdown()
            result.success(value)
        }
        val preferred = Settings.Secure.getString(contentResolver, "tts_default_synth")
        val engine = engines.firstOrNull { it.serviceInfo.packageName == preferred }?.serviceInfo?.packageName
            ?: engines.first().serviceInfo.packageName
        tts = TextToSpeech(this, { status -> handler.post {
            if (completed) return@post
            if (status != TextToSpeech.SUCCESS) {
                finish(mapOf("status" to "error")); return@post
            }
            val spanish = tts?.voices.orEmpty().filter { it.locale.language == "es" }
            val local = spanish.firstOrNull { !it.isNetworkConnectionRequired &&
                !it.features.orEmpty().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) }
            if (local != null) finish(mapOf("status" to "ready", "engine" to engine,
                "name" to local.name, "locale" to local.locale.toLanguageTag()))
            else finish(mapOf("status" to if (spanish.isEmpty()) "missing_voice" else "network_voice"))
        } }, engine)
        handler.postDelayed({ finish(mapOf("status" to "error")) }, 10000)
    }

    // Abre, en orden de preferencia: la descarga de datos de voz, la pantalla
    // de "Texto a voz", o los ajustes generales. Devuelve true si abrió algo.
    private fun openTtsSettings(): Boolean {
        val candidates = listOf(
            Intent("android.speech.tts.engine.INSTALL_TTS_DATA"),
            Intent("com.android.settings.TTS_SETTINGS"),
            Intent(Settings.ACTION_SETTINGS),
        )
        for (intent in candidates) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {
                // Prueba el siguiente.
            }
        }
        return false
    }
}

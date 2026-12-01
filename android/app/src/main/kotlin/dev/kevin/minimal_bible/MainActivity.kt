package dev.kevin.minimal_bible

import android.Manifest

import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
        require(signingKeys.isNotEmpty() && signingKeys == signatures(candidate)) {
            "La firma de la actualización no coincide con la aplicación instalada"
        }
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signatures(info: PackageInfo) =
        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.signingInfo?.apkContentsSigners
        else info.signatures)?.toSet().orEmpty()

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

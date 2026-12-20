package com.example.securemesh_client

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.pm.PackageManager
import android.content.Context
import android.content.IntentFilter
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val nearbyProbe by lazy { NearbyProbe(this) }
    private val archivePicker by lazy { ProfileArchivePicker(this) }
    private val clipboardPhoto by lazy { ClipboardPhoto(this) }
    private val passkeys by lazy { AccountPasskeys(this) }
    private val biometrics by lazy { ProfileBiometrics(this) }
    private val notifications by lazy { MessageNotifications(this) }
    private val backgroundSync by lazy {
        BackgroundSync(this) { vaultEvents?.invokeMethod("syncStopped", null) }
    }
    private var vaultEvents: MethodChannel? = null
    private val screenOff = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                nearbyProbe.cancel()
                if (!BackgroundSync.running && !BackgroundSync.isStarting()) {
                    vaultEvents?.invokeMethod("lock", null)
                }
            }
        }
    }
    private val exportRequest = 47291
    private var pending: Pair<ByteArray, MethodChannel.Result>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Launchers can render a live surface in Overview even when persisted
        // task snapshots are disabled. Protect the window before Flutter draws.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        vaultEvents = MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/vault-events")
        val screenFilter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(screenOff, screenFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(screenOff, screenFilter)
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/nearby-support").setMethodCallHandler { call, result ->
            when (call.method) {
                "startProbe" -> nearbyProbe.start(result)
                "stopProbe" -> { nearbyProbe.cancel(); result.success(null) }
                "hardware" -> result.success(mapOf(
                    "ble" to packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE),
                    "wifiDirect" to packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT),
                    "wifiAware" to packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_AWARE),
                ))
                else -> result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/passkeys").setMethodCallHandler(passkeys::handle)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/profile-archive").setMethodCallHandler(archivePicker::handle)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/clipboard-photo").setMethodCallHandler(clipboardPhoto::read)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/message_notifications").setMethodCallHandler(notifications::handle)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/profile_biometrics")
            .setMethodCallHandler(biometrics::handle)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/background_sync")
            .setMethodCallHandler(backgroundSync::handle)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/attachment-export")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name")
                if (bytes == null || bytes.size !in 1..(4 * 1024 * 1024) || name.isNullOrBlank() || pending != null) {
                    result.error("EXPORT_UNAVAILABLE", null, null)
                    return@setMethodCallHandler
                }
                pending = Pair(bytes, result)
                try {
                    startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, name)
                    }, exportRequest)
                } catch (_: Exception) {
                    pending = null
                    bytes.fill(0)
                    result.error("EXPORT_UNAVAILABLE", null, null)
                }
            }
    }

    @Deprecated("FlutterActivity uses the activity-result compatibility API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == ProfileArchivePicker.requestCode) {
            archivePicker.returned(resultCode, data?.data)
            return
        }
        if (requestCode != exportRequest) return
        val (bytes, result) = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            bytes.fill(0)
            result.success(false)
            return
        }
        Thread {
            try {
                require(uri.scheme == "content")
                val output = contentResolver.openOutputStream(uri, "wt") ?: error("No output")
                output.use { it.write(bytes) }
                runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                runOnUiThread { result.error("EXPORT_FAILED", null, null) }
            } finally {
                bytes.fill(0)
            }
        }.start()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == NearbyProbe.permissionRequest) nearbyProbe.permissionReturned()
        if (requestCode == MessageNotifications.permissionRequest) notifications.permissionReturned()
    }

    override fun onDestroy() {
        pending?.let { (bytes, result) ->
            bytes.fill(0)
            result.success(false)
        }
        pending = null
        archivePicker.cancel()
        stopService(Intent(this, BackgroundSyncService::class.java))
        BackgroundSync.running = false
        BackgroundSync.starting = false
        BackgroundSync.startingAt = 0L
        BackgroundSync.onStopped = null
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        nearbyProbe.resume()
    }

    override fun onPause() {
        nearbyProbe.pause()
        super.onPause()
    }

    override fun onStop() {
        nearbyProbe.cancel()
        clipboardPhoto.cancel()
        biometrics.cancel()
        super.onStop()
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        nearbyProbe.cancel()
        passkeys.cancel()
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/nearby-support").setMethodCallHandler(null)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/passkeys").setMethodCallHandler(null)
        unregisterReceiver(screenOff)
        vaultEvents = null
        archivePicker.cancel()
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/profile-archive").setMethodCallHandler(null)
        clipboardPhoto.cancel()
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/clipboard-photo").setMethodCallHandler(null)
        biometrics.cancel()
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/profile_biometrics")
            .setMethodCallHandler(null)
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/attachment-export")
            .setMethodCallHandler(null)
        notifications.detach()
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/message_notifications").setMethodCallHandler(null)
        stopService(Intent(this, BackgroundSyncService::class.java))
        BackgroundSync.running = false
        BackgroundSync.starting = false
        BackgroundSync.startingAt = 0L
        BackgroundSync.onStopped = null
        MethodChannel(engine.dartExecutor.binaryMessenger, "securemesh/background_sync").setMethodCallHandler(null)
        super.cleanUpFlutterEngine(engine)
    }
}

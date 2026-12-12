package com.example.securemesh_client

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel

/** Explicit foreground interoperability probe. Never retain device addresses or scan records. */
internal class NearbyProbe(private val activity: Activity) {
    companion object {
        const val permissionRequest = 48127
        private const val durationMs = 10_000
        private val service = ParcelUuid.fromString("89ecf924-e3e8-4972-a375-64c1fa662956")
        private val permissions = arrayOf(Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)
    }

    private val handler = Handler(Looper.getMainLooper())
    private var resumed = false
    private var requesting = false
    private var pending: MethodChannel.Result? = null
    private var session: Session? = null

    fun start(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)) {
            result.success("unsupported")
            return
        }
        if (requesting || pending != null) {
            result.success("busy")
            return
        }
        if (!resumed) {
            result.success("interrupted")
            return
        }
        pending = result
        if (permitted()) begin()
        else {
            requesting = true
            try {
                activity.requestPermissions(permissions, permissionRequest)
            } catch (_: RuntimeException) {
                requesting = false
                finish("unavailable")
            }
        }
    }

    private fun permitted() = permissions.all {
        activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    fun permissionReturned() {
        requesting = false
        if (pending == null) return
        if (!permitted()) finish("denied") else if (resumed) begin()
    }

    fun resume() {
        resumed = true
        if (pending != null && !requesting && session == null) begin()
    }

    fun pause() {
        resumed = false
        // Android's permission sheet pauses the activity. No radio is active yet.
        if (session != null) cancel()
    }

    fun cancel() = finish("interrupted")

    private fun finish(outcome: String) {
        val result = pending ?: return
        pending = null
        val old = session
        session = null
        old?.stop()
        result.success(outcome)
    }

    @SuppressLint("MissingPermission")
    private fun begin() {
        try {
            val manager = activity.getSystemService(BluetoothManager::class.java) ?: return finish("unsupported")
            val adapter = manager.adapter
            if (adapter == null) return finish("unsupported")
            if (!adapter.isEnabled) return finish("bluetoothOff")
            val scanner = adapter.bluetoothLeScanner ?: return finish("unavailable")
            val advertiser = adapter.bluetoothLeAdvertiser ?: return finish("unsupported")
            val next = Session(adapter, scanner, advertiser)
            session = next
            next.start(manager)
        } catch (_: SecurityException) {
            finish("denied")
        } catch (_: RuntimeException) {
            finish("unavailable")
        }
    }

    @SuppressLint("MissingPermission")
    private inner class Session(
        private val adapter: BluetoothAdapter,
        private val scanner: BluetoothLeScanner,
        private val advertiser: BluetoothLeAdvertiser,
    ) {
        private val startedAtNanos = SystemClock.elapsedRealtimeNanos()
        private var advertised = false
        private var found = false
        private var exchanged = false
        private val gatt = NearbyGatt(activity, handler, service.uuid,
            ready = { startDiscovery() },
            exchanged = { exchanged = true },
            failed = { finish("unavailable") })
        private val deadline = Runnable {
            if (session === this) {
                val outcome = try {
                    when {
                        !permitted() -> "denied"
                        !adapter.isEnabled -> "bluetoothOff"
                        !advertised -> "unavailable"
                        exchanged -> "exchanged"
                        found -> "found"
                        else -> "timeout"
                    }
                } catch (_: SecurityException) {
                    "denied"
                }
                finish(outcome)
            }
        }
        private val scan = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                if (session === this@Session && result.timestampNanos >= startedAtNanos &&
                    result.scanRecord?.serviceUuids?.contains(service) == true) {
                    found = true
                    if (result.isConnectable) {
                        try { gatt.connect(result.device) }
                        catch (_: SecurityException) { finish("denied") }
                        catch (_: RuntimeException) { finish("unavailable") }
                    }
                }
            }

            override fun onScanFailed(errorCode: Int) {
                if (session === this@Session) finish("unavailable")
            }
        }
        private val advertise = object : AdvertiseCallback() {
            override fun onStartSuccess(settings: AdvertiseSettings) {
                if (session === this@Session) advertised = true
                else runCatching { advertiser.stopAdvertising(this) }
            }

            override fun onStartFailure(errorCode: Int) {
                if (session === this@Session) finish("unavailable")
            }
        }

        fun start(manager: BluetoothManager) {
            handler.postDelayed(deadline, durationMs.toLong())
            gatt.open(manager)
        }

        private fun startDiscovery() {
            val filter = ScanFilter.Builder().setServiceUuid(service).build()
            scanner.startScan(listOf(filter), ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scan)
            if (session !== this) return
            advertiser.startAdvertising(AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                .setConnectable(true).setTimeout(durationMs).build(),
                AdvertiseData.Builder().addServiceUuid(service)
                    .setIncludeDeviceName(false).setIncludeTxPowerLevel(false).build(), advertise)
        }

        fun stop() {
            handler.removeCallbacks(deadline)
            gatt.close()
            runCatching { scanner.stopScan(scan) }
            runCatching { advertiser.stopAdvertising(advertise) }
        }
    }
}

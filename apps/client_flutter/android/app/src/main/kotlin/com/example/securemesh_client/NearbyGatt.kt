package com.example.securemesh_client

import android.annotation.SuppressLint
import android.bluetooth.*
import android.content.Context
import android.os.Build
import android.os.Handler
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID

/** One foreground diagnostic session. All radio state is owned by the main looper. */
@SuppressLint("MissingPermission")
@Suppress("DEPRECATION")
internal class NearbyGatt(
    private val context: Context,
    private val handler: Handler,
    private val serviceId: UUID,
    private val ready: () -> Unit,
    private val exchanged: () -> Unit,
    private val failed: () -> Unit,
) {
    private val valueId = UUID.fromString("5b574fa0-f252-4be8-8ee3-383a6c5877af")
    private val random = SecureRandom()
    private var server: BluetoothGattServer? = null
    private var client: BluetoothGatt? = null
    private var peer: BluetoothDevice? = null
    private var challenge: ByteArray? = null
    private var attempted = false
    private var closed = false

    // The public transform distinguishes a peer response from an unrelated write.
    // It authenticates neither a person nor a device.
    private fun response(bytes: ByteArray) =
        MessageDigest.getInstance("SHA-256").digest(bytes).copyOf(16)

    private fun dispatch(action: () -> Unit) {
        handler.post {
            if (!closed) {
                try { action() } catch (_: RuntimeException) { failed() }
            }
        }
    }

    private val peripheral = object : BluetoothGattServerCallback() {
        override fun onServiceAdded(status: Int, service: BluetoothGattService) = dispatch {
            if (status == BluetoothGatt.GATT_SUCCESS && service.uuid == serviceId) ready() else failed()
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) = dispatch {
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                if (peer == null) peer = device
                else if (peer != device) server?.cancelConnection(device)
            } else if (peer == device) {
                peer = null
                challenge = null
            }
        }

        override fun onCharacteristicReadRequest(device: BluetoothDevice, id: Int,
            offset: Int, characteristic: BluetoothGattCharacteristic) = dispatch {
            if (peer == device && characteristic.uuid == valueId && offset == 0) {
                val bytes = ByteArray(16).also(random::nextBytes)
                challenge = if (server?.sendResponse(device, id, BluetoothGatt.GATT_SUCCESS, 0, bytes) == true)
                    bytes else null
            } else server?.sendResponse(device, id, BluetoothGatt.GATT_FAILURE, 0, null)
        }

        override fun onCharacteristicWriteRequest(device: BluetoothDevice, id: Int,
            characteristic: BluetoothGattCharacteristic, preparedWrite: Boolean,
            responseNeeded: Boolean, offset: Int, value: ByteArray) = dispatch {
            val nonce = challenge
            val valid = peer == device && characteristic.uuid == valueId && !preparedWrite &&
                responseNeeded && offset == 0 && value.size == 16 && nonce != null &&
                response(nonce).contentEquals(value)
            if (peer == device) challenge = null
            if (responseNeeded) {
                val status = if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE
                if (server?.sendResponse(device, id, status, 0, null) == true && valid) exchanged()
            }
        }

        override fun onExecuteWrite(device: BluetoothDevice, id: Int, execute: Boolean) = dispatch {
            server?.sendResponse(device, id, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, null)
            Unit
        }
    }

    fun open(manager: BluetoothManager) {
        val endpoint = manager.openGattServer(context, peripheral) ?: return failed()
        server = endpoint
        val service = BluetoothGattService(serviceId, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(BluetoothGattCharacteristic(valueId,
            BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_WRITE,
            BluetoothGattCharacteristic.PERMISSION_READ or BluetoothGattCharacteristic.PERMISSION_WRITE))
        if (!endpoint.addService(service)) failed()
    }

    private val central = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) = dispatch {
            if (client == gatt) {
                if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED)
                    closeClient()
                else if (newState == BluetoothProfile.STATE_CONNECTED && !gatt.discoverServices()) closeClient()
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) = dispatch {
            if (client == gatt) {
                val characteristic = gatt.getService(serviceId)?.getCharacteristic(valueId)
                if (status != BluetoothGatt.GATT_SUCCESS || characteristic == null ||
                    !gatt.readCharacteristic(characteristic)) closeClient()
            }
        }

        override fun onCharacteristicRead(gatt: BluetoothGatt, c: BluetoothGattCharacteristic,
            value: ByteArray, status: Int) = read(gatt, c, value, status)

        @Deprecated("API 31 and 32")
        override fun onCharacteristicRead(gatt: BluetoothGatt, c: BluetoothGattCharacteristic,
            status: Int) = read(gatt, c, c.value ?: byteArrayOf(), status)

        private fun read(gatt: BluetoothGatt, c: BluetoothGattCharacteristic, bytes: ByteArray,
            status: Int) = dispatch {
            if (client != gatt) return@dispatch
            if (status != BluetoothGatt.GATT_SUCCESS || c.uuid != valueId || bytes.size != 16)
                return@dispatch closeClient()
            val reply = response(bytes)
            val writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
            val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                gatt.writeCharacteristic(c, reply, writeType) == BluetoothStatusCodes.SUCCESS
            } else {
                c.writeType = writeType
                c.value = reply
                gatt.writeCharacteristic(c)
            }
            if (!started) closeClient()
        }

        override fun onCharacteristicWrite(gatt: BluetoothGatt, c: BluetoothGattCharacteristic,
            status: Int) = dispatch {
            if (client == gatt) {
                if (status == BluetoothGatt.GATT_SUCCESS && c.uuid == valueId) exchanged()
                closeClient()
            }
        }
    }

    fun connect(device: BluetoothDevice) {
        if (closed || attempted) return
        attempted = true
        client = device.connectGatt(context, false, central, BluetoothDevice.TRANSPORT_LE)
    }

    private fun closeClient() {
        val old = client ?: return
        client = null
        try { old.disconnect() } finally { old.close() }
    }

    fun close() {
        closed = true
        runCatching { closeClient() }
        val endpoint = server
        peer?.let { runCatching { endpoint?.cancelConnection(it) } }
        runCatching { endpoint?.close() }
        server = null
        peer = null
        challenge = null
    }
}

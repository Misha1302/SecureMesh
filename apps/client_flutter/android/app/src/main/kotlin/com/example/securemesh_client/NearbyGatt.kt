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
    private val framedId = UUID.fromString("21314db1-9c46-4c25-a90d-aa300403c4db")
    private val diagnosticIds = setOf(valueId, framedId)
    private var selectedId: UUID? = null
    private var fragments: NearbyFrames? = null
    private var outgoing: ByteArray? = null
    private var sent = 0
    private var challengeId: UUID? = null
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

    private fun longResponse(bytes: ByteArray) = MessageDigest.getInstance("SHA-512").digest(bytes)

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
                fragments = null
            }
        }

        override fun onCharacteristicReadRequest(device: BluetoothDevice, id: Int,
            offset: Int, characteristic: BluetoothGattCharacteristic) = dispatch {
            if (peer == device && characteristic.uuid in diagnosticIds && offset == 0) {
                val bytes = ByteArray(16).also(random::nextBytes)
                challengeId = characteristic.uuid
                fragments = if (characteristic.uuid == framedId) NearbyFrames(64) else null
                challenge = if (server?.sendResponse(device, id, BluetoothGatt.GATT_SUCCESS, 0, bytes) == true)
                    bytes else null
            } else server?.sendResponse(device, id, BluetoothGatt.GATT_FAILURE, 0, null)
        }

        override fun onCharacteristicWriteRequest(device: BluetoothDevice, id: Int,
            characteristic: BluetoothGattCharacteristic, preparedWrite: Boolean,
            responseNeeded: Boolean, offset: Int, value: ByteArray) = dispatch {
            val nonce = challenge
            val framed = fragments
            var complete = false
            val valid = if (peer != device || nonce == null || characteristic.uuid != challengeId ||
                preparedWrite || !responseNeeded || offset != 0) false
            else if (characteristic.uuid == framedId) {
                if (framed == null || !framed.append(value)) false
                else {
                    complete = framed.complete()
                    !complete || framed.result().contentEquals(longResponse(nonce))
                }
            } else {
                complete = true
                response(nonce).contentEquals(value)
            }
            val status = if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE
            val acknowledged = responseNeeded && server?.sendResponse(device, id, status, 0, null) == true
            if (peer == device && (!valid || !acknowledged || complete)) {
                challenge = null
                fragments = null
            }
            if (acknowledged && valid && complete) exchanged()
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
        for (id in listOf(valueId, framedId)) service.addCharacteristic(BluetoothGattCharacteristic(id,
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
                val service = gatt.getService(serviceId)
                val characteristic = service?.getCharacteristic(framedId) ?: service?.getCharacteristic(valueId)
                selectedId = characteristic?.uuid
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
            if (status != BluetoothGatt.GATT_SUCCESS || c.uuid != selectedId || outgoing != null || bytes.size != 16)
                return@dispatch closeClient()
            outgoing = if (c.uuid == framedId) longResponse(bytes) else response(bytes)
            sent = 0
            writeNext(gatt, c)
        }

        private fun writeNext(gatt: BluetoothGatt, c: BluetoothGattCharacteristic) {
            val payload = outgoing ?: return closeClient()
            val reply = if (c.uuid == framedId) NearbyFrames.fragment(payload, sent) else payload
            sent += if (c.uuid == framedId) reply.size - 1 else reply.size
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
                val payload = outgoing
                if (status != BluetoothGatt.GATT_SUCCESS || payload == null ||
                    c.uuid != selectedId) return@dispatch closeClient()
                if (sent < payload.size) writeNext(gatt, c)
                else {
                    exchanged()
                    closeClient()
                }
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
        outgoing = null
        selectedId = null
        sent = 0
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
        fragments = null
        challenge = null
    }
}

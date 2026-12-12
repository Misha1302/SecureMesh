package com.example.securemesh_client;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothStatusCodes;
import android.os.Build;
import android.os.SystemClock;
import java.util.UUID;

/** One opaque transfer on a connected link whose peer the caller has authenticated. */
@SuppressLint("MissingPermission")
@SuppressWarnings("deprecation")
final class NearbyGattWire {
    static final UUID CHARACTERISTIC = UUID.fromString("ace10c14-ce41-4935-9d6f-4f2dc3a65538");
    private static final long TIMEOUT_MS = 60_000;

    private NearbyGattWire() {}

    static BluetoothGattCharacteristic characteristic() {
        return new BluetoothGattCharacteristic(CHARACTERISTIC,
                BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE);
    }

    static final class Central {
        private final BluetoothGatt connection;
        private final BluetoothGattCharacteristic target;
        private final long deadline = SystemClock.elapsedRealtime() + TIMEOUT_MS;
        private byte[] packet;
        private int submitted;
        private boolean started;
        private boolean transportComplete;

        Central(BluetoothGatt connection, BluetoothGattCharacteristic target) {
            if (!CHARACTERISTIC.equals(target.getUuid())) throw new IllegalArgumentException("Wrong Nearby characteristic");
            this.connection = connection;
            this.target = target;
        }

        boolean start(byte[] sealedPacket) {
            if (started || sealedPacket == null || !NearbySealedFrames.validLength(sealedPacket.length) ||
                    SystemClock.elapsedRealtime() >= deadline) return false;
            started = true;
            packet = sealedPacket.clone();
            return writeNext();
        }

        private boolean writeNext() {
            byte[] frame = NearbySealedFrames.fragment(packet, submitted);
            int writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT;
            boolean accepted;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                accepted = connection.writeCharacteristic(target, frame, writeType) == BluetoothStatusCodes.SUCCESS;
            } else {
                target.setWriteType(writeType);
                target.setValue(frame);
                accepted = connection.writeCharacteristic(target);
            }
            if (!accepted) {
                cancel();
                return false;
            }
            submitted += NearbySealedFrames.dataSize(frame);
            return true;
        }

        boolean onWrite(BluetoothGatt source, BluetoothGattCharacteristic characteristic, int status) {
            if (source != connection || characteristic != target || packet == null) return false;
            if (status != BluetoothGatt.GATT_SUCCESS || SystemClock.elapsedRealtime() >= deadline) {
                cancel();
                return false;
            }
            if (submitted < packet.length) return writeNext();
            packet = null;
            transportComplete = true;
            return true;
        }

        // An ATT reply acknowledges a write only. Never settle an outgoing chat here.
        boolean transportComplete() { return transportComplete; }

        void cancel() {
            started = true;
            packet = null;
        }
    }

    static final class Peripheral {
        private final BluetoothGattServer server;
        private final BluetoothDevice peer;
        private final long deadline = SystemClock.elapsedRealtime() + TIMEOUT_MS;
        private final NearbySealedFrames receiver = new NearbySealedFrames();

        Peripheral(BluetoothGattServer server, BluetoothDevice peer) {
            this.server = server;
            this.peer = peer;
        }

        boolean onWrite(BluetoothDevice source, int requestId, BluetoothGattCharacteristic characteristic,
                boolean preparedWrite, boolean responseNeeded, int offset, byte[] value) {
            if (!CHARACTERISTIC.equals(characteristic.getUuid())) return false;
            boolean samePeer = peer.equals(source);
            boolean valid = samePeer && !preparedWrite && responseNeeded && offset == 0 &&
                    SystemClock.elapsedRealtime() < deadline && receiver.append(value);
            boolean acknowledged = responseNeeded && server.sendResponse(source, requestId,
                    valid ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_FAILURE, 0, null);
            if (samePeer && (!valid || !acknowledged)) cancel();
            return valid && acknowledged;
        }

        // The caller must pass the opaque packet to the bound Rust receive operation.
        byte[] take() {
            if (SystemClock.elapsedRealtime() >= deadline) cancel();
            return receiver.take();
        }

        void cancel() { receiver.close(); }
    }
}

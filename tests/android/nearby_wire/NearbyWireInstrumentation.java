package com.example.securemesh_client;

import android.app.Activity;
import android.app.Instrumentation;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Context;
import android.content.Intent;
import android.os.*;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.List;
import java.util.Random;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Exercises the connected write adapter on two disposable Android guests. */
public final class NearbyWireInstrumentation extends Instrumentation {
    private static final UUID SERVICE = UUID.fromString("62ed08fe-0437-4a2d-b695-d54e4c71123f");
    private static final UUID HANDSHAKE = UUID.fromString("94bad187-85b5-48f2-a4e3-1d913da406b5");
    private enum Phase { HELLO, CHALLENGE, RESPONSE, SEALED }
    private final Handler main = new Handler(Looper.getMainLooper());
    private final CountDownLatch done = new CountDownLatch(1);
    private final AtomicReference<String> outcome = new AtomicReference<>();
    private final byte[] expected = new byte[512];
    private String role;
    private boolean bridge;
    private File exchange;
    private BluetoothLeAdvertiser advertiser;
    private BluetoothLeScanner scanner;
    private BluetoothGattServer server;
    private BluetoothGatt connection;
    private BluetoothDevice peer;
    private BluetoothGattCharacteristic writeTarget;
    private BluetoothGattCharacteristic readTarget;
    private NearbyGattWire.Peripheral peripheral;
    private NearbyGattWire.Central central;
    private Phase phase = Phase.HELLO;

    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        role = args.getString("role");
        bridge = "1".equals(args.getString("bridge"));
        start();
    }

    @Override public void onStart() {
        Bundle result = new Bundle();
        try {
            Context target = getTargetContext();
            exchange = new File(target.getCacheDir(), "nearby-wire-test");
            if (bridge && !exchange.isDirectory()) throw new IOException("Bridge fixture directory missing");
            Context radioContext = bridge ? target : startActivitySync(target.getPackageManager()
                    .getLaunchIntentForPackage(target.getPackageName()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            new Random(7021).nextBytes(expected);
            expected[0] = 1;
            BluetoothManager manager = radioContext.getSystemService(BluetoothManager.class);
            runOnMainSync(() -> {
                try {
                    if ("server".equals(role)) listen(manager, radioContext);
                    else if ("client".equals(role)) scan(manager, radioContext);
                    else end("invalid role");
                } catch (RuntimeException error) { end(error.getClass().getSimpleName()); }
            });
            if (!done.await(bridge ? 120 : 50, TimeUnit.SECONDS)) end("timeout");
            runOnMainSync(this::close);
            result.putString("role", role);
            result.putString("outcome", outcome.get());
            finish("ok".equals(outcome.get()) ? Activity.RESULT_OK : Activity.RESULT_CANCELED, result);
        } catch (Throwable error) {
            result.putString("failure", error.toString());
            finish(Activity.RESULT_CANCELED, result);
        }
    }

    private void end(String status) {
        if (outcome.compareAndSet(null, status)) done.countDown();
    }

    private void close() {
        if (scanner != null) scanner.stopScan(scanCallback);
        if (advertiser != null) advertiser.stopAdvertising(advertiseCallback);
        if (connection != null) connection.close();
        if (server != null) server.close();
        if (peripheral != null) peripheral.cancel();
        if (central != null) central.cancel();
    }

    private void save(String name, byte[] bytes) throws IOException {
        File temporary = new File(exchange, name + ".tmp");
        Files.write(temporary.toPath(), bytes);
        if (!temporary.renameTo(new File(exchange, name))) throw new IOException("Bridge write failed");
    }

    private void waitForInput() {
        if (outcome.get() != null) return;
        String path;
        switch (phase) {
            case HELLO: path = "read-hello"; break;
            case CHALLENGE: path = "challenge"; break;
            case RESPONSE: path = "read-response"; break;
            default: path = "outgoing";
        }
        File input = new File(exchange, path);
        if (!input.isFile()) {
            main.postDelayed(this::waitForInput, 50);
            return;
        }
        try {
            if (phase == Phase.HELLO || phase == Phase.RESPONSE) {
                if (!connection.readCharacteristic(readTarget)) end("start bridge read");
            } else {
                if (!NearbySealedFrames.validLength((int) input.length())) { end("bridge write length"); return; }
                central = new NearbyGattWire.Central(connection, writeTarget);
                if (!central.start(Files.readAllBytes(input.toPath()))) end("start bridge write");
            }
        } catch (IOException error) { end("bridge input"); }
    }

    private void sendHandshake(BluetoothDevice device, int id, int offset, BluetoothGattCharacteristic attribute) {
        if (!device.equals(peer) || !HANDSHAKE.equals(attribute.getUuid()) || offset != 0 ||
                (phase != Phase.HELLO && phase != Phase.RESPONSE)) {
            server.sendResponse(device, id, BluetoothGatt.GATT_FAILURE, 0, null);
            return;
        }
        try {
            boolean hello = phase == Phase.HELLO;
            byte[] frame = Files.readAllBytes(new File(exchange, hello ? "hello" : "response").toPath());
            if (frame.length != (hello ? 32 : 64) ||
                    !server.sendResponse(device, id, BluetoothGatt.GATT_SUCCESS, 0, frame)) {
                end("bridge handshake read");
                return;
            }
            peripheral = new NearbyGattWire.Peripheral(server, peer);
            phase = hello ? Phase.CHALLENGE : Phase.SEALED;
        } catch (IOException error) { end("bridge handshake input"); }
    }

    private void listen(BluetoothManager manager, Context context) {
        advertiser = manager.getAdapter().getBluetoothLeAdvertiser();
        if (advertiser == null) { end("no advertiser"); return; }
        server = manager.openGattServer(context, new BluetoothGattServerCallback() {
            @Override public void onServiceAdded(int status, BluetoothGattService service) {
                main.post(() -> {
                    if (status != BluetoothGatt.GATT_SUCCESS) { end("service"); return; }
                    advertiser.startAdvertising(new AdvertiseSettings.Builder().setConnectable(true).build(),
                        new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(SERVICE)).build(), advertiseCallback);
                });
            }
            @Override public void onConnectionStateChange(BluetoothDevice device, int status, int state) {
                main.post(() -> {
                    if (status == BluetoothGatt.GATT_SUCCESS && state == BluetoothProfile.STATE_CONNECTED && peripheral == null) {
                        peer = device;
                        peripheral = new NearbyGattWire.Peripheral(server, device);
                    }
                });
            }
            @Override public void onCharacteristicReadRequest(BluetoothDevice device, int id, int offset,
                    BluetoothGattCharacteristic characteristic) {
                main.post(() -> sendHandshake(device, id, offset, characteristic));
            }
            @Override public void onCharacteristicWriteRequest(BluetoothDevice device, int id,
                    BluetoothGattCharacteristic characteristic, boolean prepared, boolean reply, int offset, byte[] value) {
                main.post(() -> {
                    if (bridge && phase != Phase.CHALLENGE && phase != Phase.SEALED) {
                        end("write outside bridge phase"); return;
                    }
                    if (peripheral == null || !peripheral.onWrite(device, id, characteristic, prepared, reply, offset, value)) {
                        end("rejected ATT write"); return;
                    }
                    byte[] received = peripheral.take();
                    if (received != null) {
                        if (bridge) {
                            if (phase == Phase.CHALLENGE) {
                                if (received.length != 96) { end("bridge challenge length"); return; }
                                try { save("challenge", received); }
                                catch (IOException error) { end("bridge challenge output"); return; }
                                phase = Phase.RESPONSE;
                                return;
                            }
                            try { save("incoming", received); }
                            catch (IOException error) { end("bridge output"); return; }
                        }
                        main.postDelayed(() -> end(bridge || Arrays.equals(received, expected) ? "ok" : "wrong bytes"), 500);
                    }
                });
            }
        });
        if (server == null) { end("no GATT server"); return; }
        BluetoothGattService service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        service.addCharacteristic(NearbyGattWire.characteristic());
        if (bridge) service.addCharacteristic(new BluetoothGattCharacteristic(HANDSHAKE,
                BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ));
        if (!server.addService(service)) end("addService");
    }

    private final AdvertiseCallback advertiseCallback = new AdvertiseCallback() {
        @Override public void onStartFailure(int code) { end("advertise " + code); }
    };
    private Context scanContext;
    private void scan(BluetoothManager manager, Context context) {
        scanner = manager.getAdapter().getBluetoothLeScanner();
        if (scanner == null) { end("no scanner"); return; }
        scanContext = context;
        scanner.startScan(List.of(new ScanFilter.Builder().setServiceUuid(new ParcelUuid(SERVICE)).build()),
            new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scanCallback);
    }
    private final ScanCallback scanCallback = new ScanCallback() {
        @Override public void onScanFailed(int code) { end("scan " + code); }
        @Override public void onScanResult(int type, ScanResult result) {
            main.post(() -> {
                if (connection == null && outcome.get() == null) {
                    scanner.stopScan(this);
                    connection = result.getDevice().connectGatt(scanContext, false, client, BluetoothDevice.TRANSPORT_LE);
                    if (connection == null) end("no GATT connection");
                }
            });
        }
    };
    private final BluetoothGattCallback client = new BluetoothGattCallback() {
        @Override public void onConnectionStateChange(BluetoothGatt source, int status, int state) {
            main.post(() -> {
                if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) end("client disconnected");
                else if (state == BluetoothProfile.STATE_CONNECTED && !source.discoverServices()) end("discover under connection");
            });
        }
        @Override public void onServicesDiscovered(BluetoothGatt source, int status) {
            main.post(() -> {
                BluetoothGattService service = source.getService(SERVICE);
                if (status != BluetoothGatt.GATT_SUCCESS || service == null) { end("discover missing"); return; }
                writeTarget = service.getCharacteristic(NearbyGattWire.CHARACTERISTIC);
                if (writeTarget == null) { end("characteristic missing"); return; }
                if (bridge) {
                    readTarget = service.getCharacteristic(HANDSHAKE);
                    if (readTarget == null || !source.requestMtu(185)) end("start handshake MTU");
                } else {
                    central = new NearbyGattWire.Central(source, writeTarget);
                    if (!central.start(expected)) end("start write");
                }
            });
        }
        @Override public void onMtuChanged(BluetoothGatt source, int mtu, int status) {
            main.post(() -> {
                if (!bridge || source != connection) return;
                if (status != BluetoothGatt.GATT_SUCCESS || mtu < 65) { end("handshake MTU"); return; }
                try { save("ready", new byte[0]); }
                catch (IOException error) { end("bridge ready"); return; }
                waitForInput();
            });
        }
        @Override public void onCharacteristicRead(BluetoothGatt source, BluetoothGattCharacteristic characteristic,
                byte[] value, int status) {
            main.post(() -> {
                boolean hello = phase == Phase.HELLO;
                if (source != connection || characteristic != readTarget || status != BluetoothGatt.GATT_SUCCESS ||
                        (!hello && phase != Phase.RESPONSE) || value.length != (hello ? 32 : 64)) {
                    end("bridge handshake callback"); return;
                }
                try { save(hello ? "hello" : "response", value); }
                catch (IOException error) { end("bridge handshake output"); return; }
                phase = hello ? Phase.CHALLENGE : Phase.SEALED;
                waitForInput();
            });
        }
        @Override public void onCharacteristicWrite(BluetoothGatt source, BluetoothGattCharacteristic target, int status) {
            main.post(() -> {
                if (central == null || !central.onWrite(source, target, status)) end("write callback");
                else if (central.transportComplete()) {
                    if (bridge && phase == Phase.CHALLENGE) {
                        phase = Phase.RESPONSE;
                        waitForInput();
                    } else end("ok");
                }
            });
        }
    };
}

package com.example.securemesh_client;

import android.app.Activity;
import android.app.Instrumentation;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Context;
import android.content.Intent;
import android.os.*;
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
    private final Handler main = new Handler(Looper.getMainLooper());
    private final CountDownLatch done = new CountDownLatch(1);
    private final AtomicReference<String> outcome = new AtomicReference<>();
    private final byte[] expected = new byte[512];
    private String role;
    private BluetoothLeAdvertiser advertiser;
    private BluetoothLeScanner scanner;
    private BluetoothGattServer server;
    private BluetoothGatt connection;
    private NearbyGattWire.Peripheral peripheral;
    private NearbyGattWire.Central central;

    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        role = args.getString("role");
        start();
    }

    @Override public void onStart() {
        Bundle result = new Bundle();
        try {
            Context target = getTargetContext();
            Intent launch = target.getPackageManager().getLaunchIntentForPackage(target.getPackageName());
            Activity activity = startActivitySync(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            new Random(7021).nextBytes(expected);
            expected[0] = 1;
            BluetoothManager manager = activity.getSystemService(BluetoothManager.class);
            runOnMainSync(() -> {
                try {
                    if ("server".equals(role)) listen(manager, activity);
                    else if ("client".equals(role)) scan(manager, activity);
                    else end("invalid role");
                } catch (RuntimeException error) { end(error.getClass().getSimpleName()); }
            });
            if (!done.await(50, TimeUnit.SECONDS)) end("timeout");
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
                        peripheral = new NearbyGattWire.Peripheral(server, device);
                    }
                });
            }
            @Override public void onCharacteristicWriteRequest(BluetoothDevice device, int id,
                    BluetoothGattCharacteristic characteristic, boolean prepared, boolean reply, int offset, byte[] value) {
                main.post(() -> {
                    if (peripheral == null || !peripheral.onWrite(device, id, characteristic, prepared, reply, offset, value)) {
                        end("rejected ATT write"); return;
                    }
                    byte[] received = peripheral.take();
                    if (received != null) {
                        main.postDelayed(() -> end(Arrays.equals(received, expected) ? "ok" : "wrong bytes"), 500);
                    }
                });
            }
        });
        if (server == null) { end("no GATT server"); return; }
        BluetoothGattService service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        service.addCharacteristic(NearbyGattWire.characteristic());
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
                BluetoothGattCharacteristic target = service.getCharacteristic(NearbyGattWire.CHARACTERISTIC);
                if (target == null) { end("characteristic missing"); return; }
                central = new NearbyGattWire.Central(source, target);
                if (!central.start(expected)) end("start write");
            });
        }
        @Override public void onCharacteristicWrite(BluetoothGatt source, BluetoothGattCharacteristic target, int status) {
            main.post(() -> {
                if (central == null || !central.onWrite(source, target, status)) end("write callback");
                else if (central.transportComplete()) end("ok");
            });
        }
    };
}

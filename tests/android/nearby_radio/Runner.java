package local.securemesh.radio.test;

import android.app.*;
import android.content.*;
import android.os.*;
import java.io.File;
import java.lang.reflect.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;

/** Runs only under the test APK signed with the same debug key as two disposable installations. */
public final class Runner extends Instrumentation {
    @Override public void onCreate(Bundle args) { super.onCreate(args); start(); }
    @Override public void onStart() {
        Bundle report = new Bundle();
        try {
            Context target = getTargetContext();
            Intent launch = target.getPackageManager().getLaunchIntentForPackage(target.getPackageName());
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            Activity activity = startActivitySync(launch);
            Method getter = activity.getClass().getDeclaredMethod("getNearbyProbe");
            getter.setAccessible(true);
            Object probe = getter.invoke(activity);
            Class<?> result = activity.getClassLoader().loadClass("io.flutter.plugin.common.MethodChannel$Result");
            Method start = probe.getClass().getDeclaredMethod("start", result);
            AtomicReference<String> outcome = new AtomicReference<>();
            CountDownLatch replied = new CountDownLatch(1);
            Object callback = Proxy.newProxyInstance(result.getClassLoader(), new Class[]{result}, (obj, method, argv) -> {
                outcome.set(method.getName().equals("success") ? String.valueOf(argv[0]) : method.getName());
                replied.countDown();
                return null;
            });
            File trigger = new File(target.getCacheDir(), "nearby-radio-lab-go");
            if (trigger.exists()) throw new IllegalStateException("stale trigger");
            if (!new File(target.getCacheDir(), "nearby-radio-lab-ready").createNewFile()) throw new IllegalStateException("stale ready");
            long deadline = SystemClock.elapsedRealtime() + 180_000;
            while (!trigger.exists() && SystemClock.elapsedRealtime() < deadline) Thread.sleep(100);
            if (!trigger.exists()) throw new IllegalStateException("no synchronized trigger");
            runOnMainSync(() -> {
                try { start.invoke(probe, callback); }
                catch (Exception ex) { outcome.set(ex.getClass().getSimpleName()); replied.countDown(); }
            });
            if (!replied.await(60,TimeUnit.SECONDS)) throw new IllegalStateException("no callback");
            report.putString("outcome",outcome.get());
            finish("exchanged".equals(outcome.get()) ? Activity.RESULT_OK : Activity.RESULT_CANCELED, report);
        } catch (Throwable ex) {
            report.putString("failure", ex.toString());
            finish(Activity.RESULT_CANCELED, report);
        }
    }
}

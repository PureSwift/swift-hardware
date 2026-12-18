package com.pureswift.hardwarekit;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.hardware.usb.UsbManager;
import android.net.ConnectivityManager;
import android.os.Build;

/**
 * Tells HardwareKit when hardware changes, so the registry updates at once instead of at the
 * next poll. Copy this file into the app and call {@link #register(Context)} from
 * {@code Application.onCreate}. The Swift library that links HardwareKitAndroid must be loaded
 * ({@code System.loadLibrary}) before a broadcast arrives.
 *
 * USB attach and detach, battery and connectivity broadcasts reach only receivers registered at
 * run time, which is why this is not declared in the manifest.
 */
public class HardwareKitReceiver extends BroadcastReceiver {
    private static HardwareKitReceiver instance;

    /** Registers the receiver for the application's lifetime. Safe to call more than once. */
    public static synchronized void register(Context context) {
        if (instance != null) {
            return;
        }
        instance = new HardwareKitReceiver();
        IntentFilter filter = new IntentFilter();
        filter.addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED);
        filter.addAction(UsbManager.ACTION_USB_DEVICE_DETACHED);
        filter.addAction(Intent.ACTION_BATTERY_CHANGED);
        filter.addAction(Intent.ACTION_POWER_CONNECTED);
        filter.addAction(Intent.ACTION_POWER_DISCONNECTED);
        filter.addAction(Intent.ACTION_MEDIA_MOUNTED);
        filter.addAction(Intent.ACTION_MEDIA_UNMOUNTED);
        filter.addAction(Intent.ACTION_MEDIA_REMOVED);
        filter.addAction(ConnectivityManager.CONNECTIVITY_ACTION);
        filter.addDataScheme("file");
        Context application = context.getApplicationContext();
        if (Build.VERSION.SDK_INT >= 33) {
            application.registerReceiver(instance, filter, Context.RECEIVER_NOT_EXPORTED);
        } else {
            application.registerReceiver(instance, filter);
        }
    }

    @Override
    public void onReceive(Context context, Intent intent) {
        nativeRefresh();
    }

    /** Implemented in Swift by HardwareKitAndroid. */
    private static native void nativeRefresh();
}

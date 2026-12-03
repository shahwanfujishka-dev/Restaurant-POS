package com.example.restaurant_pos

import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "restaurant_pos/bluetooth")
            .setMethodCallHandler { call, result ->
                if (call.method == "openBluetoothSettings") {
                    try {
                        startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(null)
                    } catch (error: ActivityNotFoundException) {
                        result.error("settings_unavailable", error.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }
}

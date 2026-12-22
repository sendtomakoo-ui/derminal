package com.derminal.derminal

import android.view.WindowManager.LayoutParams.FLAG_SECURE
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "derminal/window")
            .setMethodCallHandler { call, result ->
                if (call.method != "setSecure") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                when (call.arguments) {
                    true -> window.addFlags(FLAG_SECURE)
                    false -> window.clearFlags(FLAG_SECURE)
                    else -> {
                        result.error("invalid_argument", "Expected a boolean", null)
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            }
    }
}

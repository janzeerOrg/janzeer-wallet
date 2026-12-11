package com.primitivesystems.janzeer.wallet

import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity, not FlutterActivity: local_auth's BiometricPrompt needs a FragmentActivity — with the plain
// activity every fingerprint tap threw `no_fragment_activity` and the lock screen sat there (owner, 2026-09-23).
class MainActivity : FlutterFragmentActivity() {
    // FLAG_SECURE while the recovery phrase is on screen (lib/core/security/secure_screen.dart): no screenshot, no
    // screen recording, a blank card in the recent-apps list.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.janzeer.wallet/secure_screen").setMethodCallHandler { call, result ->
            if (call.method == "set") {
                if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                result.success(null)
            } else result.notImplemented()
        }
    }
}

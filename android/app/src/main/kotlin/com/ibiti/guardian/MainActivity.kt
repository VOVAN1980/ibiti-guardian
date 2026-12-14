package com.ibiti.guardian

import android.app.ActivityManager
import android.content.Context
import android.os.Bundle
import android.telephony.TelephonyManager
import android.view.WindowManager
import androidx.activity.enableEdgeToEdge
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // PIN screens turn on FLAG_SECURE: no screenshots, blank in Recents.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ibiti/secure_screen")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enable" -> {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(null)
                    }
                    "disable" -> {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // Delete account: the same as Settings → Apps → Clear data. Android
        // wipes every file, database and preference of the app and ends the
        // process; returns false if the system refused.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ibiti/app_data")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "clearAll" -> {
                        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                        val ok = try { am?.clearApplicationUserData() ?: false } catch (e: Exception) { false }
                        result.success(ok)
                    }
                    else -> result.notImplemented()
                }
            }
        // Exchange region warning: the country of the mobile network the
        // phone is on and of its SIM. Neither call needs a permission;
        // both are "" without a SIM / network (Wi-Fi tablet, airplane mode).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ibiti/region")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "telephonyCountry" -> {
                        val tm = getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                        val network = try { tm?.networkCountryIso } catch (e: Exception) { null }
                        val sim = try { tm?.simCountryIso } catch (e: Exception) { null }
                        result.success(mapOf("network" to (network ?: ""), "sim" to (sim ?: "")))
                    }
                    else -> result.notImplemented()
                }
            }
    }
}

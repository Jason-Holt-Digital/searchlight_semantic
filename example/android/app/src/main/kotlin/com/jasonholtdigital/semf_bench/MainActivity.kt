package com.jasonholtdigital.semf_bench

import android.app.ActivityManager
import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "semf/device").setMethodCallHandler { call, result ->
            when (call.method) {
                "args" -> result.success(intent.getStringExtra("semf")?.split(" ")?.filter { it.isNotEmpty() } ?: listOf<String>())
                "dir" -> result.success(filesDir.path)
                "memInfo" -> {
                    val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    val info = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
                    result.success(mapOf(
                        "availMemMb" to (info.availMem shr 20),
                        "thresholdMb" to (info.threshold shr 20),
                        "lowMemory" to info.lowMemory,
                        "totalMemMb" to (info.totalMem shr 20),
                    ))
                }
                "keepAwake" -> {
                    if (call.arguments as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "state" -> {
                    val battery = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
                    val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                    val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    val info = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
                    val state = mutableMapOf<String, Any>(
                        "battery" to battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY),
                        "chargeCounterUah" to battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER),
                        "currentNowUa" to battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW),
                        "charging" to battery.isCharging,
                        "lowPower" to power.isPowerSaveMode,
                        "totalMemMb" to (info.totalMem shr 20),
                        "availMemMb" to (info.availMem shr 20),
                        "lowMemory" to info.lowMemory,
                        "thresholdMb" to (info.threshold shr 20),
                        "memoryClassMb" to am.memoryClass,
                        "largeMemoryClassMb" to am.largeMemoryClass,
                        "abi" to Build.SUPPORTED_ABIS.joinToString(","),
                        "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                        "sdk" to Build.VERSION.SDK_INT,
                    )
                    if (Build.VERSION.SDK_INT >= 29) state["thermal"] = power.currentThermalStatus
                    val energy = battery.getLongProperty(BatteryManager.BATTERY_PROPERTY_ENERGY_COUNTER)
                    if (energy != Long.MIN_VALUE) state["energyCounterNwh"] = energy
                    result.success(state)
                }
                else -> result.notImplemented()
            }
        }
    }
}

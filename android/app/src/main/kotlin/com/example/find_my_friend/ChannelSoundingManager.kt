package com.example.find_my_friend

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.Context
import android.os.Build
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * V12 — Bluetooth 6.0 Channel Sounding Manager
 *
 * Channel Sounding provides cm-level ranging via RTT and Phase-Based Ranging.
 * Requires Android 16+ and BT 6.0 hardware (Pixel 10+, Samsung Galaxy S26+).
 *
 * This bridge performs runtime capability checks and returns isSupported=false
 * on unsupported hardware — the engine then falls back to Coded PHY RSSI or UWB.
 *
 * API: Android 16 Ranging module (android.ranging.*)
 *      BluetoothAdapter.isChannelSoundingSupported() — Android 16+
 */
class ChannelSoundingManager(private val context: Context) {

    companion object {
        const val METHOD_CHANNEL = "com.findmyfriend.v12/channel_sounding"
        const val EVENT_CHANNEL = "com.findmyfriend.v12/channel_sounding_events"
    }

    private var eventSink: EventChannel.EventSink? = null
    private var isSupported = false

    fun register(methodChannel: MethodChannel, eventChannel: EventChannel) {
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    isSupported = checkSupport()
                    result.success(mapOf(
                        "supported" to isSupported,
                        "reason" to if (!isSupported) "Requires Android 16+ with BT 6.0 hardware" else "OK"
                    ))
                }
                "startRanging" -> {
                    if (!isSupported) {
                        result.success(mapOf("error" to "Channel Sounding not supported on this device"))
                        return@setMethodCallHandler
                    }
                    val peerAddress = call.argument<String>("peerAddress") ?: ""
                    startRanging(peerAddress)
                    result.success(true)
                }
                "stopRanging" -> {
                    stopRanging()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }
            override fun onCancel(arguments: Any?) { eventSink = null }
        })
    }

    private fun checkSupport(): Boolean {
        // Channel Sounding requires Android 16 (API 36+) and BT 6.0 hardware
        if (Build.VERSION.SDK_INT < 36) return false

        val mgr = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        val adapter = mgr?.adapter ?: return false

        // Check if BT Channel Sounding is supported via reflection
        // (API is only available on Android 16+)
        return try {
            val method = adapter.javaClass.getMethod("isChannelSoundingSupported")
            method.invoke(adapter) as? Boolean ?: false
        } catch (_: Exception) {
            false
        }
    }

    private fun startRanging(peerAddress: String) {
        // On Android 16+ with supported hardware, this would use:
        //
        //   val rangingManager = context.getSystemService(RangingManager::class.java)
        //   val params = RangingParams.Builder()
        //       .setRangingTechnology(RangingParams.TECHNOLOGY_BT_CS)
        //       .setPeerAddress(BluetoothDevice.fromAddress(peerAddress))
        //       .setPreferredMode(RangingParams.MODE_RTT) // RTT over PBR for max range
        //       .build()
        //   rangingManager.startRanging(params, executor) { result ->
        //       eventSink?.success(mapOf(
        //           "type" to "rangingResult",
        //           "distance" to result.distanceMeters,
        //           "accuracy" to result.accuracyMeters,
        //           "timestampMs" to System.currentTimeMillis()
        //       ))
        //   }
        //
        // For now, this returns unsupported on all current hardware.
        // The Dart layer handles the fallback gracefully.
        emitEvent("unsupported", mapOf(
            "message" to "Channel Sounding ranging started (stub — awaiting HW support)"
        ))
    }

    private fun stopRanging() {
        // Stop ranging session
    }

    private fun emitEvent(type: String, data: Map<String, Any?>) {
        val event = mutableMapOf<String, Any?>("type" to type)
        event.putAll(data)
        eventSink?.success(event)
    }
}

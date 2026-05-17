package com.example.find_my_friend

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * V10 Spatial Awareness Engine — Android Platform Channels
 *
 * Registers platform channels for:
 *   - UWB ranging (UwbManager, API 31+)
 *   - Barometric pressure sensor
 *   - CHRE sensor batching
 *   - Raw GNSS measurements
 */
class MainActivity : FlutterActivity() {

    // ── Channel names (must match Dart side) ──
    companion object {
        const val UWB_METHOD = "com.findmyfriend.v10/uwb"
        const val UWB_EVENTS = "com.findmyfriend.v10/uwb_events"
        const val BARO_METHOD = "com.findmyfriend.v10/barometer"
        const val BARO_EVENTS = "com.findmyfriend.v10/barometer_events"
        const val CHRE_METHOD = "com.findmyfriend.v10/chre"
        const val CHRE_EVENTS = "com.findmyfriend.v10/chre_events"
        const val GNSS_METHOD = "com.findmyfriend.v10/raw_gnss"
        const val GNSS_EVENTS = "com.findmyfriend.v10/raw_gnss_events"
    }

    private var sensorManager: SensorManager? = null
    private var baroListener: SensorEventListener? = null
    private var baroEventSink: EventChannel.EventSink? = null

    // V12 managers
    private var codedPhyManager: CodedPhyManager? = null
    private var wifiDirectManager: WifiDirectManager? = null
    private var channelSoundingManager: ChannelSoundingManager? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager

        // ── V12: Register Coded PHY channels ──
        codedPhyManager = CodedPhyManager(this)
        codedPhyManager?.register(
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CodedPhyManager.METHOD_CHANNEL),
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, CodedPhyManager.EVENT_CHANNEL)
        )

        // ── V12: Register WiFi Direct channels ──
        wifiDirectManager = WifiDirectManager(this)
        wifiDirectManager?.register(
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WifiDirectManager.METHOD_CHANNEL),
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, WifiDirectManager.EVENT_CHANNEL)
        )

        // ── V12: Register Channel Sounding channels ──
        channelSoundingManager = ChannelSoundingManager(this)
        channelSoundingManager?.register(
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ChannelSoundingManager.METHOD_CHANNEL),
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, ChannelSoundingManager.EVENT_CHANNEL)
        )

        // ──────────────────────────────────────────
        // UWB Platform Channel
        // ──────────────────────────────────────────
        // On Android 12+ (API 31+), use androidx.core.uwb.UwbManager
        //
        // Required:
        //   implementation "androidx.core.uwb:uwb:1.0.0-alpha08"
        //   <uses-permission android:name="android.permission.UWB_RANGING"/>
        //
        // Example native UWB session:
        //
        //   val uwbManager = UwbManager.createInstance(context)
        //   val controllerSession = uwbManager.controllerSessionScope()
        //   val config = RangingParameters(
        //       uwbConfigType = RangingParameters.CONFIG_MULTICAST_DS_TWR,
        //       sessionId = sessionId,
        //       subSessionId = 0,
        //       sessionKeyInfo = sessionKeyInfo,
        //       complexChannel = uwbComplexChannel,
        //       peerDevices = listOf(UwbDevice(peerAddress)),
        //       updateRateType = RangingParameters.RANGING_UPDATE_RATE_AUTOMATIC
        //   )
        //   controllerSession.prepareSession(config).collect { result ->
        //       when (result) {
        //           is RangingResult.RangingResultPosition -> {
        //               val distance = result.position.distance?.value ?: 0f
        //               val azimuth = result.position.azimuth?.value ?: 0f
        //               val elevation = result.position.elevation?.value
        //               eventSink?.success(mapOf(
        //                   "distance" to distance,
        //                   "azimuth" to Math.toRadians(azimuth.toDouble()),
        //                   "elevation" to elevation?.let { Math.toRadians(it.toDouble()) },
        //                   "accuracy" to 0.1,
        //                   "available" to true,
        //                   "timestampMs" to System.currentTimeMillis()
        //               ))
        //           }
        //       }
        //   }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UWB_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> {
                        // Check if UWB hardware is available
                        val hasUwb = if (Build.VERSION.SDK_INT >= 31) {
                            packageManager.hasSystemFeature("android.hardware.uwb")
                        } else false
                        result.success(hasUwb)
                    }
                    "startRanging" -> {
                        // TODO: Implement UWB ranging session setup
                        // Requires: peer token exchange via BLE/WiFi Direct first
                        result.success(null)
                    }
                    "stopRanging" -> {
                        result.success(null)
                    }
                    "getShareableToken" -> {
                        // TODO: Generate UWB session token
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, UWB_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    // UWB event sink — ranging updates go here
                }
                override fun onCancel(arguments: Any?) {}
            })

        // ──────────────────────────────────────────
        // Barometer Platform Channel
        // ──────────────────────────────────────────

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BARO_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> {
                        val barometer = sensorManager?.getDefaultSensor(Sensor.TYPE_PRESSURE)
                        result.success(barometer != null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, BARO_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    baroEventSink = events
                    val barometer = sensorManager?.getDefaultSensor(Sensor.TYPE_PRESSURE)
                    if (barometer != null) {
                        baroListener = object : SensorEventListener {
                            override fun onSensorChanged(event: SensorEvent) {
                                // event.values[0] = pressure in hPa (millibar)
                                events?.success(mapOf(
                                    "pressure" to event.values[0].toDouble(),
                                    "timestampMs" to System.currentTimeMillis()
                                ))
                            }
                            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
                        }
                        sensorManager?.registerListener(
                            baroListener, barometer,
                            SensorManager.SENSOR_DELAY_UI // ~60ms
                        )
                    }
                }
                override fun onCancel(arguments: Any?) {
                    baroListener?.let { sensorManager?.unregisterListener(it) }
                    baroListener = null
                    baroEventSink = null
                }
            })

        // ──────────────────────────────────────────
        // CHRE Platform Channel
        // ──────────────────────────────────────────
        // Context Hub Runtime Environment
        //
        // On supported devices (Pixel 3+, Samsung Galaxy S10+):
        //   val chm = getSystemService(Context.CONTEXTHUB_SERVICE) as ContextHubManager
        //   val hubs = chm.contextHubs
        //   if (hubs.isNotEmpty()) {
        //       val client = chm.createClient(hubs[0], callback)
        //       // Load nanoapp for IMU batching
        //       // Nanoapp sends batched sensor data via ContextHubTransaction
        //   }
        //
        // For most devices, fall back to SensorManager batching:
        //   sensorManager.registerListener(listener, accel,
        //       SensorManager.SENSOR_DELAY_FASTEST,
        //       batchLatencyMicros = 1_000_000) // 1 second batch

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHRE_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> {
                        // Check for CHRE / sensor batching support
                        val accel = sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                        val hasFifo = (accel?.fifoMaxEventCount ?: 0) > 0
                        result.success(hasFifo)
                    }
                    "configureBatching" -> {
                        // TODO: Configure sensor batching parameters
                        result.success(null)
                    }
                    "flush" -> {
                        sensorManager?.flush(baroListener)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CHRE_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    // Batched sensor events go here
                }
                override fun onCancel(arguments: Any?) {}
            })

        // ──────────────────────────────────────────
        // Raw GNSS Platform Channel
        // ──────────────────────────────────────────
        // Android API 24+: GnssMeasurementsEvent
        //
        //   val locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        //   locationManager.registerGnssMeasurementsCallback(
        //       executor,
        //       object : GnssMeasurementsEvent.Callback() {
        //           override fun onGnssMeasurementsReceived(event: GnssMeasurementsEvent) {
        //               val pseudoranges = mutableMapOf<Int, Double>()
        //               for (m in event.measurements) {
        //                   pseudoranges[m.svid] = m.pseudorangeMeters
        //               }
        //               eventSink?.success(mapOf(
        //                   "timestampMs" to System.currentTimeMillis(),
        //                   "pseudoranges" to pseudoranges
        //               ))
        //           }
        //       }
        //   )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, GNSS_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> {
                        val hasRawGnss = Build.VERSION.SDK_INT >= 24
                        result.success(hasRawGnss)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, GNSS_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    // Raw GNSS measurement events go here
                }
                override fun onCancel(arguments: Any?) {}
            })
    }

    override fun onDestroy() {
        baroListener?.let { sensorManager?.unregisterListener(it) }
        wifiDirectManager?.cleanup()
        super.onDestroy()
    }
}

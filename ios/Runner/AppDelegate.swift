import Flutter
import UIKit
import CoreMotion
import NearbyInteraction

/// V10 Spatial Awareness Engine — iOS Platform Channels
///
/// Registers platform channels for:
///   - UWB ranging (NearbyInteraction, iPhone 11+)
///   - Barometric pressure (CMAltimeter)
///   - Motion Coprocessor sensor batching (CMSensorRecorder)
///   - Raw GNSS (limited on iOS)
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

    // ── Sensor managers ──
    private let altimeter = CMAltimeter()
    private let motionManager = CMMotionManager()
    private var niSession: NISession?
    private var uwbEventSink: FlutterEventSink?
    private var baroEventSink: FlutterEventSink?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

        guard let controller = window?.rootViewController as? FlutterViewController else {
            return
        }
        let messenger = controller.binaryMessenger

        setupUwbChannel(messenger: messenger)
        setupBarometerChannel(messenger: messenger)
        setupChreChannel(messenger: messenger)
        setupGnssChannel(messenger: messenger)
    }

    // ══════════════════════════════════════════
    // UWB PLATFORM CHANNEL (NearbyInteraction)
    // ══════════════════════════════════════════

    /// iOS UWB ranging uses NearbyInteraction framework.
    ///
    /// Requirements:
    ///   - iPhone 11 or later (U1/U2 chip)
    ///   - Info.plist: NSNearbyInteractionUsageDescription
    ///
    /// Session setup:
    ///   let session = NISession()
    ///   session.delegate = self
    ///
    ///   // Generate discovery token
    ///   let token = session.discoveryToken
    ///
    ///   // Exchange tokens via BLE/WiFi Direct
    ///   // ...
    ///
    ///   // Configure and run
    ///   let config = NINearbyPeerConfiguration(peerToken: peerToken)
    ///   session.run(config)
    ///
    /// Delegate callbacks:
    ///   func session(_ session: NISession,
    ///                didUpdate nearbyObjects: [NINearbyObject]) {
    ///       for obj in nearbyObjects {
    ///           let distance = obj.distance           // meters (Float)
    ///           let direction = obj.direction          // simd_float3 (unit vector)
    ///           // azimuth = atan2(direction.x, direction.z)
    ///           // elevation = asin(direction.y)
    ///
    ///           uwbEventSink?(["distance": distance,
    ///                          "azimuth": atan2(direction.x, direction.z),
    ///                          "elevation": asin(direction.y),
    ///                          "accuracy": 0.1,
    ///                          "available": true,
    ///                          "timestampMs": Int(Date().timeIntervalSince1970 * 1000)])
    ///       }
    ///   }
    private func setupUwbChannel(messenger: FlutterBinaryMessenger) {
        let methodChannel = FlutterMethodChannel(
            name: "com.findmyfriend.v10/uwb",
            binaryMessenger: messenger)

        methodChannel.setMethodCallHandler { [weak self] call, result in
            switch call.method {
            case "initialize":
                if #available(iOS 14.0, *) {
                    result(NISession.isSupported)
                } else {
                    result(false)
                }
            case "startRanging":
                // TODO: Implement NearbyInteraction session
                // Requires peer token exchange via cooperative mesh
                result(nil)
            case "stopRanging":
                if #available(iOS 14.0, *) {
                    self?.niSession?.invalidate()
                    self?.niSession = nil
                }
                result(nil)
            case "getShareableToken":
                if #available(iOS 14.0, *) {
                    if self?.niSession == nil {
                        self?.niSession = NISession()
                        // self?.niSession?.delegate = self
                    }
                    // Convert discovery token to data for exchange
                    if let token = self?.niSession?.discoveryToken {
                        let data = try? NSKeyedArchiver.archivedData(
                            withRootObject: token,
                            requiringSecureCoding: true)
                        result(data?.base64EncodedString())
                    } else {
                        result(nil)
                    }
                } else {
                    result(nil)
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        }

        let eventChannel = FlutterEventChannel(
            name: "com.findmyfriend.v10/uwb_events",
            binaryMessenger: messenger)
        eventChannel.setStreamHandler(UwbStreamHandler(sink: { [weak self] sink in
            self?.uwbEventSink = sink
        }))
    }

    // ══════════════════════════════════════════
    // BAROMETER PLATFORM CHANNEL (CMAltimeter)
    // ══════════════════════════════════════════

    /// iOS barometric pressure via CMAltimeter.
    ///
    /// CMAltimeter provides:
    ///   - Relative altitude changes (relativeAltitude in meters)
    ///   - Raw pressure (pressure in kPa, convert to hPa: × 10)
    ///
    /// Usage:
    ///   CMAltimeter.startRelativeAltitudeUpdates(to: queue) { data, error in
    ///       let pressureHpa = data.pressure.doubleValue * 10.0 // kPa → hPa
    ///       let relAltitude = data.relativeAltitude.doubleValue
    ///   }
    private func setupBarometerChannel(messenger: FlutterBinaryMessenger) {
        let methodChannel = FlutterMethodChannel(
            name: "com.findmyfriend.v10/barometer",
            binaryMessenger: messenger)

        methodChannel.setMethodCallHandler { call, result in
            switch call.method {
            case "initialize":
                result(CMAltimeter.isRelativeAltitudeAvailable())
            default:
                result(FlutterMethodNotImplemented)
            }
        }

        let eventChannel = FlutterEventChannel(
            name: "com.findmyfriend.v10/barometer_events",
            binaryMessenger: messenger)
        eventChannel.setStreamHandler(BaroStreamHandler(altimeter: altimeter))
    }

    // ══════════════════════════════════════════
    // CHRE (Motion Coprocessor) PLATFORM CHANNEL
    // ══════════════════════════════════════════

    /// iOS Motion Coprocessor (M-series, now integrated into SoC).
    ///
    /// APIs:
    ///   - CMPedometer: step count, distance, floors ascended/descended
    ///   - CMMotionActivityManager: activity classification
    ///   - CMSensorRecorder: batched accelerometer data (up to 12 hours)
    ///
    /// CMSensorRecorder usage:
    ///   let recorder = CMSensorRecorder()
    ///   if CMSensorRecorder.isAccelerometerRecordingAvailable() {
    ///       recorder.recordAccelerometer(forDuration: 60) // 60 seconds
    ///       // Later:
    ///       let data = recorder.accelerometerData(from: startDate, to: endDate)
    ///       for record in data.enumerated() {
    ///           let accel = record as! CMRecordedAccelerometerData
    ///           // accel.acceleration.x/y/z, accel.startDate
    ///       }
    ///   }
    private func setupChreChannel(messenger: FlutterBinaryMessenger) {
        let methodChannel = FlutterMethodChannel(
            name: "com.findmyfriend.v10/chre",
            binaryMessenger: messenger)

        methodChannel.setMethodCallHandler { call, result in
            switch call.method {
            case "initialize":
                result(CMSensorRecorder.isAccelerometerRecordingAvailable())
            case "configureBatching":
                // iOS handles batching automatically via the coprocessor
                result(nil)
            case "flush":
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    // ══════════════════════════════════════════
    // RAW GNSS PLATFORM CHANNEL
    // ══════════════════════════════════════════

    /// iOS has limited raw GNSS access compared to Android.
    /// CLLocationManager does not expose pseudoranges.
    /// Use CLLocationManager's best-accuracy mode as fallback.
    private func setupGnssChannel(messenger: FlutterBinaryMessenger) {
        let methodChannel = FlutterMethodChannel(
            name: "com.findmyfriend.v10/raw_gnss",
            binaryMessenger: messenger)

        methodChannel.setMethodCallHandler { call, result in
            switch call.method {
            case "initialize":
                result(false) // Not available on iOS
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }
}

// ── Stream Handlers ──

class UwbStreamHandler: NSObject, FlutterStreamHandler {
    let onSink: (FlutterEventSink?) -> Void
    init(sink: @escaping (FlutterEventSink?) -> Void) { self.onSink = sink }

    func onListen(withArguments arguments: Any?,
                  eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        onSink(events)
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        onSink(nil)
        return nil
    }
}

class BaroStreamHandler: NSObject, FlutterStreamHandler {
    let altimeter: CMAltimeter

    init(altimeter: CMAltimeter) {
        self.altimeter = altimeter
    }

    func onListen(withArguments arguments: Any?,
                  eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { data, error in
                guard let data = data, error == nil else { return }
                // data.pressure is in kPa, convert to hPa (multiply by 10)
                let pressureHpa = data.pressure.doubleValue * 10.0
                events([
                    "pressure": pressureHpa,
                    "timestampMs": Int(Date().timeIntervalSince1970 * 1000)
                ])
            }
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        altimeter.stopRelativeAltitudeUpdates()
        return nil
    }
}

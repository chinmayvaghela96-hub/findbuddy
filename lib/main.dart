// ╔══════════════════════════════════════════════════════════════╗
// ║  FIND MY FRIEND — Production v4                              ║
// ║  Base: Document-2 clean architecture                         ║
// ║                                                              ║
// ║  Improvements applied:                                       ║
// ║  • Real GPS bearing → animated arrow rotation                ║
// ║  • Movement-based direction fallback (trend over 6 readings) ║
// ║  • Direction lock (hysteresis until consistent)              ║
// ║  • Confidence-based UI (HIGH/MED/LOW)                        ║
// ║  • Last-seen snapshot when signal lost                       ║
// ║  • BLE state machine (DISCONNECTED→RECONNECTING)             ║
// ║  • RSSI pipeline: IQR → Kalman → SmartFusion                 ║
// ║  • Compass LPF α=0.15, dead-zone 5°                          ║
// ║  • Hysteresis mode switcher (confirm N frames)               ║
// ║  • Battery-adaptive scan rate                                ║
// ║  • Peer data validation (paired ID + timestamp)              ║
// ║  • In-app permission UX (settings only if denied forever)    ║
// ║  • Signal heat / glow strength feedback                      ║
// ╚══════════════════════════════════════════════════════════════╝

import 'dart:convert';
import 'dart:math' as math;
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:nearby_connections/nearby_connections.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  FlutterBluePlus.setLogLevel(LogLevel.warning);
  runApp(const FindMyFriendApp());
}

// ══════════════════════════════════════════
// CONSTANTS
// ══════════════════════════════════════════
const kPurple = Color(0xFF6C63FF);
const kTeal   = Color(0xFF03DAC6);
const kBg     = Color(0xFF0A0A0F);
const kCard   = Color(0xFF13131A);
const kGreen  = Color(0xFF00E676);
const kYellow = Color(0xFFFFD600);
const kRed    = Color(0xFFFF1744);
const kOrange = Color(0xFFFF9100);
const kBlue   = Color(0xFF4FC3F7);

/// Hysteresis: switch BLE→WiFi above this, WiFi→BLE below (kNearLo)
const double kNearLo  = 25.0;   // m  GPS→BLE threshold
const double kNearHi  = 35.0;   // m  BLE→GPS threshold
const double kWifiLo  = 100.0;
const double kWifiHi  = 115.0;
/// Reject peer packets older than this
const int kMaxPacketAgeMs = 5000;
/// Direction lock: must see same quadrant N times before flipping
const int kDirLockFrames = 4;

// ══════════════════════════════════════════
// TRACKING MODE
// ══════════════════════════════════════════
enum TrackingMode { ble, wifi, gps, lost, unknown }

extension TmExt on TrackingMode {
  String get label {
    switch (this) {
      case TrackingMode.ble:     return 'NEAR MODE';
      case TrackingMode.wifi:    return 'MID MODE';
      case TrackingMode.gps:     return 'FAR MODE';
      case TrackingMode.lost:    return 'SIGNAL LOST';
      case TrackingMode.unknown: return 'SEARCHING...';
    }
  }
  String get sub {
    switch (this) {
      case TrackingMode.ble:     return 'BLE';
      case TrackingMode.wifi:    return 'WiFi Direct';
      case TrackingMode.gps:     return 'GPS';
      case TrackingMode.lost:    return '---';
      case TrackingMode.unknown: return '---';
    }
  }
  Color get color {
    switch (this) {
      case TrackingMode.ble:     return kGreen;
      case TrackingMode.wifi:    return kOrange;
      case TrackingMode.gps:     return kBlue;
      case TrackingMode.lost:    return kRed;
      case TrackingMode.unknown: return Colors.white24;
    }
  }
  IconData get icon {
    switch (this) {
      case TrackingMode.ble:     return Icons.bluetooth_rounded;
      case TrackingMode.wifi:    return Icons.wifi_rounded;
      case TrackingMode.gps:     return Icons.gps_fixed_rounded;
      case TrackingMode.lost:    return Icons.signal_wifi_off_rounded;
      case TrackingMode.unknown: return Icons.radar_rounded;
    }
  }
}

// ══════════════════════════════════════════
// CONNECTION STATE MACHINE
// DISCONNECTED → CONNECTING → CONNECTED → LOST → RECONNECTING
// ══════════════════════════════════════════
enum ConnState { disconnected, connecting, connected, lost, reconnecting }

class ConnectionStateMachine {
  ConnState _state = ConnState.disconnected;
  int _retryCount  = 0;
  static const int maxRetries = 5;
  Timer? _reconnectTimer;

  ConnState get state       => _state;
  bool get isConnected      => _state == ConnState.connected;
  bool get isReconnecting   => _state == ConnState.reconnecting;

  void onConnecting() { _state = ConnState.connecting; _retryCount = 0; }
  void onConnected()  { _state = ConnState.connected;  _retryCount = 0; _reconnectTimer?.cancel(); }
  void onLost()       { _state = ConnState.lost; }

  /// Exponential back-off: 2 s, 4 s, 8 s … max 15 s
  void startReconnect(Future<void> Function() fn, VoidCallback onChange) {
    if (_retryCount >= maxRetries) { _state = ConnState.disconnected; onChange(); return; }
    _state = ConnState.reconnecting; onChange();
    final delay = Duration(seconds: math.min(2 * (_retryCount + 1), 15));
    _reconnectTimer = Timer(delay, () async {
      _retryCount++;
      try {
        await fn(); onConnected(); onChange();
      } catch (_) {
        onLost(); onChange();
        startReconnect(fn, onChange);
      }
    });
  }

  void dispose() { _reconnectTimer?.cancel(); }

  String get statusText {
    switch (_state) {
      case ConnState.disconnected:  return 'Not connected';
      case ConnState.connecting:    return 'Connecting...';
      case ConnState.connected:     return 'Connected';
      case ConnState.lost:          return 'Signal lost';
      case ConnState.reconnecting:  return 'Reconnecting ($_retryCount/$maxRetries)...';
    }
  }
  Color get statusColor {
    switch (_state) {
      case ConnState.disconnected:  return Colors.white24;
      case ConnState.connecting:    return kYellow;
      case ConnState.connected:     return kGreen;
      case ConnState.lost:          return kRed;
      case ConnState.reconnecting:  return kOrange;
    }
  }
}

// ══════════════════════════════════════════
// MODE SWITCHER WITH HYSTERESIS
// ══════════════════════════════════════════
class ModeSwitcher {
  TrackingMode _current   = TrackingMode.unknown;
  TrackingMode _pending   = TrackingMode.unknown;
  int          _pendingCount = 0;
  /// 5-second lock after every confirmed switch — prevents rapid flip-flopping
  DateTime?    _lockedUntil;
  static const int _confirmFrames = 4;   // tighter: 4 frames to confirm

  TrackingMode get current => _current;

  TrackingMode evaluate({
    required double distMeters,
    required bool bleAvailable,
    required bool wifiAvailable,
  }) {
    // If still within the post-switch lock window, return current mode as-is
    if (_lockedUntil != null && DateTime.now().isBefore(_lockedUntil!)) {
      return _current;
    }

    TrackingMode desired;
    if (bleAvailable && distMeters < kNearHi) {
      desired = TrackingMode.ble;
    } else if (wifiAvailable && distMeters < kWifiHi) {
      desired = TrackingMode.wifi;
    } else if (!bleAvailable && !wifiAvailable) {
      desired = TrackingMode.lost;
    } else {
      desired = TrackingMode.gps;
    }

    if (desired == _pending) {
      _pendingCount++;
      if (_pendingCount >= _confirmFrames) {
        if (desired != _current) {
          // Confirmed switch → engage 5-second lock
          _lockedUntil = DateTime.now().add(const Duration(seconds: 5));
        }
        _current      = desired;
        _pendingCount = 0;
      }
    } else {
      _pending      = desired;
      _pendingCount = 1;
    }
    return _current;
  }
}

// ══════════════════════════════════════════
// DISTANCE CONFIG
// ══════════════════════════════════════════
class DistanceConfig {
  static double txPower   = -59.0;
  static double pathLossN = 2.5;

  static void calibrate(List<double> r) {
    if (r.isEmpty) return;
    txPower = r.reduce((a, b) => a + b) / r.length;
  }

  static double rssiToMeters(double rssi) =>
      math.pow(10, (txPower - rssi) / (10 * pathLossN)).toDouble().clamp(0.1, 200.0);

  static String fmt(double m) {
    if (m < 1)   return '< 1m';
    if (m < 10)  return '${m.toStringAsFixed(1)}m';
    if (m > 150) return '> 150m';
    return '${m.toStringAsFixed(0)}m';
  }
}

// ══════════════════════════════════════════
// IQR OUTLIER REJECTOR
// ══════════════════════════════════════════
class OutlierRejector {
  final List<double> _w = [];
  final int size;
  OutlierRejector({this.size = 12});

  double clean(double v) {
    _w.add(v);
    if (_w.length > size) _w.removeAt(0);
    if (_w.length < 5) return v;
    final s   = List<double>.from(_w)..sort();
    final q1  = s[s.length ~/ 4];
    final q3  = s[(s.length * 3) ~/ 4];
    final iqr = q3 - q1;
    // Clamp to fence (smoother than dropping)
    return v.clamp(q1 - 1.5 * iqr, q3 + 1.5 * iqr);
  }
}

// ══════════════════════════════════════════
// KALMAN FILTER
// ══════════════════════════════════════════
class KalmanFilter {
  double _x, _p, _q, _r;
  KalmanFilter({double init = -70, double q = 0.1, double r = 3.0})
      : _x = init, _p = 1.0, _q = q, _r = r;

  double update(double z) {
    _p += _q;
    final k = _p / (_p + _r);
    _x += k * (z - _x);
    _p *= (1 - k);
    return _x;
  }
  double get value => _x;
  void reset() { _x = -70; _p = 1.0; }
}

// ══════════════════════════════════════════
// SMART FUSION
// IQR → Kalman → moving-average fallback → dynamic weight
// ══════════════════════════════════════════
class SmartFusion {
  final _outlier  = OutlierRejector(size: 12);
  final _kalman   = KalmanFilter(q: 0.1, r: 3.0);
  final _maWindow = <double>[];          // moving-average window
  final _distHist = <double>[];
  bool   _moving  = false;
  double _lastDist = 999;
  int    _stableCount = 0;

  void setMoving(bool v) => _moving = v;

  double fuse(double rawRssi) {
    final cleaned = _outlier.clean(rawRssi);
    final kalman  = _kalman.update(cleaned);
    final meters  = DistanceConfig.rssiToMeters(kalman);

    _maWindow.add(meters);
    if (_maWindow.length > 10) _maWindow.removeAt(0);
    final ma = _maWindow.reduce((a, b) => a + b) / _maWindow.length;

    // MA fallback: if Kalman diverges > 30% from MA, trust MA
    final useMa = _maWindow.length >= 6 &&
        (meters - ma).abs() / (ma + 0.1) > 0.3;
    final effective = useMa ? ma : meters;

    _distHist.add(effective);
    if (_distHist.length > 8) _distHist.removeAt(0);

    double result;
    if (_moving) {
      _stableCount = 0;
      result = effective * 0.6 + _lastDist * 0.4;
    } else {
      _stableCount++;
      if (_stableCount > 3 && _distHist.length >= 5) {
        final avg = _distHist.reduce((a, b) => a + b) / _distHist.length;
        result = avg * 0.9 + effective * 0.1;
      } else {
        result = effective * 0.5 + _lastDist * 0.5;
      }
    }
    _lastDist = result;
    return result;
  }

  double get kalmanValue   => _kalman.value;
  double get maVariance {
    if (_maWindow.length < 2) return 999;
    final mean = _maWindow.reduce((a, b) => a + b) / _maWindow.length;
    return _maWindow.map((x) => math.pow(x - mean, 2).toDouble()).reduce((a, b) => a + b) / _maWindow.length;
  }
  String get fusionMode    => _moving ? 'IMU-weighted' : 'RSSI-stable';
}

// ══════════════════════════════════════════
// CONFIDENCE SCORER
// Inputs: RSSI variance, GPS accuracy, motion
// ══════════════════════════════════════════
enum ConfidenceLevel { high, medium, low }
extension ConfidenceLevelExt on ConfidenceLevel {
  String get label { switch (this) { case ConfidenceLevel.high: return 'HIGH'; case ConfidenceLevel.medium: return 'MED'; case ConfidenceLevel.low: return 'LOW'; } }
  Color  get color { switch (this) { case ConfidenceLevel.high: return kGreen; case ConfidenceLevel.medium: return kYellow; case ConfidenceLevel.low: return kRed; } }
}

class ConfidenceScorer {
  double _rssiVariance = 999;
  double _gpsAccuracy  = 999;
  bool   _moving       = false;

  void updateRssi(double v) => _rssiVariance = v;
  void updateGps(double a)  => _gpsAccuracy  = a;
  void updateMotion(bool m) => _moving       = m;

  double get score {
    final rssiScore = (1.0 - (_rssiVariance.clamp(0, 100) / 100)).clamp(0.0, 1.0);
    final gpsScore  = _gpsAccuracy < 999
        ? (1.0 - (_gpsAccuracy.clamp(5, 50) - 5) / 45).clamp(0.0, 1.0)
        : 0.4;
    final movePenalty = _moving ? 0.15 : 0.0;
    return ((rssiScore * 0.6 + gpsScore * 0.4) - movePenalty).clamp(0.0, 1.0);
  }

  ConfidenceLevel get level {
    final s = score;
    if (s > 0.70) return ConfidenceLevel.high;
    if (s > 0.40) return ConfidenceLevel.medium;
    return ConfidenceLevel.low;
  }
}

// ══════════════════════════════════════════
// COMPASS FILTER — LPF + dead zone
// α=0.15, ignore < 5°
// ══════════════════════════════════════════
class CompassFilter {
  double _smoothed  = 0;
  static const double _alpha    = 0.15;
  static const double _deadZone = 5.0;

  double update(double raw) {
    double diff = raw - _smoothed;
    while (diff >  180) diff -= 360;
    while (diff < -180) diff += 360;
    if (diff.abs() < _deadZone) return _smoothed;
    _smoothed += _alpha * diff;
    while (_smoothed >  360) _smoothed -= 360;
    while (_smoothed <    0) _smoothed += 360;
    return _smoothed;
  }

  double get value => _smoothed;
}

// ══════════════════════════════════════════
// DIRECTION ENGINE
// Source priority:
//   1. GPS bearing (when available + accurate + FAR mode)
//   2. Movement-based RSSI trend (when moving, BLE mode)
//   3. Last known direction
//
// Direction lock: must see same quadrant N frames before flip
// ══════════════════════════════════════════
enum DirectionSource { gps, bleTrend, lastKnown, unknown }

class DirectionResult {
  final double?         arrowAngle;   // radians, null = hide arrow
  final String          label;
  final DirectionSource source;
  const DirectionResult({this.arrowAngle, required this.label, required this.source});
}

class DirectionEngine {
  final List<double> _rssiTrend    = [];    // distance history for trend
  String?            _lockedLabel;
  double?            _lockedAngle;
  int                _lockConfirm  = 0;
  String?            _pendingLabel;
  double?            _pendingAngle;

  // ── GPS-based bearing
  static double gpsAngleRad(double la1, double lo1, double la2, double lo2, double heading) {
    final b = _bearing(la1, lo1, la2, lo2);
    return _normalizeRad((b - heading) * math.pi / 180);
  }

  static String gpsBearingLabel(double la1, double lo1, double la2, double lo2, double heading) {
    final b = _bearing(la1, lo1, la2, lo2);
    double d = b - heading;
    while (d >  180) d -= 360;
    while (d < -180) d += 360;
    if (d.abs()  <= 22.5) return 'Straight ahead';
    if (d > 22.5 && d <=  67.5) return 'Ahead-right';
    if (d > 67.5 && d <= 112.5) return 'Turn right';
    if (d > 112.5)               return 'Behind-right';
    if (d.abs() > 157.5)         return 'Behind you';
    if (d < -22.5  && d >= -67.5)  return 'Ahead-left';
    if (d < -67.5  && d >= -112.5) return 'Turn left';
    return 'Behind-left';
  }

  static double _bearing(double la1, double lo1, double la2, double lo2) {
    final dLon = _r(lo2 - lo1);
    final y = math.sin(dLon) * math.cos(_r(la2));
    final x = math.cos(_r(la1)) * math.sin(_r(la2)) - math.sin(_r(la1)) * math.cos(_r(la2)) * math.cos(dLon);
    return (_d(math.atan2(y, x)) + 360) % 360;
  }

  /// BLE trend direction + direction lock hysteresis
  DirectionResult bleTrend(double distMeters, bool isMoving, double heading) {
    _rssiTrend.add(distMeters);
    if (_rssiTrend.length > 8) _rssiTrend.removeAt(0);

    if (!isMoving) {
      return const DirectionResult(label: 'Walk to detect direction', source: DirectionSource.unknown);
    }
    if (_rssiTrend.length < 5) {
      return const DirectionResult(label: 'Detecting direction...', source: DirectionSource.unknown);
    }

    final recent = (_rssiTrend.last + _rssiTrend[_rssiTrend.length - 2]) / 2;
    final older  = (_rssiTrend[_rssiTrend.length - 3] + _rssiTrend[_rssiTrend.length - 4]) / 2;
    final delta  = recent - older;
    const thresh = 0.5;

    double? newAngle;
    String  newLabel;
    if (delta < -thresh) {
      newAngle = 0;                // ↑ — getting closer: forward
      newLabel = 'Getting closer — keep going';
    } else if (delta > thresh) {
      newAngle = math.pi;          // ↓ — moving away: turn around
      newLabel = 'Moving away — turn around';
    } else {
      newAngle = math.pi / 2;      // → — stable: sweep right
      newLabel = 'Stable — sweep slowly';
    }

    // Direction lock: prevent flip-flopping
    if (newLabel == _pendingLabel) {
      _lockConfirm++;
      if (_lockConfirm >= kDirLockFrames) {
        _lockedLabel = newLabel;
        _lockedAngle = newAngle;
      }
    } else {
      _pendingLabel = newLabel;
      _pendingAngle = newAngle;
      _lockConfirm  = 1;
    }

    final angle = _lockedAngle ?? newAngle;
    final label = _lockedLabel ?? newLabel;
    return DirectionResult(arrowAngle: angle, label: label, source: DirectionSource.bleTrend);
  }

  void reset() {
    _rssiTrend.clear(); _lockedLabel = null; _lockedAngle = null;
    _lockConfirm = 0; _pendingLabel = null; _pendingAngle = null;
  }

  static double _normalizeRad(double r) {
    while (r >  math.pi) r -= 2 * math.pi;
    while (r < -math.pi) r += 2 * math.pi;
    return r;
  }

  static double _r(double d) => d * math.pi / 180;
  static double _d(double r) => r * 180 / math.pi;

  static double distBetween(double la1, double lo1, double la2, double lo2) =>
      Geolocator.distanceBetween(la1, lo1, la2, lo2);

  static String fmtDist(double m) =>
      m < 1000 ? '${m.toStringAsFixed(0)}m' : '${(m / 1000).toStringAsFixed(1)}km';
}

// ══════════════════════════════════════════
// LAST-SEEN SNAPSHOT
// ══════════════════════════════════════════
class LastSeenSnapshot {
  double?   distMeters;
  double?   arrowAngle;
  String?   label;
  DateTime? at;

  void record({required double dist, double? angle, required String lbl}) {
    distMeters = dist; arrowAngle = angle; label = lbl; at = DateTime.now();
  }

  bool get hasData => distMeters != null;

  String get ageStr {
    if (at == null) return '';
    final s = DateTime.now().difference(at!).inSeconds;
    return s < 60 ? '${s}s ago' : '${(s / 60).round()}m ago';
  }
}

// ══════════════════════════════════════════
// PEER DATA — typed + validated
// Includes roomCode + deviceId + timestamp
// ══════════════════════════════════════════
class PeerData {
  final double rssi;
  final double? lat, lon;
  final double heading;
  final int    timestamp;
  final String roomCode;
  final String deviceId;

  PeerData({required this.rssi, this.lat, this.lon, required this.heading,
    required this.timestamp, required this.roomCode, required this.deviceId});

  Map<String, dynamic> toJson() => {
    'rssi': rssi, 'lat': lat, 'lon': lon, 'heading': heading,
    'ts': timestamp, 'rc': roomCode, 'did': deviceId,
  };

  static PeerData? fromJson(String raw, {
    required String expectedRoom,
    required String expectedDevice,
  }) {
    try {
      final m  = jsonDecode(raw) as Map<String, dynamic>;
      final rc = m['rc']  as String? ?? '';
      final did = m['did'] as String? ?? '';
      final ts  = m['ts']  as int?    ?? 0;
      if (rc != expectedRoom) return null;
      if (did.isNotEmpty && expectedDevice.isNotEmpty && did != expectedDevice) return null;
      if (DateTime.now().millisecondsSinceEpoch - ts > kMaxPacketAgeMs) return null;
      return PeerData(
        rssi: (m['rssi'] as num).toDouble(),
        lat:  m['lat'] != null ? (m['lat'] as num).toDouble() : null,
        lon:  m['lon'] != null ? (m['lon'] as num).toDouble() : null,
        heading: (m['heading'] as num).toDouble(),
        timestamp: ts, roomCode: rc, deviceId: did,
      );
    } catch (_) { return null; }
  }
}

// ══════════════════════════════════════════
// IMU TRACKER
// ══════════════════════════════════════════
class IMUTracker {
  double _lastMag = 0; bool _moving = false;
  void update(double x, double y, double z) {
    final mag = math.sqrt(x*x + y*y + z*z);
    _moving   = (mag - _lastMag).abs() > 1.2;
    _lastMag  = mag;
  }
  bool get isMoving => _moving;
}

// ══════════════════════════════════════════
// GPS SERVICE
// ══════════════════════════════════════════
class LocationService {
  static Future<Position?> get() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
      return await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
    } catch (_) { return null; }
  }
}

// ══════════════════════════════════════════
// NEARBY CONNECTIONS MANAGER
// Validates: roomCode + deviceId + packet age
// ══════════════════════════════════════════
class NearbyManager {
  static final Nearby _nearby = Nearby();
  static bool _advertising = false, _discovering = false;
  static String? _roomCode, _pairedId;

  static Function(String id, String name)? onFriendFound;
  static Function(String id)? onFriendLost;
  static Function(PeerData)? onPeerData;

  static Future<void> startAdvertising(String name, String roomCode, String pairedId) async {
    if (_advertising) return;
    _roomCode = roomCode; _pairedId = pairedId;
    try {
      await _nearby.startAdvertising(name, Strategy.P2P_POINT_TO_POINT,
        onConnectionInitiated: (id, info) async {
          await _nearby.acceptConnection(id,
            onPayLoadRecieved: _onPayload,
            onPayloadTransferUpdate: (_, __) {});
        },
        onConnectionResult: (id, status) {
          if (status == Status.CONNECTED) {
            SharedBleState.nearbyEndpointId = id;
            onFriendFound?.call(id, 'Friend');
          }
        },
        onDisconnected: (id) {
          if (SharedBleState.nearbyEndpointId == id) SharedBleState.nearbyEndpointId = null;
          onFriendLost?.call(id);
        },
        serviceId: 'com.fmf.$roomCode',
      );
      _advertising = true;
    } catch (e) { debugPrint('NearbyAdv: $e'); }
  }

  static Future<void> startDiscovery(String name, String roomCode, String pairedId) async {
    if (_discovering) return;
    _roomCode = roomCode; _pairedId = pairedId;
    try {
      await _nearby.startDiscovery(name, Strategy.P2P_POINT_TO_POINT,
        onEndpointFound: (id, endName, _) {
          SharedBleState.nearbyEndpointId   = id;
          SharedBleState.nearbyEndpointName = endName;
          _nearby.requestConnection(name, id,
            onConnectionInitiated: (id2, info) async {
              await _nearby.acceptConnection(id2,
                onPayLoadRecieved: _onPayload,
                onPayloadTransferUpdate: (_, __) {});
            },
            onConnectionResult: (id2, status) {
              if (status == Status.CONNECTED) onFriendFound?.call(id2, endName);
            },
            onDisconnected: (id2) => onFriendLost?.call(id2),
          );
        },
        onEndpointLost: (id) => onFriendLost?.call(id ?? ''),
        serviceId: 'com.fmf.$roomCode',
      );
      _discovering = true;
    } catch (e) { debugPrint('NearbyDisc: $e'); }
  }

  static void _onPayload(String id, Payload p) {
    if (p.type != PayloadType.BYTES || p.bytes == null) return;
    if (_roomCode == null) return;
    final data = PeerData.fromJson(String.fromCharCodes(p.bytes!),
        expectedRoom: _roomCode!, expectedDevice: _pairedId ?? '');
    if (data != null) onPeerData?.call(data);
  }

  static Future<void> sendPeerData(PeerData data) async {
    if (SharedBleState.nearbyEndpointId == null) return;
    try {
      await _nearby.sendBytesPayload(SharedBleState.nearbyEndpointId!,
          Uint8List.fromList(jsonEncode(data.toJson()).codeUnits));
    } catch (_) {}
  }

  static Future<void> stopAll() async {
    try {
      if (_advertising) await _nearby.stopAdvertising();
      if (_discovering) await _nearby.stopDiscovery();
      _advertising = false; _discovering = false;
    } catch (_) {}
  }
}

// ══════════════════════════════════════════
// PERMISSION HELPER — in-app first, settings only if denied forever
// ══════════════════════════════════════════
class PermHelper {
  static Future<bool> bluetooth(BuildContext ctx) async {
    final state = await FlutterBluePlus.adapterState.first;
    if (state == BluetoothAdapterState.on) return true;
    if (!ctx.mounted) return false;
    await _showDialog(ctx, title: 'Bluetooth required',
        msg: "Please turn on Bluetooth to scan for your friend's device.",
        icon: Icons.bluetooth_rounded, color: kPurple);
    return false;
  }

  static Future<bool> location(BuildContext ctx) async {
    var status = await Permission.location.status;
    if (status.isGranted) return true;
    if (status.isDenied) {
      if (ctx.mounted) {
        final ok = await _showConfirm(ctx, title: 'Location needed',
            msg: 'Used for GPS tracking and Bluetooth scanning.',
            icon: Icons.location_on_rounded, color: kGreen, actionLabel: 'Allow');
        if (!ok) return false;
      }
      status = await Permission.location.request();
    }
    if (status.isPermanentlyDenied && ctx.mounted) {
      await _showDialog(ctx, title: 'Location blocked',
          msg: 'Enable Location in App Settings.',
          icon: Icons.settings_rounded, color: kYellow,
          action: 'Open Settings', onAction: openAppSettings);
      return false;
    }
    return status.isGranted;
  }

  static Future<bool> nearby(BuildContext ctx) async {
    final needed = [
      Permission.location, Permission.bluetoothScan,
      Permission.bluetoothConnect, Permission.bluetoothAdvertise,
      Permission.nearbyWifiDevices,
    ];
    final missing = <Permission>[];
    for (final p in needed) { if (!(await p.status).isGranted) missing.add(p); }
    if (missing.isEmpty) return true;
    if (ctx.mounted) {
      final ok = await _showConfirm(ctx, title: 'Permissions required',
          msg: 'WiFi Direct needs Bluetooth, Location, and Nearby Devices permissions.',
          icon: Icons.wifi_rounded, color: kTeal, actionLabel: 'Grant');
      if (!ok) return false;
    }
    final results = await missing.request();
    if (results.values.any((s) => s.isPermanentlyDenied) && ctx.mounted) {
      await _showDialog(ctx, title: 'Permissions blocked',
          msg: 'Enable them in App Settings.',
          icon: Icons.settings_rounded, color: kYellow,
          action: 'Open Settings', onAction: openAppSettings);
      return false;
    }
    return results.values.every((s) => s.isGranted || s.isLimited);
  }

  static Future<void> _showDialog(BuildContext ctx,
      {required String title, required String msg,
       required IconData icon, required Color color,
       String? action, VoidCallback? onAction}) async {
    await showDialog(context: ctx, builder: (_) => _PermDialog(
        title: title, msg: msg, icon: icon, color: color, action: action, onAction: onAction));
  }

  static Future<bool> _showConfirm(BuildContext ctx,
      {required String title, required String msg,
       required IconData icon, required Color color,
       required String actionLabel}) async {
    final r = await showDialog<bool>(context: ctx, builder: (_) => _PermDialog(
        title: title, msg: msg, icon: icon, color: color,
        action: actionLabel, onAction: null, returnValue: true));
    return r ?? false;
  }
}

class _PermDialog extends StatelessWidget {
  final String title, msg; final IconData icon; final Color color;
  final String? action; final VoidCallback? onAction; final bool? returnValue;
  const _PermDialog({required this.title, required this.msg, required this.icon,
      required this.color, this.action, this.onAction, this.returnValue});

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: kCard,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    icon: Container(width: 52, height: 52,
        decoration: BoxDecoration(color: color.withOpacity(0.15), shape: BoxShape.circle),
        child: Icon(icon, color: color, size: 26)),
    title: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 18), textAlign: TextAlign.center),
    content: Text(msg, style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 14, height: 1.5), textAlign: TextAlign.center),
    actions: [
      if (action != null)
        TextButton(
          onPressed: () { Navigator.pop(context, returnValue ?? true); onAction?.call(); },
          child: Text(action!, style: TextStyle(color: color, fontWeight: FontWeight.w600))),
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(action == null ? 'OK' : 'Cancel', style: TextStyle(color: Colors.white.withOpacity(0.5)))),
    ],
  );
}

// ══════════════════════════════════════════
// SHARED STATE
// ══════════════════════════════════════════
class SharedBleState {
  static BluetoothDevice? pairedDevice;
  static String? pairedDeviceName;
  static String? pairedDeviceId;
  static String? roomCode;
  static String? myName;
  static String? nearbyEndpointId;
  static String? nearbyEndpointName;
  static bool get hasPairedDevice => pairedDevice != null;

  static void pair(BluetoothDevice d, String name) {
    pairedDevice = d; pairedDeviceName = name; pairedDeviceId = d.remoteId.str;
  }
  static void unpair() {
    pairedDevice = null; pairedDeviceName = null; pairedDeviceId = null; nearbyEndpointId = null;
  }
  static void setRoom(String code, String name) { roomCode = code; myName = name; }
}

enum ProximityLevel { near, medium, far, unknown }
extension PLExt on ProximityLevel {
  Color get color { switch (this) { case ProximityLevel.near: return kGreen; case ProximityLevel.medium: return kYellow; case ProximityLevel.far: return kRed; case ProximityLevel.unknown: return Colors.white24; } }
  String get label { switch (this) { case ProximityLevel.near: return 'NEAR'; case ProximityLevel.medium: return 'MEDIUM'; case ProximityLevel.far: return 'FAR'; case ProximityLevel.unknown: return '...'; } }
  static ProximityLevel fromMeters(double m) { if (m < 5) return ProximityLevel.near; if (m < 20) return ProximityLevel.medium; return ProximityLevel.far; }
}

class RoomSession {
  static String? activeCode;
  static String generate() { final c = 'FMF-${(math.Random().nextInt(9000) + 1000)}'; activeCode = c; return c; }
  static bool validate(String s) => RegExp(r'^FMF-\d{4}$').hasMatch(s.trim().toUpperCase());
}

// ══════════════════════════════════════════
// APP
// ══════════════════════════════════════════
class FindMyFriendApp extends StatelessWidget {
  const FindMyFriendApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Find My Friend', debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: kBg,
        colorScheme: const ColorScheme.dark(primary: kPurple, secondary: kTeal, surface: kCard)),
    initialRoute: '/',
    routes: { '/': (_) => const HomeScreen(), '/host': (_) => const HostScreen(), '/join': (_) => const JoinScreen() },
    onGenerateRoute: (s) {
      if (s.name == '/chat') { final a = s.arguments as Map<String, String>; return MaterialPageRoute(builder: (_) => ChatScreen(roomCode: a['roomCode']!, role: a['role']!, displayName: a['displayName'] ?? 'Me')); }
      if (s.name == '/radar') { final a = s.arguments as Map<String, dynamic>; return MaterialPageRoute(builder: (_) => RadarScreen(device: a['device'] as BluetoothDevice, deviceName: a['deviceName'] as String, fromChat: a['fromChat'] as bool? ?? false)); }
      if (s.name == '/calibrate') { final a = s.arguments as Map<String, dynamic>; return MaterialPageRoute(builder: (_) => CalibrationScreen(device: a['device'] as BluetoothDevice)); }
      return null;
    },
  );
}

// ══════════════════════════════════════════
// HOME SCREEN
// ══════════════════════════════════════════
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade;
  late Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.15),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          _GlowBlob(color: kPurple, top: -100, left: -80),
          _GlowBlob(color: kTeal, bottom: -120, right: -80, size: 300),

          SafeArea(
            child: FadeTransition(
              opacity: _fade,
              child: SlideTransition(
                position: _slide,
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight:
                            MediaQuery.of(context).size.height -
                                MediaQuery.of(context).padding.top -
                                20,
                      ),
                      child: IntrinsicHeight(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 64),

                            Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: kPurple.withOpacity(0.15),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: kPurple.withOpacity(0.3),
                                ),
                              ),
                              child: const Icon(
                                Icons.radar_rounded,
                                color: kPurple,
                                size: 32,
                              ),
                            ),

                            const SizedBox(height: 32),

                            const Text(
                              'Find My\nFriend',
                              style: TextStyle(
                                fontSize: 48,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                height: 1.1,
                                letterSpacing: -1.5,
                              ),
                            ),

                            const SizedBox(height: 12),

                            Text(
                              'Find your people — works offline\nBLE + WiFi Direct + GPS.',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.white.withOpacity(0.45),
                                height: 1.6,
                              ),
                            ),

                            const Spacer(),

                            Container(
                              height: 1,
                              color: Colors.white.withOpacity(0.06),
                            ),

                            const SizedBox(height: 32),

                            _PrimaryButton(
                              label: 'Host',
                              sublabel: 'Create a room & share code',
                              icon: Icons.wifi_tethering_rounded,
                              onTap: () =>
                                  Navigator.pushNamed(context, '/host'),
                            ),

                            const SizedBox(height: 14),

                            _SecondaryButton(
                              label: 'Join',
                              sublabel: 'Enter a room code',
                              icon: Icons.sensors_rounded,
                              onTap: () =>
                                  Navigator.pushNamed(context, '/join'),
                            ),

                            const SizedBox(height: 48),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════
// HOST SCREEN
// ══════════════════════════════════════════
class HostScreen extends StatefulWidget { const HostScreen({super.key}); @override State<HostScreen> createState() => _HostScreenState(); }
class _HostScreenState extends State<HostScreen> with SingleTickerProviderStateMixin {
  late AnimationController _pulse; late Animation<double> _pulseAnim;
  late String _roomCode; final _nameCtrl = TextEditingController(text: 'Host'); bool _nearbyActive = false;

  @override void initState() { super.initState(); _roomCode = RoomSession.generate(); SharedBleState.setRoom(_roomCode, 'Host'); _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat(reverse: true); _pulseAnim = Tween<double>(begin: 0.85, end: 1.15).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)); _initNearby(); }
  @override void dispose() { _pulse.dispose(); _nameCtrl.dispose(); super.dispose(); }

  Future<void> _initNearby() async {
    final ok = await PermHelper.nearby(context); if (!ok || !mounted) return;
    final name = _nameCtrl.text.trim().isEmpty ? 'Host' : _nameCtrl.text.trim();
    await NearbyManager.startAdvertising(name, _roomCode, SharedBleState.pairedDeviceId ?? '');
    if (mounted) setState(() => _nearbyActive = true);
  }

  void _goToChat() {
    final name = _nameCtrl.text.trim().isEmpty ? 'Host' : _nameCtrl.text.trim();
    SharedBleState.setRoom(_roomCode, name);
    Navigator.pushReplacementNamed(context, '/chat', arguments: {'roomCode': _roomCode, 'role': 'host', 'displayName': name});
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: Stack(children: [
    _GlowBlob(color: kPurple, top: -80, size: 320, opacity: 0.18),
    SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 28), child: Column(children: [
      const SizedBox(height: 12),
      Row(children: [_BackButton(onTap: () { NearbyManager.stopAll(); Navigator.pop(context); }), const Spacer(), _StatusChip(label: _nearbyActive ? 'Broadcasting' : 'Waiting', color: kPurple)]),
      const SizedBox(height: 36),
      AnimatedBuilder(animation: _pulseAnim, builder: (_, __) => Stack(alignment: Alignment.center, children: [Transform.scale(scale: _pulseAnim.value * 1.2, child: _Ring(color: kPurple, size: 120, opacity: 0.1)), _CoreIcon(icon: Icons.wifi_tethering_rounded, color: kPurple, size: 72)])),
      const SizedBox(height: 24),
      const Text('Your Room', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: -0.8)),
      const SizedBox(height: 6),
      Text(_nearbyActive ? 'WiFi Direct active — friend auto-connects' : 'Share the code with your friend', style: TextStyle(fontSize: 14, color: Colors.white.withOpacity(0.4))),
      const SizedBox(height: 20),
      _inputField(controller: _nameCtrl, hint: 'Your display name', icon: Icons.person_rounded),
      const SizedBox(height: 20),
      GestureDetector(
        onTap: () { Clipboard.setData(ClipboardData(text: _roomCode)); ScaffoldMessenger.of(context).showSnackBar(_snackBar('Code copied!')); },
        child: Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18), decoration: BoxDecoration(color: kPurple.withOpacity(0.12), borderRadius: BorderRadius.circular(18), border: Border.all(color: kPurple.withOpacity(0.3))),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [Text(_roomCode, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: kPurple, letterSpacing: 5)), const SizedBox(width: 14), Icon(Icons.copy_rounded, color: kPurple.withOpacity(0.6), size: 18)]))),
      const SizedBox(height: 20),
      Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
          child: QrImageView(data: _roomCode, version: QrVersions.auto, size: 180, backgroundColor: Colors.white, eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: kBg), dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: kBg))),
      const SizedBox(height: 12),
      Text('Tap code to copy  •  Friend types or scans', style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.25))),
      if (_nearbyActive) ...[const SizedBox(height: 16), _InfoBanner(icon: Icons.wifi_rounded, color: kTeal, text: 'WiFi Direct: auto-connect when friend is nearby')],
      const SizedBox(height: 28),
      _PrimaryButton(label: 'Open Chat Room', sublabel: 'Chat + radar + location', icon: Icons.chat_bubble_rounded, onTap: _goToChat),
      const SizedBox(height: 32),
    ]))),
  ]));
}

// ══════════════════════════════════════════
// JOIN SCREEN
// ══════════════════════════════════════════
class JoinScreen extends StatefulWidget { const JoinScreen({super.key}); @override State<JoinScreen> createState() => _JoinScreenState(); }
class _JoinScreenState extends State<JoinScreen> with SingleTickerProviderStateMixin {
  late AnimationController _scanCtrl; late Animation<double> _rotateAnim;
  final _codeCtrl = TextEditingController(); final _nameCtrl = TextEditingController(text: 'Guest');
  final List<ScanResult> _devices = []; bool _isScanning = false, _isConnecting = false, _nearbyActive = false; String _error = '';

  @override void initState() { super.initState(); _scanCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat(); _rotateAnim = Tween<double>(begin: 0, end: 2 * math.pi).animate(CurvedAnimation(parent: _scanCtrl, curve: Curves.linear)); FlutterBluePlus.scanResults.listen((r) { if (mounted) setState(() { _devices.clear(); _devices.addAll(r.where((d) => d.device.platformName.isNotEmpty)); }); }); FlutterBluePlus.isScanning.listen((s) { if (mounted) setState(() => _isScanning = s); }); }
  @override void dispose() { _scanCtrl.dispose(); _codeCtrl.dispose(); _nameCtrl.dispose(); FlutterBluePlus.stopScan(); super.dispose(); }

  Future<void> _startScan() async { final lok = await PermHelper.location(context); if (!lok || !mounted) return; final btk = await PermHelper.bluetooth(context); if (!btk || !mounted) return; setState(() => _devices.clear()); await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12)); }

  void _tryConnect(String code) {
    final name = _nameCtrl.text.trim().isEmpty ? 'Guest' : _nameCtrl.text.trim();
    setState(() { _error = ''; _isConnecting = true; });
    Future.delayed(const Duration(milliseconds: 800), () {
      if (!mounted) return;
      final t = code.trim().toUpperCase();
      if (RoomSession.validate(t)) {
        SharedBleState.setRoom(t, name);
        _startNearbyDiscovery(t, name);
        Navigator.pushReplacementNamed(context, '/chat', arguments: {'roomCode': t, 'role': 'guest', 'displayName': name});
      } else { setState(() { _error = 'Invalid code. Format: FMF-0000'; _isConnecting = false; }); }
    });
  }

  Future<void> _startNearbyDiscovery(String code, String name) async {
    final ok = await PermHelper.nearby(context); if (!ok) return;
    await NearbyManager.startDiscovery(name, code, SharedBleState.pairedDeviceId ?? '');
    if (mounted) setState(() => _nearbyActive = true);
  }

  Future<void> _pairDevice(ScanResult r) async {
    final ok = await PermHelper.bluetooth(context); if (!ok || !mounted) return;
    setState(() => _isConnecting = true);
    try { await r.device.connect(timeout: const Duration(seconds: 10)); SharedBleState.pair(r.device, r.device.platformName); if (mounted) { setState(() => _isConnecting = false); ScaffoldMessenger.of(context).showSnackBar(_snackBar('Paired with ${r.device.platformName}')); } }
    catch (_) { if (mounted) { setState(() => _isConnecting = false); ScaffoldMessenger.of(context).showSnackBar(_snackBar('Connection failed — move closer')); } }
  }

  void _openRadar(ScanResult r) async { if (!SharedBleState.hasPairedDevice || SharedBleState.pairedDeviceId != r.device.remoteId.str) { await _pairDevice(r); if (!SharedBleState.hasPairedDevice) return; } await FlutterBluePlus.stopScan(); if (!mounted) return; Navigator.pushNamed(context, '/radar', arguments: {'device': SharedBleState.pairedDevice!, 'deviceName': SharedBleState.pairedDeviceName!, 'fromChat': false}); }
  void _openCalibrate(ScanResult r) async { if (!SharedBleState.hasPairedDevice || SharedBleState.pairedDeviceId != r.device.remoteId.str) { await _pairDevice(r); if (!SharedBleState.hasPairedDevice) return; } await FlutterBluePlus.stopScan(); if (!mounted) return; Navigator.pushNamed(context, '/calibrate', arguments: {'device': SharedBleState.pairedDevice!}); }

  @override
  Widget build(BuildContext context) => Scaffold(body: Stack(children: [
    _GlowBlob(color: kTeal, top: -80, size: 300, opacity: 0.12),
    SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 28), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 12),
      Row(children: [_BackButton(onTap: () { FlutterBluePlus.stopScan(); Navigator.pop(context); }), const Spacer(), _StatusChip(label: _isScanning ? 'Scanning' : _nearbyActive ? 'Nearby Active' : 'Idle', color: _isScanning ? kTeal : _nearbyActive ? kGreen : Colors.white24)]),
      const SizedBox(height: 32),
      Center(child: AnimatedBuilder(animation: _rotateAnim, builder: (_, __) => Stack(alignment: Alignment.center, children: [_Ring(color: kTeal, size: 160, opacity: 0.1), if (_isScanning) Transform.rotate(angle: _rotateAnim.value, child: CustomPaint(size: const Size(120, 120), painter: _SweepPainter())), _Ring(color: kTeal, size: 100, opacity: 0.15), _CoreIcon(icon: Icons.sensors_rounded, color: kTeal, size: 68)]))),
      const SizedBox(height: 28),
      const Text('Join a Room', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: -0.8)),
      const SizedBox(height: 20),
      _inputField(controller: _nameCtrl, hint: 'Your display name', icon: Icons.person_rounded),
      const SizedBox(height: 16),
      Text('ENTER ROOM CODE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white.withOpacity(0.3), letterSpacing: 1.5)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: Container(decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: _error.isNotEmpty ? Colors.redAccent.withOpacity(0.5) : Colors.white.withOpacity(0.08))), child: TextField(controller: _codeCtrl, textCapitalization: TextCapitalization.characters, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: 3), decoration: InputDecoration(hintText: 'FMF-0000', hintStyle: TextStyle(color: Colors.white.withOpacity(0.2), fontSize: 18, letterSpacing: 3), border: InputBorder.none, contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18)), onChanged: (_) => setState(() => _error = '')))),
        const SizedBox(width: 10),
        GestureDetector(onTap: _isConnecting ? null : () => _tryConnect(_codeCtrl.text), child: Container(width: 56, height: 56, decoration: BoxDecoration(color: kPurple, borderRadius: BorderRadius.circular(16), boxShadow: [BoxShadow(color: kPurple.withOpacity(0.35), blurRadius: 16, offset: const Offset(0, 6))]), child: _isConnecting ? const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 22))),
      ]),
      if (_error.isNotEmpty) ...[const SizedBox(height: 8), Text(_error, style: const TextStyle(color: Colors.redAccent, fontSize: 13))],
      if (SharedBleState.hasPairedDevice) ...[const SizedBox(height: 14), Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: kGreen.withOpacity(0.08), borderRadius: BorderRadius.circular(14), border: Border.all(color: kGreen.withOpacity(0.25))), child: Row(children: [const Icon(Icons.bluetooth_connected_rounded, color: kGreen, size: 16), const SizedBox(width: 8), Expanded(child: Text('Paired: ${SharedBleState.pairedDeviceName}', style: const TextStyle(fontSize: 12, color: kGreen, fontWeight: FontWeight.w600))), GestureDetector(onTap: () { SharedBleState.unpair(); setState(() {}); }, child: Icon(Icons.close_rounded, color: Colors.white.withOpacity(0.4), size: 16))]))],
      const SizedBox(height: 28),
      Row(children: [Text('NEARBY DEVICES', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white.withOpacity(0.3), letterSpacing: 1.5)), const Spacer(), GestureDetector(onTap: _isScanning ? FlutterBluePlus.stopScan : _startScan, child: Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5), decoration: BoxDecoration(color: _isScanning ? Colors.red.withOpacity(0.12) : kTeal.withOpacity(0.12), borderRadius: BorderRadius.circular(20), border: Border.all(color: _isScanning ? Colors.red.withOpacity(0.3) : kTeal.withOpacity(0.3))), child: Text(_isScanning ? 'Stop' : 'Scan', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _isScanning ? Colors.redAccent : kTeal))))]),
      const SizedBox(height: 10),
      _devices.isEmpty ? _EmptyDeviceCard(isScanning: _isScanning) : Column(children: _devices.map((r) => Padding(padding: const EdgeInsets.only(bottom: 10), child: _DeviceCard(name: r.device.platformName, rssi: r.rssi, isPaired: SharedBleState.pairedDeviceId == r.device.remoteId.str, onTap: () => _openRadar(r), onLongPress: () => _openCalibrate(r)))).toList()),
      if (_devices.isNotEmpty) ...[const SizedBox(height: 12), _InfoBanner(icon: Icons.tips_and_updates_rounded, color: kTeal, text: 'Tap → Pair & Radar    Long press → Calibrate')],
      const SizedBox(height: 40),
    ]))),
  ]));
}

// ══════════════════════════════════════════
// CALIBRATION SCREEN
// ══════════════════════════════════════════
class CalibrationScreen extends StatefulWidget {
  final BluetoothDevice device;
  const CalibrationScreen({super.key, required this.device});
  @override State<CalibrationScreen> createState() => _CalibrationScreenState();
}
class _CalibrationScreenState extends State<CalibrationScreen> {
  final List<double> _readings = []; Timer? _timer; bool _done = false;
  static const int _target = 20;
  @override void initState() { super.initState(); _collect(); }
  void _collect() { _timer = Timer.periodic(const Duration(milliseconds: 500), (_) async { try { final rssi = await widget.device.readRssi(); if (mounted) setState(() => _readings.add(rssi.toDouble())); if (_readings.length >= _target) { _timer?.cancel(); DistanceConfig.calibrate(_readings); if (mounted) setState(() => _done = true); } } catch (_) { _timer?.cancel(); } }); }
  @override void dispose() { _timer?.cancel(); super.dispose(); }
  double get _avg => _readings.isEmpty ? 0 : _readings.reduce((a, b) => a + b) / _readings.length;

  @override
  Widget build(BuildContext context) {
    final p = (_readings.length / _target).clamp(0.0, 1.0);
    return Scaffold(body: Stack(children: [
      _GlowBlob(color: kPurple, top: -80, size: 300, opacity: 0.18),
      SafeArea(child: Padding(padding: const EdgeInsets.all(28), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _BackButton(onTap: () => Navigator.pop(context)), const SizedBox(height: 40),
        const Text('Calibrate\nDistance', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w700, color: Colors.white, height: 1.1, letterSpacing: -1.2)),
        const SizedBox(height: 16),
        Text(_done ? 'Done! txPower = ${_avg.toStringAsFixed(1)} dBm' : 'Hold phones exactly 1 meter apart and stay still.', style: TextStyle(fontSize: 15, color: Colors.white.withOpacity(0.5), height: 1.5)),
        const SizedBox(height: 40),
        Container(padding: const EdgeInsets.all(24), decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white.withOpacity(0.07))),
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Readings', style: TextStyle(fontSize: 13, color: Colors.white.withOpacity(0.5))), Text('${_readings.length} / $_target', style: const TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w700))]),
            const SizedBox(height: 12),
            ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(value: p, minHeight: 10, backgroundColor: Colors.white.withOpacity(0.07), valueColor: const AlwaysStoppedAnimation(kPurple))),
            if (_readings.isNotEmpty) ...[const SizedBox(height: 16), Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [_CalibStat(label: 'Current', value: '${_readings.last.toInt()} dBm'), _CalibStat(label: 'Average', value: '${_avg.toStringAsFixed(1)} dBm'), _CalibStat(label: 'Status', value: _done ? 'Done ✓' : 'Collecting')])],
          ])),
        if (_done) ...[
          const SizedBox(height: 20),
          Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: kGreen.withOpacity(0.08), borderRadius: BorderRadius.circular(14), border: Border.all(color: kGreen.withOpacity(0.25))),
              child: Text('txPower = ${DistanceConfig.txPower.toStringAsFixed(1)} dBm\npathLossN = ${DistanceConfig.pathLossN}\nCalibrated — distance is now accurate.', style: TextStyle(fontSize: 13, color: Colors.white.withOpacity(0.6), height: 1.5))),
          const SizedBox(height: 20),
          _PrimaryButton(label: 'Done', sublabel: 'Distance calibrated', icon: Icons.check_rounded, onTap: () => Navigator.pop(context)),
        ],
      ]))),
    ]));
  }
}
class _CalibStat extends StatelessWidget {
  final String label, value; const _CalibStat({required this.label, required this.value});
  @override Widget build(BuildContext context) => Column(children: [Text(label, style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.3))), const SizedBox(height: 4), Text(value, style: const TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w700))]);
}

// ══════════════════════════════════════════════════════════════
// RADAR SCREEN
// Full sensor-fusion pipeline with all improvements applied
// ══════════════════════════════════════════════════════════════
class RadarScreen extends StatefulWidget {
  final BluetoothDevice device; final String deviceName; final bool fromChat;
  const RadarScreen({super.key, required this.device, required this.deviceName, this.fromChat = false});
  @override State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen> with TickerProviderStateMixin {
  // ── Engines
  final _fusion      = SmartFusion();
  final _imu         = IMUTracker();
  final _compass     = CompassFilter();
  final _modeSwitcher = ModeSwitcher();
  final _connSM      = ConnectionStateMachine();
  final _confidence  = ConfidenceScorer();
  final _dirEngine   = DirectionEngine();
  final _lastSeen    = LastSeenSnapshot();

  // ── BLE state
  double _rawRssi    = -100;
  double _distMeters = 999;
  double _compassHeading    = 0;   // filtered sensor heading
  double _uiCompassHeading  = 0;   // extra smooth for UI (0.8 old + 0.2 new)
  bool   _isMoving   = false;
  bool   _wifiConnected = false;

  // ── GPS / peer
  Position? _myPos; double _gpsAccuracy = 999; bool _gpsActive = false;
  double? _friendLat, _friendLon, _peerRssi;
  int?    _peerDataTs;             // timestamp of last peer packet (ms)
  Timer?  _gpsTimer;

  // ── Direction result (computed each frame)
  DirectionResult _dirResult = const DirectionResult(label: 'Initialising...', source: DirectionSource.unknown);
  double? _prevArrowAngle;         // for 70/30 direction smoothing

  // ── Mode + proximity
  TrackingMode   _trackingMode = TrackingMode.unknown;
  ProximityLevel _level        = ProximityLevel.unknown;

  // ── Battery-adaptive scan interval
  Duration get _scanInterval {
    switch (_trackingMode) {
      case TrackingMode.ble:     return const Duration(milliseconds: 500);
      case TrackingMode.wifi:    return const Duration(milliseconds: 1000);
      default:                   return const Duration(milliseconds: 2000);
    }
  }

  Timer? _rssiTimer;
  StreamSubscription? _accelSub, _compassSub;

  late AnimationController _pulseCtrl, _arrowSpinCtrl, _modeSwitchCtrl;
  late Animation<double>   _pulseScale;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);
    _pulseScale = Tween<double>(begin: 0.92, end: 1.08).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _arrowSpinCtrl  = AnimationController(vsync: this, duration: const Duration(milliseconds: 600))..repeat(reverse: true);
    _modeSwitchCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));

    _connSM.onConnecting();
    _startRssi();
    _startIMU();
    _startCompass();
    _startGps();
    _listenNearby();
  }

  // ──────────────────────────────────────
  // BLE RSSI polling — full pipeline
  // ──────────────────────────────────────
  // ──────────────────────────────────────
  // DISTANCE STABILIZATION (PATCH 1)
  // Ignore < 1m change, damp > 10m jumps 30%, clamp 0.5–150m
  // ──────────────────────────────────────
  double _stabilizeDistance(double raw) {
    final prev = _distMeters;
    final delta = (raw - prev).abs();
    double result;
    if (delta < 1.0) {
      result = prev;                            // ignore tiny noise
    } else if (delta > 10.0) {
      result = prev + (raw - prev) * 0.30;     // damp large jumps 30%
    } else {
      result = raw;
    }
    return result.clamp(0.5, 150.0);
  }

  void _startRssi() {
    _rssiTimer?.cancel();
    _rssiTimer = Timer.periodic(_scanInterval, (_) async {
      final device = SharedBleState.pairedDevice ?? widget.device;
      try {
        final raw = await device.readRssi();
        if (!mounted) return;

        _connSM.onConnected();
        _fusion.setMoving(_isMoving);
        final fused = _fusion.fuse(raw.toDouble());
        final dist  = _stabilizeDistance(fused);  // PATCH 1: stabilize

        // Confidence inputs
        _confidence.updateRssi(_fusion.maVariance);
        _confidence.updateMotion(_isMoving);
        if (_gpsActive) _confidence.updateGps(_gpsAccuracy);

        // Mode
        final prevMode = _trackingMode;
        final mode = _modeSwitcher.evaluate(distMeters: dist, bleAvailable: true, wifiAvailable: _wifiConnected);
        if (mode != prevMode) _modeSwitchCtrl.forward(from: 0);

        // Direction — sensor fusion priority
        final dir = _computeDirection(dist);

        // Proximity
        final level = PLExt.fromMeters(dist);
        if (dist < 5)        HapticFeedback.mediumImpact();
        else if (dist < 20)  HapticFeedback.lightImpact();

        // Last-seen update (only when high/medium confidence)
        if (_confidence.level != ConfidenceLevel.low) {
          _lastSeen.record(dist: dist, angle: dir.arrowAngle, lbl: dir.label);
        }

        setState(() {
          _rawRssi = raw.toDouble(); _distMeters = dist;
          _level = level; _trackingMode = mode; _dirResult = dir;
        });

        // Adaptive rate — restart on mode change
        if (mode != prevMode) _startRssi();
      } catch (e) {
        _connSM.onLost();
        if (mounted) {
          setState(() => _trackingMode = TrackingMode.lost);
          _connSM.startReconnect(
            () => device.connect(timeout: const Duration(seconds: 8)),
            () { if (mounted) setState(() {}); },
          );
        }
      }
    });
  }

  /// Sensor fusion: GPS first → BLE trend fallback → last known
  /// PATCH 4: threshold tightened to 20m  PATCH 5: angle smoothing  PATCH 6: LOW→hide
  DirectionResult _computeDirection(double distMeters) {
    // 1. GPS bearing — strict threshold 20m, friend position required
    if (_gpsActive && _gpsAccuracy < 20 && _myPos != null && _friendLat != null) {
      double rawAngle = DirectionEngine.gpsAngleRad(
          _myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!, _compassHeading);
      // PATCH 5: smooth GPS angle: 70% previous + 30% new
      if (_prevArrowAngle != null) {
        double diff = rawAngle - _prevArrowAngle!;
        while (diff >  math.pi) diff -= 2 * math.pi;
        while (diff < -math.pi) diff += 2 * math.pi;
        rawAngle = _prevArrowAngle! + diff * 0.30;
        // normalize
        while (rawAngle >  math.pi) rawAngle -= 2 * math.pi;
        while (rawAngle < -math.pi) rawAngle += 2 * math.pi;
      }
      _prevArrowAngle = rawAngle;
      final label = DirectionEngine.gpsBearingLabel(
          _myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!, _compassHeading);
      return DirectionResult(arrowAngle: rawAngle, label: label, source: DirectionSource.gps);
    }
    // 2. BLE trend (movement-based, with direction lock)
    if (_connSM.isConnected) {
      final bleResult = _dirEngine.bleTrend(distMeters, _isMoving, _compassHeading);
      // PATCH 6: LOW confidence → hide arrow, never mislead
      if (_confidence.level == ConfidenceLevel.low) {
        return const DirectionResult(
          arrowAngle: null,
          label: 'Move or rotate to detect direction',
          source: DirectionSource.bleTrend,
        );
      }
      return bleResult;
    }
    // 3. Last known — show with time-ago for transparency
    if (_lastSeen.hasData) {
      return DirectionResult(
        arrowAngle: _lastSeen.arrowAngle,
        label: 'Last seen: ${_lastSeen.ageStr} — ${_lastSeen.label}',
        source: DirectionSource.lastKnown,
      );
    }
    return const DirectionResult(label: 'Signal Lost', source: DirectionSource.unknown);
  }

  void _startIMU() {
    _accelSub = accelerometerEventStream().listen((e) {
      _imu.update(e.x, e.y, e.z);
      if (mounted) setState(() => _isMoving = _imu.isMoving);
    });
  }

  void _startCompass() {
    _compassSub = FlutterCompass.events?.listen((e) {
      if (e.heading == null || !mounted) return;
      final filtered = _compass.update(e.heading!);
      // PATCH 9: extra UI smoothing — 0.8 × old + 0.2 × new
      double diff = filtered - _uiCompassHeading;
      while (diff >  180) diff -= 360;
      while (diff < -180) diff += 360;
      final uiHeading = _uiCompassHeading + diff * 0.20;
      setState(() {
        _compassHeading   = filtered;
        _uiCompassHeading = (uiHeading % 360 + 360) % 360;
      });
    });
  }

  void _startGps() async {
    final ok = await PermHelper.location(context); if (!ok) return;
    // PATCH 3: send every 1 second for tighter WiFi Direct sync
    _gpsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      try {
        final p = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.best);
        if (!mounted) return;
        setState(() { _myPos = p; _gpsActive = true; _gpsAccuracy = p.accuracy; });
        // Always send GPS + heading to peer when WiFi Direct is connected
        if (SharedBleState.nearbyEndpointId != null) {
          await NearbyManager.sendPeerData(PeerData(
            rssi: _rawRssi, lat: p.latitude, lon: p.longitude,
            heading: _compassHeading,
            timestamp: DateTime.now().millisecondsSinceEpoch,
            roomCode: SharedBleState.roomCode ?? '',
            deviceId: SharedBleState.pairedDeviceId ?? '',
          ));
        }
      } catch (_) {}
    });
  }

  void _listenNearby() {
    NearbyManager.onFriendFound = (_, __) { if (mounted) setState(() => _wifiConnected = true); };
    NearbyManager.onFriendLost  = (_) { if (mounted) setState(() => _wifiConnected = false); };
    NearbyManager.onPeerData    = (data) {
      if (!mounted) return;
      setState(() {
        _friendLat  = data.lat;
        _friendLon  = data.lon;
        _peerRssi   = data.rssi;
        _peerDataTs = data.timestamp;
        // PATCH 2: weighted cross-RSSI — 0.6 × mine + 0.4 × peer
        // Only if both valid values and peer packet is recent (< 5s)
        final peerFresh = _peerDataTs != null &&
            DateTime.now().millisecondsSinceEpoch - _peerDataTs! < kMaxPacketAgeMs;
        if (peerFresh && _peerRssi != null && _rawRssi < 0 && _peerRssi! < 0) {
          final weightedRssi = 0.6 * _rawRssi + 0.4 * _peerRssi!;
          final fused = _fusion.fuse(weightedRssi);
          _distMeters = _stabilizeDistance(fused);
          _level      = PLExt.fromMeters(_distMeters);
        }
      });
    };
  }

  @override
  void dispose() {
    _rssiTimer?.cancel(); _gpsTimer?.cancel();
    _accelSub?.cancel(); _compassSub?.cancel();
    _connSM.dispose(); _pulseCtrl.dispose();
    _arrowSpinCtrl.dispose(); _modeSwitchCtrl.dispose();
    super.dispose();
  }

  // ──────────────────────────────────────
  // BUILD
  // ──────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isLost       = _trackingMode == TrackingMode.lost;
    final proxColor    = isLost ? kRed : _level.color;
    final modeColor    = _trackingMode.color;
    final conf         = _confidence.level;

    // Glow intensity — signal heat feedback
    final glowStrength = isLost ? 0.0 : (_connSM.isConnected ? (1.0 - (_distMeters / 30).clamp(0, 1)) * 0.5 : 0.1);

    return Scaffold(body: Stack(children: [
      // Animated bg — signal heat
      AnimatedContainer(duration: const Duration(milliseconds: 800),
          decoration: BoxDecoration(gradient: RadialGradient(
              colors: [proxColor.withOpacity(0.08 + glowStrength * 0.06), kBg], radius: 1.2))),

      SafeArea(child: Column(children: [

        // ── Top bar
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10), child: Row(children: [
          _BackButton(onTap: () => Navigator.pop(context)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.deviceName, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white)),
            Text(_connSM.statusText, style: TextStyle(fontSize: 11, color: _connSM.statusColor)),
          ])),
          // Mode pill — pulses on switch
          AnimatedBuilder(animation: _modeSwitchCtrl, builder: (_, __) {
            final pulse = math.sin(_modeSwitchCtrl.value * math.pi) * 4;
            return AnimatedContainer(duration: const Duration(milliseconds: 400),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: modeColor.withOpacity(0.13),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: modeColor.withOpacity(0.45)),
                boxShadow: [BoxShadow(color: modeColor.withOpacity(0.2 + pulse * 0.02), blurRadius: 8 + pulse, spreadRadius: pulse / 2)],
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AnimatedSwitcher(duration: const Duration(milliseconds: 300),
                    child: Icon(_trackingMode.icon, color: modeColor, size: 12, key: ValueKey(_trackingMode))),
                const SizedBox(width: 5),
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  AnimatedSwitcher(duration: const Duration(milliseconds: 300),
                      child: Text(_trackingMode.label, key: ValueKey(_trackingMode.label), style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: modeColor, letterSpacing: 0.3))),
                  Text(_trackingMode.sub, style: TextStyle(fontSize: 7.5, color: modeColor.withOpacity(0.7))),
                ]),
              ]));
          }),
        ])),

        // ── Confidence + direction source row
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
          child: Row(children: [
            Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: conf.color.withOpacity(0.10), borderRadius: BorderRadius.circular(8), border: Border.all(color: conf.color.withOpacity(0.25))),
              child: Text('CONF: ${conf.label}', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: conf.color))),
            const SizedBox(width: 8),
            Text(_fusion.fusionMode, style: TextStyle(fontSize: 9, color: Colors.white.withOpacity(0.22))),
            const Spacer(),
            // Direction source badge
            _DirSourceBadge(source: _dirResult.source),
          ])),

        // ── Signal lost / last seen (PATCH 10: full fail-safe display)
        if (isLost)
          Container(margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 4), padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kRed.withOpacity(0.08), borderRadius: BorderRadius.circular(14), border: Border.all(color: kRed.withOpacity(0.2))),
            child: Row(children: [
              const Icon(Icons.signal_wifi_off_rounded, color: kRed, size: 16), const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Signal Lost — ${_connSM.statusText}',
                    style: const TextStyle(fontSize: 12, color: kRed, fontWeight: FontWeight.w700)),
                if (_lastSeen.hasData) ...[const SizedBox(height: 2),
                  Text('└ Last: ${DistanceConfig.fmt(_lastSeen.distMeters!)} • ${_lastSeen.label} • ${_lastSeen.ageStr}',
                      style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.55)))]
                else
                  Text('Move closer to restore signal', style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.45))),
              ])),
            ])),

        // ── GPS accuracy hint
        if (_gpsActive && !isLost)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 1),
            child: Row(children: [
              Icon(Icons.gps_fixed_rounded, color: kBlue.withOpacity(0.5), size: 11), const SizedBox(width: 5),
              Text('GPS ±${_gpsAccuracy.toStringAsFixed(0)}m  ${_dirResult.source == DirectionSource.gps ? "→ GPS bearing" : ""}',
                  style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.28))),
              if (_peerRssi != null) ...[const SizedBox(width: 10), Text('Peer RSSI: ${_peerRssi!.toStringAsFixed(0)} dBm', style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.28)))],
            ])),

        const Spacer(),

        // ── Distance
        AnimatedSwitcher(duration: const Duration(milliseconds: 400),
          child: Text(
            isLost && _lastSeen.hasData
                ? '~${DistanceConfig.fmt(_lastSeen.distMeters!)}'
                : isLost ? 'Lost'
                : DistanceConfig.fmt(_distMeters),
            key: ValueKey(DistanceConfig.fmt(_distMeters)),
            style: TextStyle(fontSize: 54, fontWeight: FontWeight.w800,
                color: isLost ? kRed.withOpacity(0.55) : proxColor, letterSpacing: -2))),
        const SizedBox(height: 4),
        // PATCH 8: Contextual guidance system
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 400),
          child: Text(
            _buildGuidanceHint(isLost, conf),
            key: ValueKey(_buildGuidanceHint(isLost, conf)),
            style: TextStyle(fontSize: 14, color: Colors.white.withOpacity(0.6), fontWeight: FontWeight.w500),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 4),
        AnimatedOpacity(duration: const Duration(milliseconds: 300), opacity: _isMoving ? 1.0 : 0.3,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.directions_walk_rounded, color: proxColor, size: 13), const SizedBox(width: 4),
            Text(_isMoving ? 'Moving — detecting direction' : 'Still — walk to detect',
                style: TextStyle(fontSize: 11, color: proxColor.withOpacity(0.7))),
          ])),
        const SizedBox(height: 20),

        // ── Compass ring + rotating direction arrow
        AnimatedBuilder(animation: _pulseScale, builder: (_, __) =>
          Stack(alignment: Alignment.center, children: [
            // Signal heat: outer glow ring scales with proximity
            Transform.scale(scale: _pulseScale.value * 1.3,
                child: Container(width: 200, height: 200, decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: proxColor.withOpacity(0.06 + glowStrength * 0.08), width: 1.5)))),
            Transform.scale(scale: _pulseScale.value,
                child: Container(width: 160, height: 160, decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: proxColor.withOpacity(0.12 + glowStrength * 0.1), width: 1.5)))),
            // Compass ring — uses ultra-smooth _uiCompassHeading (PATCH 9)
            CustomPaint(size: const Size(200, 200), painter: _CompassPainter(color: proxColor, heading: _uiCompassHeading)),
            // Direction arrow — real rotation from bearing
            _DirectionArrow(
              result: _dirResult,
              confidence: conf,
              color: proxColor,
              pulseCtrl: _arrowSpinCtrl,
              glowStrength: glowStrength,
              proxLevel: _level,
            ),
          ])),
        const SizedBox(height: 20),

        // ── Stats bar
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Signal', style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.4))),
            Text('${_fusion.kalmanValue.toStringAsFixed(1)} dBm', style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.4))),
          ]),
          const SizedBox(height: 5),
          ClipRRect(borderRadius: BorderRadius.circular(6), child: Container(height: 6, color: Colors.white.withOpacity(0.07),
            child: AnimatedFractionallySizedBox(duration: const Duration(milliseconds: 600), widthFactor: ((_fusion.kalmanValue + 40) / 50).clamp(0.0, 1.0),
              child: Container(decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), gradient: LinearGradient(colors: [proxColor.withOpacity(0.6), proxColor])))))),
          const SizedBox(height: 10),
          Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.white.withOpacity(0.07))),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _StatBox(label: 'RAW',    value: '${_rawRssi.toInt()}'),
              Container(width: 1, height: 22, color: Colors.white.withOpacity(0.08)),
              _StatBox(label: 'KALMAN', value: _fusion.kalmanValue.toStringAsFixed(1)),
              Container(width: 1, height: 22, color: Colors.white.withOpacity(0.08)),
              _StatBox(label: 'DIST',   value: DistanceConfig.fmt(_distMeters)),
              Container(width: 1, height: 22, color: Colors.white.withOpacity(0.08)),
              _StatBox(label: 'CONF',   value: conf.label, color: conf.color),
            ])),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            _LegendDot(color: kGreen,  label: '< 5m (NEAR)'),
            _LegendDot(color: kYellow, label: '5–20m (MID)'),
            _LegendDot(color: kRed,    label: '> 20m (FAR)'),
          ]),
        ])),

        const Spacer(),

        if (widget.fromChat)
          Padding(padding: const EdgeInsets.only(bottom: 12, left: 20, right: 20),
            child: GestureDetector(onTap: () => Navigator.pop(context),
              child: Container(height: 46, width: double.infinity,
                decoration: BoxDecoration(color: kPurple.withOpacity(0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: kPurple.withOpacity(0.3))),
                child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(Icons.chat_bubble_rounded, color: kPurple, size: 15), SizedBox(width: 7), Text('Back to Chat', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kPurple))]))))
        else
          Padding(padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              _dirResult.source == DirectionSource.gps
                  ? 'Arrow points toward friend — GPS bearing'
                  : _dirResult.source == DirectionSource.bleTrend
                      ? 'Walk slowly — arrow shows detected direction'
                      : _dirResult.source == DirectionSource.lastKnown
                          ? 'Showing last known direction'
                          : 'Walk slowly to detect direction',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.2)))),
      ])),
    ]));
  }

  // PATCH 8: Full contextual guidance hint builder
  String _buildGuidanceHint(bool isLost, ConfidenceLevel conf) {
    if (isLost) {
      return _lastSeen.hasData
          ? 'Last known: ${DistanceConfig.fmt(_lastSeen.distMeters!)} — ${_lastSeen.ageStr}'
          : 'Signal Lost — move closer';
    }
    if (!_gpsActive) return 'Getting location...';
    if (_distMeters < 3)  return 'You are very close! 🎉';
    if (conf == ConfidenceLevel.low) {
      return _isMoving ? 'Rotate slowly to find direction' : 'Walk to detect direction';
    }
    if (conf == ConfidenceLevel.medium && !_isMoving) return 'Walk slowly for better accuracy';
    if (_dirResult.source == DirectionSource.gps) return _dirResult.label;
    if (_distMeters > 80)  return 'Move closer to your friend';
    if (_isMoving) return _dirResult.label;
    return 'Walk to detect direction';
  }
}

// ══════════════════════════════════════════
// DIRECTION ARROW WIDGET
// Real rotation from bearing angle.
// Hides when confidence LOW + no GPS.
// ══════════════════════════════════════════
class _DirectionArrow extends StatelessWidget {
  final DirectionResult   result;
  final ConfidenceLevel   confidence;
  final Color             color;
  final AnimationController pulseCtrl;
  final double            glowStrength;
  final ProximityLevel    proxLevel;

  const _DirectionArrow({
    required this.result, required this.confidence, required this.color,
    required this.pulseCtrl, required this.glowStrength, required this.proxLevel,
  });

  @override
  Widget build(BuildContext context) {
    // Decide what to show inside the ring
    final showArrow = result.arrowAngle != null &&
        !(confidence == ConfidenceLevel.low && result.source == DirectionSource.bleTrend);
    final isLastKnown = result.source == DirectionSource.lastKnown;

    return AnimatedContainer(duration: const Duration(milliseconds: 600),
      width: 108, height: 108,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withOpacity(0.10),
        border: Border.all(color: color.withOpacity(isLastKnown ? 0.25 : 0.5), width: 2),
        boxShadow: [BoxShadow(
          color: color.withOpacity(proxLevel == ProximityLevel.near ? 0.4 + glowStrength * 0.2 : 0.15),
          blurRadius: proxLevel == ProximityLevel.near ? 40 + glowStrength * 20 : 16,
          spreadRadius: proxLevel == ProximityLevel.near ? 8 : 2)],
      ),
      child: Center(child: showArrow
          // Real rotation arrow — AnimatedRotation for smooth transition
          ? AnimatedRotation(
              turns: (result.arrowAngle! / (2 * math.pi)),
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeOut,
              child: AnimatedBuilder(animation: pulseCtrl, builder: (_, __) =>
                Transform.translate(
                  // Slight bounce along arrow direction
                  offset: Offset(0, -pulseCtrl.value * 4),
                  child: Icon(Icons.navigation_rounded,
                    color: isLastKnown ? color.withOpacity(0.45) : color, size: 48))))
          // Fallback: question mark or walking icon
          : AnimatedOpacity(opacity: 0.6, duration: const Duration(milliseconds: 300),
              child: Icon(
                confidence == ConfidenceLevel.low ? Icons.directions_walk_rounded : Icons.help_outline_rounded,
                color: color.withOpacity(0.5), size: 36))));
  }
}

// ══════════════════════════════════════════
// DIRECTION SOURCE BADGE
// ══════════════════════════════════════════
class _DirSourceBadge extends StatelessWidget {
  final DirectionSource source;
  const _DirSourceBadge({required this.source});

  @override
  Widget build(BuildContext context) {
    if (source == DirectionSource.unknown) return const SizedBox.shrink();
    final (label, color) = switch (source) {
      DirectionSource.gps      => ('GPS', kBlue),
      DirectionSource.bleTrend => ('BLE', kGreen),
      DirectionSource.lastKnown => ('LAST SEEN', kYellow),
      _                        => ('', Colors.white24),
    };
    return Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: color.withOpacity(0.10), borderRadius: BorderRadius.circular(6), border: Border.all(color: color.withOpacity(0.3))),
      child: Text(label, style: TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: color)));
  }
}

// ══════════════════════════════════════════
// COMPASS PAINTER
// ══════════════════════════════════════════
class _CompassPainter extends CustomPainter {
  final Color color; final double heading;
  const _CompassPainter({required this.color, required this.heading});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2, cy = size.height / 2, r = size.width / 2 - 4;
    final paint = Paint()..style = PaintingStyle.stroke..strokeWidth = 1;
    paint.color = color.withOpacity(0.12);
    canvas.drawCircle(Offset(cx, cy), r, paint);
    for (int i = 0; i < 36; i++) {
      final angle  = (i * 10 - heading) * math.pi / 180 - math.pi / 2;
      final isCard = i % 9 == 0; final isMaj = i % 3 == 0;
      final len    = isCard ? 14.0 : isMaj ? 8.0 : 5.0;
      canvas.drawLine(
        Offset(cx + r * math.cos(angle), cy + r * math.sin(angle)),
        Offset(cx + (r - len) * math.cos(angle), cy + (r - len) * math.sin(angle)),
        paint..color = color.withOpacity(isCard ? 0.65 : 0.2)..strokeWidth = isCard ? 1.5 : 0.8);
    }
    final na = (-heading) * math.pi / 180 - math.pi / 2;
    final nx = cx + (r - 22) * math.cos(na), ny = cy + (r - 22) * math.sin(na);
    final tp = TextPainter(text: TextSpan(text: 'N', style: TextStyle(color: color.withOpacity(0.8), fontSize: 10, fontWeight: FontWeight.w700)), textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, Offset(nx - tp.width / 2, ny - tp.height / 2));
  }

  @override bool shouldRepaint(_CompassPainter o) => o.heading != heading || o.color != color;
}

// ══════════════════════════════════════════
// CHAT SCREEN
// ══════════════════════════════════════════
class ChatScreen extends StatefulWidget {
  final String roomCode, role, displayName;
  const ChatScreen({super.key, required this.roomCode, required this.role, required this.displayName});
  @override State<ChatScreen> createState() => _ChatScreenState();
}
class _ChatScreenState extends State<ChatScreen> {
  final _msgCtrl    = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final CollectionReference   _msgs;
  late final DocumentReference     _roomDoc;
  late final Stream<QuerySnapshot> _msgStream;
  final List<Map<String, dynamic>> _localMsgs = [];
  bool _firstLoad = true;
  Position? _myPos; double _compassHeading = 0;
  final _compassFilter = CompassFilter();
  StreamSubscription? _compassSub; Timer? _locationTimer;
  bool _sharingLocation = false;
  double? _friendLat, _friendLon; String? _friendName;
  StreamSubscription? _friendLocSub;

  @override
  void initState() {
    super.initState();
    _msgs      = FirebaseFirestore.instance.collection('rooms').doc(widget.roomCode).collection('messages');
    _roomDoc   = FirebaseFirestore.instance.collection('rooms').doc(widget.roomCode);
    _msgStream = _msgs.orderBy('timestamp', descending: false).snapshots();
    _roomDoc.set({'createdAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
    _compassSub = FlutterCompass.events?.listen((e) { if (e.heading != null && mounted) setState(() => _compassHeading = _compassFilter.update(e.heading!)); });
    _friendLocSub = _roomDoc.collection('locations').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        if (doc.id != widget.displayName) {
          final d = doc.data(); if (mounted) setState(() { _friendLat = d['lat']?.toDouble(); _friendLon = d['lon']?.toDouble(); _friendName = doc.id; });
        }
      }
    });
  }

  Future<void> _shareLocation() async {
    final ok = await PermHelper.location(context); if (!ok || !mounted) return;
    final serviceOn = await Geolocator.isLocationServiceEnabled();
    if (!serviceOn && mounted) { showDialog(context: context, builder: (_) => _PermDialog(title: 'GPS is off', msg: 'Enable GPS in Settings to share your location.', icon: Icons.gps_off_rounded, color: kYellow, action: 'Open Settings', onAction: Geolocator.openLocationSettings)); return; }
    final pos = await LocationService.get(); if (pos == null) return;
    setState(() { _myPos = pos; _sharingLocation = true; });
    await _updateLoc(pos);
    await _msgs.add({'type': 'location', 'text': 'Shared location', 'sender': widget.displayName, 'role': widget.role, 'lat': pos.latitude, 'lon': pos.longitude, 'time': _now(), 'timestamp': FieldValue.serverTimestamp()});
    _locationTimer = Timer.periodic(const Duration(seconds: 3), (_) async { try { final p = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high); if (mounted) { setState(() => _myPos = p); await _updateLoc(p); } } catch (_) {} });
  }

  void _stopLocation() { _locationTimer?.cancel(); setState(() => _sharingLocation = false); _roomDoc.collection('locations').doc(widget.displayName).delete(); }
  Future<void> _updateLoc(Position p) => _roomDoc.collection('locations').doc(widget.displayName).set({'lat': p.latitude, 'lon': p.longitude, 'heading': _compassHeading, 'updatedAt': FieldValue.serverTimestamp()});

  void _openFindFriend() {
    if (!SharedBleState.hasPairedDevice) { ScaffoldMessenger.of(context).showSnackBar(_snackBar('No paired device — go to Join and tap a device first')); return; }
    Navigator.pushNamed(context, '/radar', arguments: {'device': SharedBleState.pairedDevice!, 'deviceName': SharedBleState.pairedDeviceName ?? 'Friend', 'fromChat': true});
  }

  String _now() { final t = DateTime.now(); return '${t.hour.toString().padLeft(2,'0')}:${t.minute.toString().padLeft(2,'0')}'; }

  Future<void> _send() async {
    final text = _msgCtrl.text.trim(); if (text.isEmpty) return; _msgCtrl.clear();
    final local = {'type': 'text', 'text': text, 'sender': widget.displayName, 'role': widget.role, 'time': _now(), 'pending': true};
    setState(() => _localMsgs.add(local)); _scrollToBottom();
    await _msgs.add({'type': 'text', 'text': text, 'sender': widget.displayName, 'role': widget.role, 'time': _now(), 'timestamp': FieldValue.serverTimestamp()});
    if (mounted) setState(() => _localMsgs.remove(local));
  }

  void _scrollToBottom() => Future.delayed(const Duration(milliseconds: 120), () { if (_scrollCtrl.hasClients) _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent, duration: const Duration(milliseconds: 300), curve: Curves.easeOut); });
  void _openMaps(double lat, double lon) async { final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lon'); if (await canLaunchUrl(url)) launchUrl(url, mode: LaunchMode.externalApplication); }

  String? get _friendDist { if (_myPos == null || _friendLat == null) return null; return DirectionEngine.fmtDist(DirectionEngine.distBetween(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!)); }
  String? get _friendDir { if (_myPos == null || _friendLat == null) return null; final b = DirectionEngine._bearing(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!); double d = b - _compassHeading; while (d > 180) d -= 360; while (d < -180) d += 360; if (d.abs() <= 22.5) return '⬆️'; if (d > 22.5 && d <= 67.5) return '↗️'; if (d > 67.5 && d <= 112.5) return '➡️'; if (d.abs() > 157.5) return '⬇️'; if (d < -22.5 && d >= -67.5) return '↖️'; if (d < -67.5 && d >= -112.5) return '⬅️'; return d > 0 ? '↘️' : '↙️'; }

  @override void dispose() { _msgCtrl.dispose(); _scrollCtrl.dispose(); _compassSub?.cancel(); _locationTimer?.cancel(); _friendLocSub?.cancel(); if (_sharingLocation) _stopLocation(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(body: Stack(children: [
    _GlowBlob(color: kPurple, top: -100, left: -80, opacity: 0.1),
    SafeArea(child: Column(children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10), child: Row(children: [
        _BackButton(onTap: () => Navigator.pushNamedAndRemoveUntil(context, '/', (r) => false)),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(widget.displayName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: -0.5)), Text(widget.roomCode, style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.35), letterSpacing: 1))])),
        GestureDetector(onTap: _openFindFriend, child: AnimatedContainer(duration: const Duration(milliseconds: 300), padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6), decoration: BoxDecoration(color: SharedBleState.hasPairedDevice ? kTeal.withOpacity(0.12) : Colors.white.withOpacity(0.05), borderRadius: BorderRadius.circular(12), border: Border.all(color: SharedBleState.hasPairedDevice ? kTeal.withOpacity(0.3) : Colors.white.withOpacity(0.08))), child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.radar_rounded, color: SharedBleState.hasPairedDevice ? kTeal : Colors.white.withOpacity(0.3), size: 15), const SizedBox(width: 5), Text('Find', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SharedBleState.hasPairedDevice ? kTeal : Colors.white.withOpacity(0.3)))]))),
        const SizedBox(width: 8),
        _StatusChip(label: widget.role == 'host' ? 'Host' : 'Guest', color: widget.role == 'host' ? kPurple : kTeal),
      ])),
      Container(height: 1, color: Colors.white.withOpacity(0.05)),
      if (SharedBleState.hasPairedDevice) Container(margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 3), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7), decoration: BoxDecoration(color: kGreen.withOpacity(0.06), borderRadius: BorderRadius.circular(10), border: Border.all(color: kGreen.withOpacity(0.18))), child: Row(children: [const Icon(Icons.bluetooth_connected_rounded, color: kGreen, size: 13), const SizedBox(width: 7), Text('Paired: ${SharedBleState.pairedDeviceName} — tap Find for radar', style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.45)))])),
      if (_friendLat != null && _myPos != null) _FriendLocBanner(name: _friendName ?? 'Friend', dist: _friendDist ?? '?', dir: _friendDir ?? '?', onTap: () => _openMaps(_friendLat!, _friendLon!)),
      Expanded(child: StreamBuilder<QuerySnapshot>(stream: _msgStream, builder: (ctx, snap) {
        if (_firstLoad && !snap.hasData) return const Center(child: CircularProgressIndicator(color: kPurple));
        if (snap.hasData) _firstLoad = false;
        final docs = snap.data?.docs ?? [];
        if (docs.isEmpty && _localMsgs.isEmpty) return Center(child: Text('No messages yet — say hello!', style: TextStyle(fontSize: 14, color: Colors.white.withOpacity(0.25))));
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        return ListView(controller: _scrollCtrl, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14), children: [
          ...docs.map((doc) { final d = doc.data() as Map<String, dynamic>; final mine = d['sender'] == widget.displayName && d['role'] == widget.role; if ((d['type'] ?? 'text') == 'location') return _LocationBubble(sender: d['sender'] ?? '', time: d['time'] ?? '', lat: (d['lat'] ?? 0).toDouble(), lon: (d['lon'] ?? 0).toDouble(), isMine: mine, onTap: () => _openMaps((d['lat'] ?? 0).toDouble(), (d['lon'] ?? 0).toDouble())); return _TextBubble(text: d['text'] ?? '', sender: d['sender'] ?? '', time: d['time'] ?? '', isMine: mine); }),
          ..._localMsgs.map((m) => _TextBubble(text: m['text'], sender: m['sender'], time: m['time'], isMine: true, pending: true)),
        ]);
      })),
      Container(padding: const EdgeInsets.fromLTRB(12, 8, 12, 14), decoration: BoxDecoration(color: kBg, border: Border(top: BorderSide(color: Colors.white.withOpacity(0.06)))), child: Row(children: [
        GestureDetector(onTap: _sharingLocation ? _stopLocation : _shareLocation, child: AnimatedContainer(duration: const Duration(milliseconds: 300), width: 42, height: 42, decoration: BoxDecoration(color: _sharingLocation ? kGreen.withOpacity(0.15) : Colors.white.withOpacity(0.06), borderRadius: BorderRadius.circular(13), border: Border.all(color: _sharingLocation ? kGreen.withOpacity(0.4) : Colors.white.withOpacity(0.08))), child: Icon(_sharingLocation ? Icons.location_on_rounded : Icons.location_off_rounded, color: _sharingLocation ? kGreen : Colors.white.withOpacity(0.4), size: 19))),
        const SizedBox(width: 8),
        Expanded(child: Container(decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(22), border: Border.all(color: Colors.white.withOpacity(0.08))), child: TextField(controller: _msgCtrl, style: const TextStyle(color: Colors.white, fontSize: 15), decoration: InputDecoration(hintText: 'Type a message...', border: InputBorder.none, hintStyle: TextStyle(color: Colors.white.withOpacity(0.25), fontSize: 15), contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)), onSubmitted: (_) => _send()))),
        const SizedBox(width: 8),
        GestureDetector(onTap: _send, child: Container(width: 42, height: 42, decoration: BoxDecoration(color: kPurple, borderRadius: BorderRadius.circular(13), boxShadow: [BoxShadow(color: kPurple.withOpacity(0.35), blurRadius: 10, offset: const Offset(0, 4))]), child: const Icon(Icons.send_rounded, color: Colors.white, size: 18))),
      ])),
    ])),
  ]));
}

// ══════════════════════════════════════════
// SHARED WIDGETS
// ══════════════════════════════════════════
class _FriendLocBanner extends StatelessWidget {
  final String name, dist, dir; final VoidCallback onTap;
  const _FriendLocBanner({required this.name, required this.dist, required this.dir, required this.onTap});
  @override Widget build(BuildContext context) => GestureDetector(onTap: onTap, child: Container(margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 3), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9), decoration: BoxDecoration(color: kGreen.withOpacity(0.08), borderRadius: BorderRadius.circular(12), border: Border.all(color: kGreen.withOpacity(0.22))), child: Row(children: [const Icon(Icons.location_on_rounded, color: kGreen, size: 16), const SizedBox(width: 8), Expanded(child: Text('$dir  $dist — $name is sharing location', style: const TextStyle(fontSize: 12, color: kGreen, fontWeight: FontWeight.w500))), Icon(Icons.open_in_new_rounded, color: Colors.white.withOpacity(0.3), size: 13)])));
}

class _LocationBubble extends StatelessWidget {
  final String sender, time; final double lat, lon; final bool isMine; final VoidCallback onTap;
  const _LocationBubble({required this.sender, required this.time, required this.lat, required this.lon, required this.isMine, required this.onTap});
  @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 10), child: Row(mainAxisAlignment: isMine ? MainAxisAlignment.end : MainAxisAlignment.start, crossAxisAlignment: CrossAxisAlignment.end, children: [
    if (!isMine) ...[_Av(color: kTeal), const SizedBox(width: 8)],
    Column(crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
      if (!isMine) Padding(padding: const EdgeInsets.only(bottom: 4, left: 4), child: Text(sender, style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.35)))),
      GestureDetector(onTap: onTap, child: Container(width: 210, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: isMine ? kPurple.withOpacity(0.9) : kCard, borderRadius: _br(isMine), border: isMine ? null : Border.all(color: kGreen.withOpacity(0.3))), child: Row(children: [Container(width: 38, height: 38, decoration: BoxDecoration(color: kGreen.withOpacity(0.15), borderRadius: BorderRadius.circular(10)), child: const Icon(Icons.location_on_rounded, color: kGreen, size: 20)), const SizedBox(width: 10), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(isMine ? 'My Location' : '$sender\'s Location', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)), Text('Tap to open Maps', style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.5)))]))]))),
      const SizedBox(height: 3), Text(time, style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.2))),
    ]),
    if (isMine) ...[const SizedBox(width: 8), _Av(color: kPurple)],
  ]));
}

class _TextBubble extends StatelessWidget {
  final String text, sender, time; final bool isMine; final bool pending;
  const _TextBubble({required this.text, required this.sender, required this.time, required this.isMine, this.pending = false});
  @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 10), child: Row(mainAxisAlignment: isMine ? MainAxisAlignment.end : MainAxisAlignment.start, crossAxisAlignment: CrossAxisAlignment.end, children: [
    if (!isMine) ...[_Av(color: kTeal), const SizedBox(width: 8)],
    Column(crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
      if (!isMine) Padding(padding: const EdgeInsets.only(bottom: 4, left: 4), child: Text(sender, style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.35), fontWeight: FontWeight.w500))),
      Opacity(opacity: pending ? 0.6 : 1.0, child: Container(constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.65), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), decoration: BoxDecoration(color: isMine ? kPurple : kCard, borderRadius: _br(isMine), border: isMine ? null : Border.all(color: Colors.white.withOpacity(0.07)), boxShadow: isMine ? [BoxShadow(color: kPurple.withOpacity(0.22), blurRadius: 10, offset: const Offset(0, 3))] : null), child: Text(text, style: TextStyle(fontSize: 15, height: 1.4, color: isMine ? Colors.white : Colors.white.withOpacity(0.85))))),
      const SizedBox(height: 3),
      Row(mainAxisSize: MainAxisSize.min, children: [Text(time, style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.2))), if (pending) ...[const SizedBox(width: 4), Icon(Icons.schedule_rounded, size: 9, color: Colors.white.withOpacity(0.2))], if (!pending && isMine) ...[const SizedBox(width: 4), Icon(Icons.done_rounded, size: 9, color: kGreen.withOpacity(0.5))]]),
    ]),
    if (isMine) ...[const SizedBox(width: 8), _Av(color: kPurple)],
  ]));
}

BorderRadius _br(bool isMine) => BorderRadius.only(topLeft: const Radius.circular(18), topRight: const Radius.circular(18), bottomLeft: isMine ? const Radius.circular(18) : const Radius.circular(4), bottomRight: isMine ? const Radius.circular(4) : const Radius.circular(18));
class _Av extends StatelessWidget { final Color color; const _Av({required this.color}); @override Widget build(BuildContext context) => Container(width: 28, height: 28, decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(0.15)), child: Icon(Icons.person_rounded, color: color, size: 14)); }

class _InfoBanner extends StatelessWidget {
  final IconData icon; final Color color; final String text;
  const _InfoBanner({required this.icon, required this.color, required this.text});
  @override Widget build(BuildContext context) => Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: color.withOpacity(0.07), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withOpacity(0.2))), child: Row(children: [Icon(icon, color: color, size: 16), const SizedBox(width: 8), Expanded(child: Text(text, style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.55))))]));
}

SnackBar _snackBar(String msg) => SnackBar(content: Text(msg), backgroundColor: kCard, behavior: SnackBarBehavior.floating, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)));
Widget _inputField({required TextEditingController controller, required String hint, required IconData icon}) => Container(decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.white.withOpacity(0.08))), child: TextField(controller: controller, style: const TextStyle(color: Colors.white, fontSize: 15), decoration: InputDecoration(hintText: hint, border: InputBorder.none, hintStyle: TextStyle(color: Colors.white.withOpacity(0.25), fontSize: 15), prefixIcon: Icon(icon, color: Colors.white.withOpacity(0.3), size: 20), contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16))));

class _StatBox extends StatelessWidget {
  final String label, value; final Color? color;
  const _StatBox({required this.label, required this.value, this.color});
  @override Widget build(BuildContext context) => Column(children: [Text(label, style: TextStyle(fontSize: 9, color: Colors.white.withOpacity(0.3), fontWeight: FontWeight.w600, letterSpacing: 0.4)), const SizedBox(height: 4), Text(value, style: TextStyle(fontSize: 12, color: color ?? Colors.white, fontWeight: FontWeight.w700))]);
}
class _LegendDot extends StatelessWidget {
  final Color color; final String label;
  const _LegendDot({required this.color, required this.label});
  @override Widget build(BuildContext context) => Row(children: [Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: color)), const SizedBox(width: 4), Text(label, style: TextStyle(fontSize: 9, color: Colors.white.withOpacity(0.3)))]);
}
class _DeviceCard extends StatelessWidget {
  final String name; final int rssi; final bool isPaired; final VoidCallback onTap; final VoidCallback? onLongPress;
  const _DeviceCard({required this.name, required this.rssi, required this.isPaired, required this.onTap, this.onLongPress});
  String get _lbl { if (rssi >= -60) return 'Near'; if (rssi >= -75) return 'Med'; return 'Far'; }
  Color  get _col { if (rssi >= -60) return kGreen; if (rssi >= -75) return kYellow; return kRed; }
  @override Widget build(BuildContext context) => GestureDetector(onTap: onTap, onLongPress: onLongPress, child: Container(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13), decoration: BoxDecoration(color: isPaired ? kGreen.withOpacity(0.06) : kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: isPaired ? kGreen.withOpacity(0.25) : Colors.white.withOpacity(0.07))), child: Row(children: [Container(width: 40, height: 40, decoration: BoxDecoration(color: kTeal.withOpacity(0.1), borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.phone_android_rounded, color: kTeal, size: 20)), const SizedBox(width: 14), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Row(children: [Text(name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white)), if (isPaired) ...[const SizedBox(width: 5), const Icon(Icons.link_rounded, color: kGreen, size: 13)]]), Text('$rssi dBm${isPaired ? ' — PAIRED' : ''}', style: TextStyle(fontSize: 11, color: isPaired ? kGreen : Colors.white.withOpacity(0.35)))])), Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4), decoration: BoxDecoration(color: _col.withOpacity(0.12), borderRadius: BorderRadius.circular(20)), child: Text(_lbl, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _col))), const SizedBox(width: 6), Icon(Icons.radar_rounded, color: Colors.white.withOpacity(0.3), size: 16)])));
}
class _GlowBlob extends StatelessWidget {
  final Color color; final double? top, bottom, left, right; final double size, opacity;
  const _GlowBlob({required this.color, this.top, this.bottom, this.left, this.right, this.size = 350, this.opacity = 0.15});
  @override Widget build(BuildContext context) => Positioned(top: top, bottom: bottom, left: left ?? (right == null ? 0 : null), right: right, child: Center(child: Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [color.withOpacity(opacity), Colors.transparent])))));
}
class _Ring extends StatelessWidget {
  final Color color; final double size, opacity;
  const _Ring({required this.color, required this.size, required this.opacity});
  @override Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color.withOpacity(opacity), width: 1.5)));
}
class _CoreIcon extends StatelessWidget {
  final IconData icon; final Color color; final double size;
  const _CoreIcon({required this.icon, required this.color, required this.size});
  @override Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(0.12), border: Border.all(color: color.withOpacity(0.35), width: 1.5)), child: Icon(icon, color: color, size: size * 0.42));
}
class _PrimaryButton extends StatefulWidget {
  final String label, sublabel; final IconData icon; final VoidCallback onTap;
  const _PrimaryButton({required this.label, required this.sublabel, required this.icon, required this.onTap});
  @override State<_PrimaryButton> createState() => _PrimaryButtonState();
}
class _PrimaryButtonState extends State<_PrimaryButton> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 100), lowerBound: 0.96, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => GestureDetector(onTapDown: (_) => _p.reverse(), onTapUp: (_) { _p.forward(); widget.onTap(); }, onTapCancel: () => _p.forward(), child: ScaleTransition(scale: _p, child: Container(width: double.infinity, height: 72, decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), gradient: const LinearGradient(colors: [Color(0xFF7C75FF), Color(0xFF5A52E0)], begin: Alignment.topLeft, end: Alignment.bottomRight), boxShadow: [BoxShadow(color: kPurple.withOpacity(0.35), blurRadius: 24, offset: const Offset(0, 8))]), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Row(children: [Container(width: 40, height: 40, decoration: BoxDecoration(color: Colors.white.withOpacity(0.15), borderRadius: BorderRadius.circular(12)), child: Icon(widget.icon, color: Colors.white, size: 20)), const SizedBox(width: 16), Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [Text(widget.label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: -0.3)), Text(widget.sublabel, style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.65)))])), Icon(Icons.arrow_forward_ios_rounded, color: Colors.white.withOpacity(0.5), size: 14)])))));
}
class _SecondaryButton extends StatefulWidget {
  final String label, sublabel; final IconData icon; final VoidCallback onTap;
  const _SecondaryButton({required this.label, required this.sublabel, required this.icon, required this.onTap});
  @override State<_SecondaryButton> createState() => _SecondaryButtonState();
}
class _SecondaryButtonState extends State<_SecondaryButton> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 100), lowerBound: 0.96, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => GestureDetector(onTapDown: (_) => _p.reverse(), onTapUp: (_) { _p.forward(); widget.onTap(); }, onTapCancel: () => _p.forward(), child: ScaleTransition(scale: _p, child: Container(width: double.infinity, height: 72, decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), color: kCard, border: Border.all(color: Colors.white.withOpacity(0.08))), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Row(children: [Container(width: 40, height: 40, decoration: BoxDecoration(color: kTeal.withOpacity(0.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: kTeal.withOpacity(0.25))), child: Icon(widget.icon, color: kTeal, size: 20)), const SizedBox(width: 16), Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [Text(widget.label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: -0.3)), Text(widget.sublabel, style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.4)))])), Icon(Icons.arrow_forward_ios_rounded, color: Colors.white.withOpacity(0.2), size: 14)])))));
}
class _BackButton extends StatelessWidget {
  final VoidCallback onTap;
  const _BackButton({required this.onTap});
  @override Widget build(BuildContext context) => GestureDetector(onTap: onTap, child: Container(width: 40, height: 40, decoration: BoxDecoration(color: Colors.white.withOpacity(0.06), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.08))), child: Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white.withOpacity(0.7), size: 16)));
}
class _StatusChip extends StatelessWidget {
  final String label; final Color color;
  const _StatusChip({required this.label, required this.color});
  @override Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), decoration: BoxDecoration(color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withOpacity(0.3))), child: Row(mainAxisSize: MainAxisSize.min, children: [Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: color)), const SizedBox(width: 6), Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color))]));
}
class _EmptyDeviceCard extends StatelessWidget {
  final bool isScanning;
  const _EmptyDeviceCard({required this.isScanning});
  @override Widget build(BuildContext context) => Container(width: double.infinity, padding: const EdgeInsets.symmetric(vertical: 28), decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white.withOpacity(0.06))), child: Column(children: [Icon(isScanning ? Icons.bluetooth_searching_rounded : Icons.devices_rounded, color: Colors.white.withOpacity(0.12), size: 32), const SizedBox(height: 10), Text(isScanning ? 'Searching...' : 'No devices found yet', style: TextStyle(fontSize: 13, color: Colors.white.withOpacity(0.25)))]));
}
class _SweepPainter extends CustomPainter {
  @override void paint(Canvas canvas, Size size) { final c = Offset(size.width / 2, size.height / 2), r = size.width / 2; canvas.drawCircle(c, r, Paint()..shader = SweepGradient(colors: [Colors.transparent, kTeal.withOpacity(0.5), Colors.transparent], stops: const [0.0, 0.8, 1.0]).createShader(Rect.fromCircle(center: c, radius: r))..style = PaintingStyle.fill); }
  @override bool shouldRepaint(_SweepPainter o) => false;
}
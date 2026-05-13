// ╔══════════════════════════════════════════════════════════════╗
// ║  FIND MY FRIEND — Production UI v6                           ║
// ║  Premium redesign: Apple Find My × Linear × Gen Z           ║
// ║  All backend logic preserved from v5                        ║
// ╚══════════════════════════════════════════════════════════════╝

import 'dart:convert';
import 'dart:math' as math;
import 'dart:async';
import 'dart:typed_data';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kReleaseMode;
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

void _log(String msg) {
  if (!kReleaseMode) debugPrint('[FMF] $msg');
}

// ══════════════════════════════════════════
// DESIGN TOKENS — Premium dark palette
// ══════════════════════════════════════════
const kBg      = Color(0xFF0B0B0C);
const kSurface = Color(0xFF111113);
const kBorder  = Color(0xFF1C1C1F);
const kText    = Color(0xFFFFFFFF);
const kMuted   = Color(0xFFA1A1AA);
const kAccent  = Color(0xFF4F9CF9);   // soft blue
const kGreen   = Color(0xFF34D399);
const kAmber   = Color(0xFFFBBF24);
const kRed     = Color(0xFFF87171);
const kCard    = Color(0xFF111113);

// Legacy aliases for backend compatibility
const kPurple = Color(0xFF4F9CF9);
const kTeal   = Color(0xFF34D399);
const kYellow = Color(0xFFFBBF24);
const kOrange = Color(0xFFFB923C);
const kBlue   = Color(0xFF60A5FA);

const double kNearLo = 25.0;
const double kNearHi = 35.0;
const double kWifiLo = 100.0;
const double kWifiHi = 115.0;
const int    kMaxPacketAgeMs = 5000;
const int    kDirLockFrames  = 4;

// ══════════════════════════════════════════
// TRACKING MODE (unchanged from v5)
// ══════════════════════════════════════════
enum TrackingMode { ble, wifi, gps, lost, unknown }

extension TmExt on TrackingMode {
  String get label {
    switch (this) {
      case TrackingMode.ble:     return 'NEAR';
      case TrackingMode.wifi:    return 'MID';
      case TrackingMode.gps:     return 'FAR';
      case TrackingMode.lost:    return 'LOST';
      case TrackingMode.unknown: return '···';
    }
  }
  String get sub {
    switch (this) {
      case TrackingMode.ble:     return 'Bluetooth';
      case TrackingMode.wifi:    return 'WiFi Direct';
      case TrackingMode.gps:     return 'GPS';
      case TrackingMode.lost:    return 'No signal';
      case TrackingMode.unknown: return 'Searching';
    }
  }
  Color get color {
    switch (this) {
      case TrackingMode.ble:     return kGreen;
      case TrackingMode.wifi:    return kOrange;
      case TrackingMode.gps:     return kBlue;
      case TrackingMode.lost:    return kRed;
      case TrackingMode.unknown: return kMuted;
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
// CONNECTION STATE MACHINE (unchanged)
// ══════════════════════════════════════════
enum ConnState { disconnected, connecting, connected, lost, reconnecting }

class ConnectionStateMachine {
  ConnState _state = ConnState.disconnected;
  int _retryCount  = 0;
  static const int maxRetries = 5;
  Timer? _reconnectTimer;

  ConnState get state     => _state;
  bool get isConnected    => _state == ConnState.connected;
  bool get isReconnecting => _state == ConnState.reconnecting;

  void onConnecting() { _state = ConnState.connecting; _retryCount = 0; }
  void onConnected()  { 
    if (_state != ConnState.connected) _log('ANALYTICS: connection success');
    _state = ConnState.connected;  _retryCount = 0; _reconnectTimer?.cancel(); 
  }
  void onLost()       { _state = ConnState.lost; }

  void startReconnect(Future<void> Function() fn, VoidCallback onChange) {
    if (_retryCount >= maxRetries) { _state = ConnState.disconnected; onChange(); return; }
    _state = ConnState.reconnecting; onChange();
    final delay = Duration(seconds: math.min(2 * (_retryCount + 1), 15));
    _reconnectTimer = Timer(delay, () async {
      _retryCount++;
      try { await fn(); onConnected(); onChange(); }
      catch (_) { onLost(); onChange(); startReconnect(fn, onChange); }
    });
  }

  void dispose() { _reconnectTimer?.cancel(); }

  String get statusText {
    switch (_state) {
      case ConnState.disconnected:  return 'Not connected';
      case ConnState.connecting:    return 'Connecting...';
      case ConnState.connected:     return 'Connected';
      case ConnState.lost:          return 'Signal lost';
      case ConnState.reconnecting:  return 'Reconnecting ($_retryCount/$maxRetries)';
    }
  }
  Color get statusColor {
    switch (_state) {
      case ConnState.disconnected:  return kMuted;
      case ConnState.connecting:    return kAmber;
      case ConnState.connected:     return kGreen;
      case ConnState.lost:          return kRed;
      case ConnState.reconnecting:  return kOrange;
    }
  }
}

// ══════════════════════════════════════════
// MODE SWITCHER (unchanged from v5)
// ══════════════════════════════════════════
class ModeSwitcher {
  TrackingMode _current      = TrackingMode.unknown;
  TrackingMode _pending      = TrackingMode.unknown;
  int          _pendingCount = 0;
  DateTime?    _lockedUntil;
  static const int _confirmFrames = 3;

  TrackingMode get current => _current;

  TrackingMode evaluate({required double distMeters, required bool bleAvailable, required bool wifiAvailable}) {
    if (_lockedUntil != null && DateTime.now().isBefore(_lockedUntil!)) return _current;
    TrackingMode desired;
    if (distMeters > 35.0) desired = TrackingMode.gps;
    else if (bleAvailable && distMeters <= 25.0) desired = TrackingMode.ble;
    else if (wifiAvailable && distMeters < kWifiHi) desired = TrackingMode.wifi;
    else if (!bleAvailable && !wifiAvailable) desired = TrackingMode.lost;
    else desired = TrackingMode.gps;

    if (desired == _pending) {
      _pendingCount++;
      if (_pendingCount >= _confirmFrames) {
        if (desired != _current) _lockedUntil = DateTime.now().add(const Duration(seconds: 5));
        _current = desired; _pendingCount = 0;
      }
    } else { _pending = desired; _pendingCount = 1; }
    return _current;
  }
}

// ══════════════════════════════════════════
// DISTANCE CONFIG (unchanged)
// ══════════════════════════════════════════
class DistanceConfig {
  static double txPower   = -59.0;
  static double pathLossN = 2.2;

  static void calibrate(List<double> r) {
    if (r.isEmpty) return;
    txPower = r.reduce((a, b) => a + b) / r.length;
  }

  static double rssiToMeters(double rssi) {
    final d = math.pow(10, (txPower - rssi) / (10 * pathLossN)).toDouble();
    return d.clamp(0.5, 120.0);
  }

  static String fmt(double m) {
    if (m < 1)   return '< 1m';
    if (m < 10)  return '~${m.round()}m';
    if (m > 150) return '> 150m';
    return '~${m.round()}m';
  }
}

// ══════════════════════════════════════════
// IQR OUTLIER REJECTOR (unchanged)
// ══════════════════════════════════════════
class OutlierRejector {
  final List<double> _w = [];
  final int size;
  OutlierRejector({this.size = 12});

  double clean(double v) {
    _w.add(v);
    if (_w.length > size) _w.removeAt(0);
    if (_w.length < 5) return v;
    final s = List<double>.from(_w)..sort();
    final q1 = s[s.length ~/ 4];
    final q3 = s[(s.length * 3) ~/ 4];
    final iqr = q3 - q1;
    return v.clamp(q1 - 1.5 * iqr, q3 + 1.5 * iqr);
  }
}

// ══════════════════════════════════════════
// KALMAN FILTER (unchanged)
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
// SMART FUSION (unchanged)
// ══════════════════════════════════════════
class SmartFusion {
  final _outlier  = OutlierRejector(size: 12);
  final _kalman   = KalmanFilter(q: 0.1, r: 3.0);
  final _maWindow = <double>[];
  final _distHist = <double>[];
  bool   _moving  = false;
  double _lastDist = 999;
  int    _stableCount = 0;

  void setMoving(bool v) => _moving = v;

  double fuse(double rawRssi) {
    final cleaned  = _outlier.clean(rawRssi);
    final kalman   = _kalman.update(cleaned);
    final meters   = DistanceConfig.rssiToMeters(kalman);
    _maWindow.add(meters);
    if (_maWindow.length > 10) _maWindow.removeAt(0);
    final ma    = _maWindow.reduce((a, b) => a + b) / _maWindow.length;
    final useMa = _maWindow.length >= 6 && (meters - ma).abs() / (ma + 0.1) > 0.3;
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

  double get kalmanValue => _kalman.value;
  double get maVariance {
    if (_maWindow.length < 2) return 999;
    final mean = _maWindow.reduce((a, b) => a + b) / _maWindow.length;
    return _maWindow.map((x) => math.pow(x - mean, 2).toDouble()).reduce((a, b) => a + b) / _maWindow.length;
  }
  String get fusionMode => _moving ? 'IMU-weighted' : 'RSSI-stable';
}

// ══════════════════════════════════════════
// CONFIDENCE SCORER (unchanged)
// ══════════════════════════════════════════
enum ConfidenceLevel { high, medium, low }
extension ConfidenceLevelExt on ConfidenceLevel {
  String get label { switch (this) { case ConfidenceLevel.high: return 'HIGH'; case ConfidenceLevel.medium: return 'MED'; case ConfidenceLevel.low: return 'LOW'; } }
  Color  get color { switch (this) { case ConfidenceLevel.high: return kGreen; case ConfidenceLevel.medium: return kAmber; case ConfidenceLevel.low: return kRed; } }
}

class ConfidenceScorer {
  double _rssiVariance = 999;
  double _gpsAccuracy  = 999;
  bool   _moving       = false;
  double _lastDist     = 999;

  void updateRssi(double v) => _rssiVariance = v;
  void updateGps(double a)  => _gpsAccuracy  = a;
  void updateMotion(bool m) => _moving       = m;
  void updateDist(double d) => _lastDist     = d;

  double get score {
    final rssiScore   = (1.0 - (_rssiVariance.clamp(0, 100) / 100)).clamp(0.0, 1.0);
    final gpsScore    = _gpsAccuracy < 999 ? (1.0 - (_gpsAccuracy.clamp(5, 50) - 5) / 45).clamp(0.0, 1.0) : 0.4;
    final movePenalty = (_moving || _lastDist <= 3.0) ? 0.0 : 0.15;
    double s = ((rssiScore * 0.6 + gpsScore * 0.4) - movePenalty).clamp(0.0, 1.0);
    if (_lastDist <= 5.0) { s += 0.3; }
    return s.clamp(0.0, 1.0);
  }

  ConfidenceLevel get level {
    if (_lastDist <= 3.0) return ConfidenceLevel.high;
    final s = score;
    if (s > 0.70) return ConfidenceLevel.high;
    if (s > 0.40) return ConfidenceLevel.medium;
    return ConfidenceLevel.low;
  }
}

// ══════════════════════════════════════════
// COMPASS FILTER (unchanged)
// ══════════════════════════════════════════
class CompassFilter {
  double _smoothed = 0;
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
// DIRECTION ENGINE (unchanged)
// ══════════════════════════════════════════
enum DirectionSource { gps, bleTrend, lastKnown, unknown }

class DirectionResult {
  final double?         arrowAngle;
  final String          label;
  final DirectionSource source;
  const DirectionResult({this.arrowAngle, required this.label, required this.source});
}

class DirectionEngine {
  final List<double> _rssiTrend = [];
  String?            _lockedLabel;
  double?            _lockedAngle;
  int                _lockConfirm  = 0;
  String?            _pendingLabel;
  double?            _pendingAngle;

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

  DirectionResult bleTrend(double distMeters, bool isMoving, double heading) {
    _rssiTrend.add(distMeters);
    if (_rssiTrend.length > 8) _rssiTrend.removeAt(0);

    if (!isMoving) {
      return const DirectionResult(
        arrowAngle: 0,
        label: 'Rotate slowly to find direction',
        source: DirectionSource.bleTrend,
      );
    }
    if (_rssiTrend.length < 6) {
      return const DirectionResult(arrowAngle: 0, label: 'Detecting direction...', source: DirectionSource.unknown);
    }

    final recent = (_rssiTrend.last + _rssiTrend[_rssiTrend.length - 2]) / 2;
    final older  = (_rssiTrend[_rssiTrend.length - 3] + _rssiTrend[_rssiTrend.length - 4]) / 2;
    final delta  = recent - older;
    const thresh = 0.5;

    double? newBearing;
    String  newLabel;
    if (delta < -thresh) {
      newBearing = heading; newLabel = 'Getting closer — keep going';
    } else if (delta > thresh) {
      newBearing = (heading + 180) % 360; newLabel = 'Moving away — turn around';
    } else {
      newBearing = _lockedAngle ?? heading; newLabel = 'Stable — sweep slowly';
    }

    if (newLabel == _pendingLabel) {
      _lockConfirm++;
      if (_lockConfirm >= kDirLockFrames) { _lockedLabel = newLabel; _lockedAngle = newBearing; }
    } else { _pendingLabel = newLabel; _pendingAngle = newBearing; _lockConfirm = 1; }

    final activeBearing = _lockedAngle ?? newBearing;
    final rAngle = _normalizeRad((activeBearing - heading) * math.pi / 180);

    return DirectionResult(arrowAngle: rAngle, label: _lockedLabel ?? newLabel, source: DirectionSource.bleTrend);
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
  static double distBetween(double la1, double lo1, double la2, double lo2) => Geolocator.distanceBetween(la1, lo1, la2, lo2);
  static String fmtDist(double m) => m < 1000 ? '~${m.round()}m' : '~${(m / 1000).toStringAsFixed(1)}km';
}

// ══════════════════════════════════════════
// LAST-SEEN SNAPSHOT (unchanged)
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
// PEER DATA (unchanged)
// ══════════════════════════════════════════
class PeerData {
  final double rssi;
  final double? lat, lon;
  final double heading;
  final int    timestamp;
  final String roomCode;
  final String deviceId;
  final String deviceType;

  PeerData({required this.rssi, this.lat, this.lon, required this.heading,
    required this.timestamp, required this.roomCode, required this.deviceId, this.deviceType = 'android'});

  Map<String, dynamic> toJson() => {
    'rssi': rssi, 'lat': lat, 'lon': lon, 'heading': heading,
    'ts': timestamp, 'rc': roomCode, 'did': deviceId, 'dt': deviceType,
  };

  static PeerData? fromJson(String raw, {required String expectedRoom, required String expectedDevice}) {
    try {
      final m   = jsonDecode(raw) as Map<String, dynamic>;
      final rc  = m['rc']  as String? ?? '';
      final did = m['did'] as String? ?? '';
      final ts  = m['ts']  as int?    ?? 0;
      final dt  = m['dt']  as String? ?? 'android';
      if (rc != expectedRoom) return null;
      if (did.isNotEmpty && expectedDevice.isNotEmpty && did != expectedDevice) return null;
      if (DateTime.now().millisecondsSinceEpoch - ts > kMaxPacketAgeMs) return null;
      return PeerData(
        rssi: (m['rssi'] as num).toDouble(),
        lat:  m['lat'] != null ? (m['lat'] as num).toDouble() : null,
        lon:  m['lon'] != null ? (m['lon'] as num).toDouble() : null,
        heading: (m['heading'] as num).toDouble(),
        timestamp: ts, roomCode: rc, deviceId: did, deviceType: dt,
      );
    } catch (_) { return null; }
  }
}

// ══════════════════════════════════════════
// IMU TRACKER (unchanged)
// ══════════════════════════════════════════
class IMUTracker {
  double _lastMag = 0; bool _moving = false;
  double movement = 0.0;
  void update(double x, double y, double z) {
    final mag = math.sqrt(x*x + y*y + z*z);
    _moving   = (mag - _lastMag).abs() > 0.4;
    _lastMag  = mag;
  }
  bool get isMoving => _moving;
}

// ══════════════════════════════════════════
// GPS SERVICE (unchanged)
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
// NEARBY CONNECTIONS MANAGER (unchanged)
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
          await _nearby.acceptConnection(id, onPayLoadRecieved: _onPayload, onPayloadTransferUpdate: (_, __) {});
        },
        onConnectionResult: (id, status) {
          if (status == Status.CONNECTED) { SharedBleState.nearbyEndpointId = id; onFriendFound?.call(id, 'Friend'); }
        },
        onDisconnected: (id) {
          if (SharedBleState.nearbyEndpointId == id) SharedBleState.nearbyEndpointId = null;
          onFriendLost?.call(id);
        },
        serviceId: 'com.fmf.$roomCode',
      );
      _advertising = true;
    } catch (e) { _log('NearbyAdv: $e'); }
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
              await _nearby.acceptConnection(id2, onPayLoadRecieved: _onPayload, onPayloadTransferUpdate: (_, __) {});
            },
            onConnectionResult: (id2, status) { if (status == Status.CONNECTED) onFriendFound?.call(id2, endName); },
            onDisconnected: (id2) => onFriendLost?.call(id2),
          );
        },
        onEndpointLost: (id) => onFriendLost?.call(id ?? ''),
        serviceId: 'com.fmf.$roomCode',
      );
      _discovering = true;
    } catch (e) { _log('NearbyDisc: $e'); }
  }

  static void _onPayload(String id, Payload p) {
    if (p.type != PayloadType.BYTES || p.bytes == null || _roomCode == null) return;
    final data = PeerData.fromJson(String.fromCharCodes(p.bytes!), expectedRoom: _roomCode!, expectedDevice: _pairedId ?? '');
    if (data != null) onPeerData?.call(data);
  }

  static Future<void> sendPeerData(PeerData data) async {
    if (SharedBleState.nearbyEndpointId == null) return;
    try { await _nearby.sendBytesPayload(SharedBleState.nearbyEndpointId!, Uint8List.fromList(jsonEncode(data.toJson()).codeUnits)); }
    catch (_) {}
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
// PERMISSION HELPER (unchanged)
// ══════════════════════════════════════════
class PermHelper {
  static Future<bool> bluetooth(BuildContext ctx) async {
    final state = await FlutterBluePlus.adapterState.first;
    if (state == BluetoothAdapterState.on) return true;
    if (!ctx.mounted) return false;
    await _showDialog(ctx, title: 'Bluetooth off', msg: "Turn on Bluetooth", icon: Icons.bluetooth_rounded, color: kAccent);
    return false;
  }

  static Future<bool> location(BuildContext ctx) async {
    var status = await Permission.location.status;
    if (status.isGranted) return true;
    if (status.isDenied) {
      if (ctx.mounted) {
        final ok = await _showConfirm(ctx, title: 'Location needed', msg: 'Used for GPS tracking and Bluetooth scanning.', icon: Icons.location_on_rounded, color: kGreen, actionLabel: 'Allow');
        if (!ok) return false;
      }
      status = await Permission.location.request();
    }
    if (status.isPermanentlyDenied && ctx.mounted) {
      await _showDialog(ctx, title: 'Location blocked', msg: 'Enable Location in App Settings.', icon: Icons.settings_rounded, color: kAmber, action: 'Open Settings', onAction: openAppSettings);
      return false;
    }
    return status.isGranted;
  }

  static Future<bool> nearby(BuildContext ctx) async {
    final needed = [Permission.location, Permission.bluetoothScan, Permission.bluetoothConnect, Permission.bluetoothAdvertise, Permission.nearbyWifiDevices];
    final missing = <Permission>[];
    for (final p in needed) { if (!(await p.status).isGranted) missing.add(p); }
    if (missing.isEmpty) return true;
    if (ctx.mounted) {
      final ok = await _showConfirm(ctx, title: 'Permissions required', msg: 'WiFi Direct needs Bluetooth, Location, and Nearby Devices permissions.', icon: Icons.wifi_rounded, color: kTeal, actionLabel: 'Grant');
      if (!ok) return false;
    }
    final results = await missing.request();
    if (results.values.any((s) => s.isPermanentlyDenied) && ctx.mounted) {
      await _showDialog(ctx, title: 'Permissions blocked', msg: 'Enable them in App Settings.', icon: Icons.settings_rounded, color: kAmber, action: 'Open Settings', onAction: openAppSettings);
      return false;
    }
    return results.values.every((s) => s.isGranted || s.isLimited);
  }

  static Future<void> _showDialog(BuildContext ctx, {required String title, required String msg, required IconData icon, required Color color, String? action, VoidCallback? onAction}) async {
    await showDialog(context: ctx, builder: (_) => _PermDialog(title: title, msg: msg, icon: icon, color: color, action: action, onAction: onAction));
  }

  static Future<bool> _showConfirm(BuildContext ctx, {required String title, required String msg, required IconData icon, required Color color, required String actionLabel}) async {
    final r = await showDialog<bool>(context: ctx, builder: (_) => _PermDialog(title: title, msg: msg, icon: icon, color: color, action: actionLabel, onAction: null, returnValue: true));
    return r ?? false;
  }
}

class _PermDialog extends StatelessWidget {
  final String title, msg; final IconData icon; final Color color;
  final String? action; final VoidCallback? onAction; final bool? returnValue;
  const _PermDialog({required this.title, required this.msg, required this.icon, required this.color, this.action, this.onAction, this.returnValue});

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: kSurface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: kBorder)),
    icon: Container(width: 48, height: 48, decoration: BoxDecoration(color: color.withOpacity(0.12), shape: BoxShape.circle, border: Border.all(color: color.withOpacity(0.2))), child: Icon(icon, color: color, size: 22)),
    title: Text(title, style: const TextStyle(color: kText, fontWeight: FontWeight.w600, fontSize: 17, letterSpacing: -0.3), textAlign: TextAlign.center),
    content: Text(msg, style: const TextStyle(color: kMuted, fontSize: 14, height: 1.5), textAlign: TextAlign.center),
    actions: [
      if (action != null) TextButton(onPressed: () { Navigator.pop(context, returnValue ?? true); onAction?.call(); }, child: Text(action!, style: TextStyle(color: color, fontWeight: FontWeight.w600))),
      TextButton(onPressed: () => Navigator.pop(context, false), child: Text(action == null ? 'OK' : 'Cancel', style: const TextStyle(color: kMuted))),
    ],
  );
}

// ══════════════════════════════════════════
// SHARED STATE (unchanged)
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

  static void pair(BluetoothDevice d, String name) { pairedDevice = d; pairedDeviceName = name; pairedDeviceId = d.remoteId.str; }
  static void unpair() { pairedDevice = null; pairedDeviceName = null; pairedDeviceId = null; nearbyEndpointId = null; }
  static void setRoom(String code, String name) { roomCode = code; myName = name; }
}

enum ProximityLevel { near, medium, far, unknown }
extension PLExt on ProximityLevel {
  Color get color { switch (this) { case ProximityLevel.near: return kGreen; case ProximityLevel.medium: return kAmber; case ProximityLevel.far: return kRed; case ProximityLevel.unknown: return kMuted; } }
  String get label { switch (this) { case ProximityLevel.near: return 'NEAR'; case ProximityLevel.medium: return 'MEDIUM'; case ProximityLevel.far: return 'FAR'; case ProximityLevel.unknown: return '···'; } }
  static ProximityLevel fromMeters(double m) { if (m < 5) return ProximityLevel.near; if (m < 20) return ProximityLevel.medium; return ProximityLevel.far; }
}

class RoomSession {
  static String? activeCode;
  static String generate() { final c = 'FMF-${(math.Random().nextInt(9000) + 1000)}'; activeCode = c; return c; }
  static bool validate(String s) => RegExp(r'^FMF-\d{4}$').hasMatch(s.trim().toUpperCase());
}

// ══════════════════════════════════════════
// MAIN
// ══════════════════════════════════════════
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarBrightness: Brightness.dark,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: kBg,
  ));
  try { await Firebase.initializeApp(); } catch (_) { _log('Firebase init skipped'); }
  FlutterBluePlus.setLogLevel(kReleaseMode ? LogLevel.none : LogLevel.warning);
  runApp(const FindMyFriendApp());
}

// ══════════════════════════════════════════
// APP
// ══════════════════════════════════════════
class FindMyFriendApp extends StatelessWidget {
  const FindMyFriendApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Find My Friend',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: kBg,
      colorScheme: const ColorScheme.dark(primary: kAccent, secondary: kTeal, surface: kSurface),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: _FadeSlideTransitionBuilder(),
      }),
    ),
    initialRoute: '/',
    routes: {
      '/': (_) => const SplashScreen(),
      '/home': (_) => const HomeScreen(),
      '/host': (_) => const HostScreen(),
      '/join': (_) => const JoinScreen(),
    },
    onGenerateRoute: (s) {
      if (s.name == '/chat') { final a = s.arguments as Map<String, String>; return _fadeRoute(ChatScreen(roomCode: a['roomCode']!, role: a['role']!, displayName: a['displayName'] ?? 'Me')); }
      if (s.name == '/radar') { final a = s.arguments as Map<String, dynamic>; return _fadeRoute(RadarScreen(device: a['device'] as BluetoothDevice, deviceName: a['deviceName'] as String, fromChat: a['fromChat'] as bool? ?? false)); }
      if (s.name == '/calibrate') { final a = s.arguments as Map<String, dynamic>; return _fadeRoute(CalibrationScreen(device: a['device'] as BluetoothDevice)); }
      return null;
    },
  );
}

PageRoute _fadeRoute(Widget page) => PageRouteBuilder(
  pageBuilder: (_, anim, __) => page,
  transitionDuration: const Duration(milliseconds: 300),
  transitionsBuilder: (_, anim, __, child) => FadeTransition(
    opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
    child: SlideTransition(
      position: Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero)
          .animate(CurvedAnimation(parent: anim, curve: Curves.easeOut)),
      child: child,
    ),
  ),
);

class _FadeSlideTransitionBuilder extends PageTransitionsBuilder {
  const _FadeSlideTransitionBuilder();
  @override
  Widget buildTransitions<T>(route, ctx, anim, secAnim, child) => FadeTransition(
    opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
    child: child,
  );
}

// ══════════════════════════════════════════
// SPLASH SCREEN
// ══════════════════════════════════════════
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade, _scale;

  @override
  void initState() {
    super.initState();
    _ctrl  = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
    _fade  = CurvedAnimation(parent: _ctrl, curve: const Interval(0, 0.6, curve: Curves.easeOut));
    _scale = Tween<double>(begin: 0.88, end: 1.0).animate(CurvedAnimation(parent: _ctrl, curve: const Interval(0, 0.7, curve: Curves.easeOut)));
    _ctrl.forward();
    Future.delayed(const Duration(milliseconds: 2000), () {
      if (!mounted) return;
      Navigator.pushReplacementNamed(context, '/home');
    });
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: Center(
      child: FadeTransition(
        opacity: _fade,
        child: ScaleTransition(
          scale: _scale,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Logo mark
            Container(
              width: 80, height: 80,
              decoration: BoxDecoration(
                color: kSurface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: kBorder, width: 1),
                boxShadow: [BoxShadow(color: kAccent.withOpacity(0.15), blurRadius: 40, spreadRadius: 8)],
              ),
              child: const Icon(Icons.radar_rounded, color: kAccent, size: 38),
            ),
            const SizedBox(height: 20),
            const Text('Find My Friend',
              style: TextStyle(color: kText, fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.5)),
            const SizedBox(height: 6),
            const Text('works offline · BLE · WiFi · GPS',
              style: TextStyle(color: kMuted, fontSize: 13, letterSpacing: 0.1)),
          ]),
        ),
      ),
    ),
  );
}

// ══════════════════════════════════════════
// HOME SCREEN — Premium redesign
// ══════════════════════════════════════════
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade;
  late Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _log('ANALYTICS: app opened');
    _ctrl  = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));
    _fade  = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _slide = Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero)
        .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
    _ctrl.forward();
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  Future<void> _openFeedbackEmail() async {
    final Uri emailUri = Uri(
      scheme: 'mailto',
      path: 'chinmayvaghela99@gmail.com',
      queryParameters: {
        'subject': 'Find My Friend - Feedback',
        'body': 'Hi,\n\nDevice:\n(Android / iPhone)\n\nIssue:\n(Describe the problem)\n\nSteps to reproduce:\n1.\n2.\n3.\n\nApp Version:\n'
      },
    );
    try {
      final launched = await launchUrl(emailUri);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No email app found.'), backgroundColor: kSurface, behavior: SnackBarBehavior.floating));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Failed to open email app.'), backgroundColor: kSurface, behavior: SnackBarBehavior.floating));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: SafeArea(
      child: FadeTransition(
        opacity: _fade,
        child: SlideTransition(
          position: _slide,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 48),

                // Top row
                Row(children: [
                  Container(
                    width: 40, height: 40,
                    decoration: BoxDecoration(
                      color: kSurface, borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: kBorder)),
                    child: const Icon(Icons.radar_rounded, color: kAccent, size: 20),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(20), border: Border.all(color: kBorder)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 6, height: 6, decoration: const BoxDecoration(color: kGreen, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      const Text('Offline-ready', style: TextStyle(color: kMuted, fontSize: 11, fontWeight: FontWeight.w500)),
                    ]),
                  ),
                ]),

                const SizedBox(height: 40),

                const Text('Find\nYour Friend', style: TextStyle(
                  color: kText, fontSize: 44, fontWeight: FontWeight.w700,
                  height: 1.05, letterSpacing: -1.5)),

                const SizedBox(height: 12),

                const Text('Find friends nearby without internet',
                  style: TextStyle(color: kMuted, fontSize: 15, height: 1.6)),

                const SizedBox(height: 32),

                // Privacy banner
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: kAccent.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: kAccent.withOpacity(0.12)),
                  ),
                  child: Row(children: [
                    Icon(Icons.shield_outlined, color: kAccent.withOpacity(0.6), size: 14),
                    const SizedBox(width: 10),
                    const Expanded(child: Text(
                      'No personal data is stored. Everything works locally.',
                      style: TextStyle(fontSize: 11, color: kMuted, height: 1.4))),
                  ]),
                ),

                const Spacer(),

                // How it works chips
                Row(children: [
                  _FeatureChip(icon: Icons.bluetooth_rounded, label: 'BLE', color: kGreen),
                  const SizedBox(width: 8),
                  _FeatureChip(icon: Icons.wifi_rounded, label: 'WiFi Direct', color: kAccent),
                  const SizedBox(width: 8),
                  _FeatureChip(icon: Icons.gps_fixed_rounded, label: 'GPS', color: kAmber),
                ]),

                const SizedBox(height: 20),

                // Host button
                _ActionButton(
                  label: 'Create Room',
                  sublabel: 'Generate a code for your friend',
                  icon: Icons.add_circle_outline_rounded,
                  isPrimary: true,
                  onTap: () => Navigator.pushNamed(context, '/host'),
                ),

                const SizedBox(height: 10),

                // Join button
                _ActionButton(
                  label: 'Join Room',
                  sublabel: 'Enter a code or scan QR',
                  icon: Icons.qr_code_scanner_rounded,
                  isPrimary: false,
                  onTap: () => Navigator.pushNamed(context, '/join'),
                ),

                const SizedBox(height: 24),
                Center(child: Text('📍 Use radar to locate your friend', style: TextStyle(color: kMuted.withOpacity(0.7), fontSize: 12))),
                const SizedBox(height: 12),
                Center(
                  child: TextButton.icon(
                    onPressed: _openFeedbackEmail,
                    icon: const Icon(Icons.feedback_outlined, size: 14, color: kMuted),
                    label: const Text('Report Issue', style: TextStyle(fontSize: 12, color: kMuted)),
                  ),
                ),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _FeatureChip extends StatelessWidget {
  final IconData icon; final String label; final Color color;
  const _FeatureChip({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: color.withOpacity(0.08), borderRadius: BorderRadius.circular(20),
      border: Border.all(color: color.withOpacity(0.2))),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: color, size: 12),
      const SizedBox(width: 5),
      Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600)),
    ]),
  );
}

// ══════════════════════════════════════════
// HOST SCREEN — Premium redesign
// ══════════════════════════════════════════
class HostScreen extends StatefulWidget { const HostScreen({super.key}); @override State<HostScreen> createState() => _HostScreenState(); }
class _HostScreenState extends State<HostScreen> with SingleTickerProviderStateMixin {
  late AnimationController _pulse; late Animation<double> _pulseAnim;
  late String _roomCode; final _nameCtrl = TextEditingController(text: 'Host'); bool _nearbyActive = false;

  @override
  void initState() {
    super.initState();
    _roomCode = RoomSession.generate();
    SharedBleState.setRoom(_roomCode, 'Host');
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 2000))..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.9, end: 1.1).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut));
    _initNearby();
  }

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
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: SafeArea(child: Column(children: [
      // Top bar
      Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14), child: Row(children: [
        _IconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () { NearbyManager.stopAll(); Navigator.pop(context); }),
        const Spacer(),
        _StatusPill(label: _nearbyActive ? 'Broadcasting' : 'Ready', active: _nearbyActive),
      ])),

      Expanded(child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 24), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 8),
        const Text('Your Room', style: TextStyle(color: kText, fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -0.8)),
        const SizedBox(height: 4),
        Text(_nearbyActive ? 'WiFi Direct active' : 'Share code with your friend', style: const TextStyle(color: kMuted, fontSize: 14)),

        const SizedBox(height: 32),

        // Pulse animation
        Center(child: AnimatedBuilder(animation: _pulseAnim, builder: (_, __) =>
          Transform.scale(scale: _pulseAnim.value, child: Container(
            width: 80, height: 80,
            decoration: BoxDecoration(
              color: kAccent.withOpacity(0.1),
              shape: BoxShape.circle,
              border: Border.all(color: kAccent.withOpacity(0.3), width: 1.5),
              boxShadow: [BoxShadow(color: kAccent.withOpacity(0.2), blurRadius: 24, spreadRadius: 4)],
            ),
            child: const Icon(Icons.wifi_tethering_rounded, color: kAccent, size: 34),
          ))
        )),

        const SizedBox(height: 32),

        // Name field
        _PremiumField(controller: _nameCtrl, hint: 'Your display name', icon: Icons.person_outline_rounded),
        const SizedBox(height: 16),

        // Room code card
        GestureDetector(
          onTap: () { Clipboard.setData(ClipboardData(text: _roomCode)); ScaffoldMessenger.of(context).showSnackBar(_toast('Copied to clipboard')); },
          child: Container(
            width: double.infinity, padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16), border: Border.all(color: kBorder)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Room Code', style: TextStyle(color: kMuted, fontSize: 11, fontWeight: FontWeight.w500, letterSpacing: 0.5)),
              const SizedBox(height: 8),
              Row(children: [
                Text(_roomCode, style: const TextStyle(color: kText, fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: 4)),
                const Spacer(),
                Icon(Icons.copy_rounded, color: kMuted.withOpacity(0.5), size: 16),
              ]),
            ]),
          ),
        ),

        const SizedBox(height: 16),

        // QR code card
        Container(
          width: double.infinity, padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16), border: Border.all(color: kBorder)),
          child: Column(children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
              child: QrImageView(data: _roomCode, version: QrVersions.auto, size: 160, backgroundColor: Colors.white,
                eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF0B0B0C)),
                dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Color(0xFF0B0B0C))),
            ),
            const SizedBox(height: 12),
            const Text('Friend can scan this QR code', style: TextStyle(color: kMuted, fontSize: 12)),
          ]),
        ),

        if (_nearbyActive) ...[
          const SizedBox(height: 12),
          _InfoStrip(icon: Icons.wifi_rounded, color: kTeal, text: 'WiFi Direct — auto-connect when friend is nearby'),
        ],

        const SizedBox(height: 24),

        _ActionButton(label: 'Open Chat', sublabel: 'Chat · radar · location', icon: Icons.chat_bubble_outline_rounded, isPrimary: true, onTap: _goToChat),
        const SizedBox(height: 24),
      ]))),
    ])),
  );
}

// ══════════════════════════════════════════
// JOIN SCREEN — Premium redesign
// ══════════════════════════════════════════
class JoinScreen extends StatefulWidget { const JoinScreen({super.key}); @override State<JoinScreen> createState() => _JoinScreenState(); }
class _JoinScreenState extends State<JoinScreen> with SingleTickerProviderStateMixin {
  late AnimationController _scanCtrl; late Animation<double> _rotateAnim;
  final _codeCtrl = TextEditingController(); final _nameCtrl = TextEditingController(text: 'Guest');
  final List<ScanResult> _devices = []; bool _isScanning = false, _isConnecting = false, _nearbyActive = false; String _error = '';

  @override
  void initState() {
    super.initState();
    _scanCtrl  = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();
    _rotateAnim = Tween<double>(begin: 0, end: 2 * math.pi).animate(CurvedAnimation(parent: _scanCtrl, curve: Curves.linear));
    FlutterBluePlus.scanResults.listen((r) { if (mounted) setState(() { _devices.clear(); _devices.addAll(r.where((d) => d.device.platformName.isNotEmpty)); }); });
    FlutterBluePlus.isScanning.listen((s) { if (mounted) setState(() => _isScanning = s); });
  }

  @override void dispose() { _scanCtrl.dispose(); _codeCtrl.dispose(); _nameCtrl.dispose(); FlutterBluePlus.stopScan(); super.dispose(); }

  Future<void> _startScan() async {
    final lok = await PermHelper.location(context); if (!lok || !mounted) return;
    final btk = await PermHelper.bluetooth(context); if (!btk || !mounted) return;
    setState(() => _devices.clear());
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
  }

  void _tryConnect(String code) {
    final name = _nameCtrl.text.trim().isEmpty ? 'Guest' : _nameCtrl.text.trim();
    setState(() { _error = ''; _isConnecting = true; });
    Future.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      final t = code.trim().toUpperCase();
      if (RoomSession.validate(t)) {
        SharedBleState.setRoom(t, name);
        _startNearbyDiscovery(t, name);
        Navigator.pushReplacementNamed(context, '/chat', arguments: {'roomCode': t, 'role': 'guest', 'displayName': name});
      } else { setState(() { _error = 'Invalid code — format: FMF-0000'; _isConnecting = false; }); }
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
    try {
      await r.device.connect(timeout: const Duration(seconds: 10));
      SharedBleState.pair(r.device, r.device.platformName);
      if (mounted) { setState(() => _isConnecting = false); ScaffoldMessenger.of(context).showSnackBar(_toast('Paired with ${r.device.platformName}')); }
    } catch (_) { if (mounted) { setState(() => _isConnecting = false); ScaffoldMessenger.of(context).showSnackBar(_toast('Connection failed — move closer')); } }
  }

  void _openRadar(ScanResult r) async {
    if (!SharedBleState.hasPairedDevice || SharedBleState.pairedDeviceId != r.device.remoteId.str) { await _pairDevice(r); if (!SharedBleState.hasPairedDevice) return; }
    await FlutterBluePlus.stopScan(); if (!mounted) return;
    Navigator.pushNamed(context, '/radar', arguments: {'device': SharedBleState.pairedDevice!, 'deviceName': SharedBleState.pairedDeviceName!, 'fromChat': false});
  }

  void _openCalibrate(ScanResult r) async {
    if (!SharedBleState.hasPairedDevice || SharedBleState.pairedDeviceId != r.device.remoteId.str) { await _pairDevice(r); if (!SharedBleState.hasPairedDevice) return; }
    await FlutterBluePlus.stopScan(); if (!mounted) return;
    Navigator.pushNamed(context, '/calibrate', arguments: {'device': SharedBleState.pairedDevice!});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: SafeArea(child: Column(children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14), child: Row(children: [
        _IconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () { FlutterBluePlus.stopScan(); Navigator.pop(context); }),
        const Spacer(),
        _StatusPill(label: _isScanning ? 'Scanning' : _nearbyActive ? 'Connected' : 'Idle', active: _isScanning || _nearbyActive),
      ])),

      Expanded(child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 24), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 8),
        const Text('Join Room', style: TextStyle(color: kText, fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -0.8)),
        const SizedBox(height: 4),
        const Text('Enter a code or scan nearby devices', style: TextStyle(color: kMuted, fontSize: 14)),

        const SizedBox(height: 28),

        _PremiumField(controller: _nameCtrl, hint: 'Your display name', icon: Icons.person_outline_rounded),
        const SizedBox(height: 12),

        // Code entry
        Row(children: [
          Expanded(child: _PremiumField(
            controller: _codeCtrl, hint: 'FMF-0000', icon: Icons.tag_rounded,
            isCode: true, hasError: _error.isNotEmpty,
            onChanged: (_) => setState(() => _error = ''),
          )),
          const SizedBox(width: 10),
          _TapTarget(
            onTap: _isConnecting ? null : () => _tryConnect(_codeCtrl.text),
            child: Container(
              width: 52, height: 52,
              decoration: BoxDecoration(
                color: kAccent, borderRadius: BorderRadius.circular(14),
                boxShadow: [BoxShadow(color: kAccent.withOpacity(0.25), blurRadius: 16, offset: const Offset(0, 6))]),
              child: _isConnecting
                  ? const Padding(padding: EdgeInsets.all(14), child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20),
            ),
          ),
        ]),

        if (_error.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(_error, style: const TextStyle(color: kRed, fontSize: 12)),
        ],

        if (SharedBleState.hasPairedDevice) ...[
          const SizedBox(height: 12),
          _PairedBanner(),
        ],

        const SizedBox(height: 24),

        // Nearby devices
        Row(children: [
          const Text('NEARBY DEVICES', style: TextStyle(color: kMuted, fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1)),
          const Spacer(),
          _TapTarget(
            onTap: () => _isScanning ? FlutterBluePlus.stopScan() : _startScan(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: _isScanning ? kRed.withOpacity(0.1) : kAccent.withOpacity(0.1),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _isScanning ? kRed.withOpacity(0.3) : kAccent.withOpacity(0.3)),
              ),
              child: Text(_isScanning ? 'Stop' : 'Scan', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _isScanning ? kRed : kAccent)),
            ),
          ),
        ]),

        const SizedBox(height: 10),

        if (_isScanning) ...[
          Center(child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: AnimatedBuilder(animation: _rotateAnim, builder: (_, __) =>
              Transform.rotate(angle: _rotateAnim.value,
                child: CustomPaint(size: const Size(56, 56), painter: _SweepArcPainter()))),
          )),
          const SizedBox(height: 8),
        ],

        _devices.isEmpty
            ? _EmptyState(isScanning: _isScanning)
            : Column(children: _devices.map((r) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _DeviceTile(
                  name: r.device.platformName, rssi: r.rssi,
                  isPaired: SharedBleState.pairedDeviceId == r.device.remoteId.str,
                  onTap: () => _openRadar(r),
                  onLongPress: () => _openCalibrate(r),
                ))).toList()),

        if (_devices.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('Tap to pair & open radar  ·  Long press to calibrate', style: TextStyle(color: kMuted, fontSize: 11)),
        ],

        const SizedBox(height: 40),
      ]))),
    ])),
  );
}

// ══════════════════════════════════════════
// CALIBRATION SCREEN — Premium redesign
// ══════════════════════════════════════════
class CalibrationScreen extends StatefulWidget {
  final BluetoothDevice device;
  const CalibrationScreen({super.key, required this.device});
  @override State<CalibrationScreen> createState() => _CalibrationScreenState();
}
class _CalibrationScreenState extends State<CalibrationScreen> {
  final List<double> _readings = []; Timer? _timer; bool _done = false; String? _error;
  static const int _target = 20;

  @override void initState() { super.initState(); _ensureConnectedThenCollect(); }

  Future<void> _ensureConnectedThenCollect() async {
    try {
      // Ensure BLE connection is active before reading RSSI
      if (!widget.device.isConnected) {
        await widget.device.connect(timeout: const Duration(seconds: 8));
      }
      if (mounted) _collect();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not connect — move closer and retry');
    }
  }

  void _collect() {
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      try {
        final rssi = await widget.device.readRssi();
        if (mounted) setState(() => _readings.add(rssi.toDouble()));
        if (_readings.length >= _target) { _timer?.cancel(); DistanceConfig.calibrate(_readings); if (mounted) setState(() => _done = true); }
      } catch (e) {
        _timer?.cancel();
        if (mounted) setState(() => _error = 'Lost connection — go back and retry');
      }
    });
  }

  @override void dispose() { _timer?.cancel(); super.dispose(); }
  double get _avg => _readings.isEmpty ? 0 : _readings.reduce((a, b) => a + b) / _readings.length;

  @override
  Widget build(BuildContext context) {
    final p = (_readings.length / _target).clamp(0.0, 1.0);
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(child: Padding(padding: const EdgeInsets.all(24), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _IconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.pop(context)),
        const SizedBox(height: 32),
        const Text('Calibrate', style: TextStyle(color: kText, fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -1)),
        const SizedBox(height: 6),
        Text(_error != null ? _error! : _done ? 'txPower = ${_avg.toStringAsFixed(1)} dBm — done!' : 'Hold both phones exactly 1 meter apart.\nStay completely still for 10 seconds.\nThis tunes distance accuracy for your devices.',
          style: TextStyle(color: _error != null ? kRed : kMuted, fontSize: 14, height: 1.5)),
        const SizedBox(height: 40),
        Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16), border: Border.all(color: kBorder)), child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            const Text('Readings', style: TextStyle(color: kMuted, fontSize: 13)),
            Text('${_readings.length} / $_target', style: const TextStyle(color: kText, fontSize: 13, fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 14),
          ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(
            value: p, minHeight: 6,
            backgroundColor: kBorder,
            valueColor: AlwaysStoppedAnimation(_done ? kGreen : kAccent))),
          if (_readings.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _MiniStat(label: 'Current', value: '${_readings.last.toInt()} dBm'),
              _MiniStat(label: 'Average', value: '${_avg.toStringAsFixed(1)} dBm'),
              _MiniStat(label: 'Status', value: _done ? 'Done ✓' : 'Collecting'),
            ]),
          ],
        ])),
        if (_done) ...[
          const SizedBox(height: 20),
          _ActionButton(label: 'Done', sublabel: 'Distance now calibrated', icon: Icons.check_rounded, isPrimary: true, onTap: () => Navigator.pop(context)),
        ],
      ]))),
    );
  }
}
class _MiniStat extends StatelessWidget {
  final String label, value;
  const _MiniStat({required this.label, required this.value});
  @override Widget build(BuildContext context) => Column(children: [
    Text(label, style: const TextStyle(fontSize: 10, color: kMuted)),
    const SizedBox(height: 4),
    Text(value, style: const TextStyle(fontSize: 12, color: kText, fontWeight: FontWeight.w600)),
  ]);
}

// ══════════════════════════════════════════
// RADAR SCREEN — Premium redesign
// Full sensor-fusion pipeline preserved from v5
// ══════════════════════════════════════════
class RadarScreen extends StatefulWidget {
  final BluetoothDevice device; final String deviceName; final bool fromChat;
  const RadarScreen({super.key, required this.device, required this.deviceName, this.fromChat = false});
  @override State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen> with TickerProviderStateMixin {
  final _fusion       = SmartFusion();
  final _imu          = IMUTracker();
  final _compass      = CompassFilter();
  final _modeSwitcher = ModeSwitcher();
  final _connSM       = ConnectionStateMachine();
  final _confidence   = ConfidenceScorer();
  final _dirEngine    = DirectionEngine();
  final _lastSeen     = LastSeenSnapshot();

  double _rawRssi   = -100;
  double _distMeters = 999;
  double _compassHeading   = 0;
  double _uiCompassHeading = 0;
  bool   _isMoving         = false;
  bool   _wifiConnected    = false;

  Position? _myPos; double _gpsAccuracy = 999; bool _gpsActive = false;
  double? _friendLat, _friendLon, _peerRssi;
  int?    _peerDataTs;
  Timer?  _gpsTimer;
  double? _lastAcceptedLat, _lastAcceptedLon;
  double? _friendVelLat, _friendVelLon;
  DateTime? _lastPeerDataTime;
  double? _lastPeerLat, _lastPeerLon;
  final List<double> _rawBuffer = [];
  double _emaRssi = -100;
  bool _peerIsIOS = false;

  void _checkIOS(String? payloadType) {
    bool detected = false;
    if (payloadType != null) {
      detected = (payloadType == 'ios');
    } else {
      final name = widget.deviceName.toLowerCase();
      if (name.contains('iphone') || name.contains('ipad') || name.contains('ios')) detected = true;
    }
    if (detected && !_peerIsIOS) {
      _peerIsIOS = true;
      NearbyManager.stopAll();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Using Bluetooth (limited range on iPhone)'), backgroundColor: kSurface, behavior: SnackBarBehavior.floating));
      });
    }
  }

  DirectionResult _dirResult = const DirectionResult(label: 'Initialising...', source: DirectionSource.unknown);
  double? _prevArrowAngle;

  TrackingMode   _trackingMode = TrackingMode.unknown;
  ProximityLevel _level        = ProximityLevel.unknown;

  Duration get _scanInterval {
    switch (_trackingMode) {
      case TrackingMode.ble:  return const Duration(milliseconds: 500);
      case TrackingMode.wifi: return const Duration(milliseconds: 1000);
      default:                return const Duration(milliseconds: 2000);
    }
  }

  Timer? _rssiTimer;
  StreamSubscription? _accelSub, _compassSub;
  late AnimationController _pulseCtrl, _arrowCtrl, _modeSwitchCtrl;
  late Animation<double>   _pulseScale;

  @override
  void initState() {
    super.initState();
    _log('ANALYTICS: tracking started');
    _pulseCtrl      = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat(reverse: true);
    _pulseScale     = Tween<double>(begin: 0.94, end: 1.06).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _arrowCtrl      = AnimationController(vsync: this, duration: const Duration(milliseconds: 800))..repeat(reverse: true);
    _modeSwitchCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));
    _connSM.onConnecting();
    _startRssi(); _startIMU(); _startCompass(); _startGps(); _listenNearby();
  }

  double _quickDistance(double raw) {
    if (raw > -55) return 1.0;
    if (raw > -70) return 1.0 + ((-55 - raw) / 15.0) * 4.0;
    return -1;
  }

  TrackingMode _resolveMode() {
    final gpsGood = _gpsActive && _gpsAccuracy < 20 && _friendLat != null;
    return _modeSwitcher.evaluate(
      distMeters: _distMeters, 
      bleAvailable: _connSM.isConnected, 
      wifiAvailable: _wifiConnected
    );
  }

  double _smoothAngle(double prev, double next) {
    double diff = next - prev;

    // normalize angle (-π to π)
    while (diff > math.pi) diff -= 2 * math.pi;
    while (diff < -math.pi) diff += 2 * math.pi;

    // limit sudden jumps (max 60° per frame)
    const double maxStep = math.pi / 3;

    if (diff > maxStep) diff = maxStep;
    if (diff < -maxStep) diff = -maxStep;

    // apply smoothing
    return prev + diff * 0.35;
  }

  double _stabilizeDistance(double raw) {
    if (_distMeters == 999) return raw;
    final prev  = _distMeters;
    final delta = (raw - prev).abs();
    double result;
    if (delta < 1.0)        result = prev;
    else if (delta > 10.0)  result = prev + (raw - prev) * 0.30;
    else                    result = prev * 0.65 + raw * 0.35;
    return result.clamp(0.5, 120.0);
  }

  void _startRssi() {
    _rssiTimer?.cancel();
    _rssiTimer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      final device = SharedBleState.pairedDevice ?? widget.device;
      try {
        if (!device.isConnected) return;
        final raw = await device.readRssi();
        if (!mounted) return;
        
        print("RSSI UPDATE: $raw");

        final quick = _quickDistance(raw.toDouble());
        if (quick > 0) {
          setState(() { _rawRssi = raw.toDouble(); _distMeters = quick; _level = PLExt.fromMeters(quick); _trackingMode = TrackingMode.ble; _connSM.onConnected(); });
          return;
        }

        _connSM.onConnected();
        if ((_rawRssi - raw).abs() > 8 && _rawRssi != -100) return;
        
        _rawBuffer.add(raw.toDouble());
        if (_rawBuffer.length > 5) _rawBuffer.removeAt(0);
        final rollAvg = _rawBuffer.reduce((a, b) => a + b) / _rawBuffer.length;
        _emaRssi = _emaRssi == -100 ? rollAvg : (_emaRssi * 0.7 + rollAvg * 0.3);

        _fusion.setMoving(_isMoving);
        final fused = _fusion.fuse(_emaRssi);
        final dist  = _stabilizeDistance(fused);
        _confidence.updateDist(dist);
        _confidence.updateRssi(_fusion.maVariance);
        _confidence.updateMotion(_isMoving);
        if (_gpsActive) _confidence.updateGps(_gpsAccuracy);

        final prevMode = _trackingMode;
        final mode     = _resolveMode();
        if (mode != prevMode) _modeSwitchCtrl.forward(from: 0);

        final dir   = _computeDirection(dist);
        final level = PLExt.fromMeters(dist);
        if (dist < 5)       HapticFeedback.mediumImpact();
        else if (dist < 20) HapticFeedback.lightImpact();
        if (_confidence.level != ConfidenceLevel.low) _lastSeen.record(dist: dist, angle: dir.arrowAngle, lbl: dir.label);

        setState(() { _rawRssi = raw.toDouble(); _distMeters = dist; _level = level; _dirResult = dir; _trackingMode = _resolveMode(); });
        if (mode != prevMode) { _rssiTimer?.cancel(); _startRssi(); }
      } catch (e) {
        _connSM.onLost();
        if (mounted) { setState(() => _trackingMode = TrackingMode.lost); _connSM.startReconnect(() => device.connect(timeout: const Duration(seconds: 8)), () { if (mounted) setState(() {}); }); }
      }
    });
  }

  DirectionResult _computeDirection(double distMeters) {
    if (distMeters <= 2.0) {
      return DirectionResult(
        arrowAngle: _prevArrowAngle ?? 0,
        label: "Very close — look around",
        source: DirectionSource.lastKnown,
      );
    }
    if (_confidence.level == ConfidenceLevel.low) {
      return DirectionResult(arrowAngle: _prevArrowAngle ?? 0, label: 'Move or rotate to improve accuracy', source: DirectionSource.unknown);
    }
    final gpsGood = _gpsActive && _gpsAccuracy < 20 && _myPos != null && _friendLat != null && _friendLon != null;
    if (gpsGood) {
      final raw = DirectionEngine.gpsAngleRad(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!, _compassHeading);
      if (_prevArrowAngle == null) {
        _prevArrowAngle = raw;
      } else {
        _prevArrowAngle = _smoothAngle(_prevArrowAngle!, raw);
      }
      return DirectionResult(arrowAngle: _prevArrowAngle!, label: DirectionEngine.gpsBearingLabel(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!, _compassHeading), source: DirectionSource.gps);
    }
    final ble = _dirEngine.bleTrend(distMeters, _isMoving, _compassHeading);
    final rawBle = ble.arrowAngle ?? (_prevArrowAngle ?? 0);
    if (_prevArrowAngle == null) {
      _prevArrowAngle = rawBle;
    } else {
      _prevArrowAngle = _smoothAngle(_prevArrowAngle!, rawBle);
    }
    return DirectionResult(arrowAngle: _prevArrowAngle!, label: ble.label, source: ble.source);
  }

  double _smoothPitch = 0;
  double _smoothRoll  = 0;

  void _updateParallax(double pitch, double roll) {
    const alpha = 0.08;
    _smoothPitch += (pitch - _smoothPitch) * alpha;
    _smoothRoll  += (roll - _smoothRoll) * alpha;
  }

  DateTime? _lastMovementTime;

  void _startIMU() {
    _accelSub = accelerometerEventStream().listen((e) {
      final double x = e.x;
      final double y = e.y;
      final double z = e.z;

      // compute movement magnitude
      double currentMovement = math.sqrt(x * x + y * y + z * z);

      // optional smoothing (recommended)
      _imu.movement = (_imu.movement * 0.7) + (currentMovement * 0.3);

      _imu.update(e.x, e.y, e.z);
      
      print("IMU movement: ${_imu.movement}");

      if (_imu.movement > 0.05) {
        _isMoving = true;
        _lastMovementTime = DateTime.now();
      }

      if (_isMoving && _lastMovementTime != null) {
        final diff = DateTime.now().difference(_lastMovementTime!);
        if (diff.inMilliseconds > 1500) {
          _isMoving = false;
        }
      }

      if (mounted) setState(() {
        _updateParallax((e.y / 9.8).clamp(-0.1, 0.1), (-e.x / 9.8).clamp(-0.1, 0.1));
      });
    });
  }

  void _startCompass() {
    _compassSub = FlutterCompass.events?.listen((e) {
      if (e.heading == null || !mounted) return;
      final filtered = _compass.update(e.heading!);
      double diff = filtered - _uiCompassHeading;
      while (diff >  180) diff -= 360;
      while (diff < -180) diff += 360;
      setState(() { _compassHeading = filtered; _uiCompassHeading = ((_uiCompassHeading + diff * 0.20) % 360 + 360) % 360; });
    });
  }

  void _startGps() async {
    if (!mounted) return;
    final ok = await PermHelper.location(context);
    if (!ok || !mounted) return;
    _gpsTimer?.cancel();
    _gpsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      try {
        final p = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.best, timeLimit: const Duration(seconds: 3));
        if (!mounted) return;
        if (p.accuracy > 20 || p.speed > 30) return;
        if (_lastAcceptedLat != null) {
          final d = Geolocator.distanceBetween(_lastAcceptedLat!, _lastAcceptedLon!, p.latitude, p.longitude);
          if (d > 50) {
            final dLat = _lastAcceptedLat! + (p.latitude  - _lastAcceptedLat!) * 0.30;
            final dLon = _lastAcceptedLon! + (p.longitude - _lastAcceptedLon!) * 0.30;
            setState(() { _myPos = p; _gpsActive = true; _gpsAccuracy = p.accuracy; _lastAcceptedLat = dLat; _lastAcceptedLon = dLon; });
            if (SharedBleState.nearbyEndpointId != null) await NearbyManager.sendPeerData(PeerData(rssi: _rawRssi, lat: dLat, lon: dLon, heading: _compassHeading, timestamp: DateTime.now().millisecondsSinceEpoch, roomCode: SharedBleState.roomCode ?? '', deviceId: SharedBleState.pairedDeviceId ?? '', deviceType: Platform.isIOS ? 'ios' : 'android'));
            return;
          }
        }
        _lastAcceptedLat = p.latitude; _lastAcceptedLon = p.longitude;
        setState(() { _myPos = p; _gpsActive = true; _gpsAccuracy = p.accuracy; });
        if (SharedBleState.nearbyEndpointId != null) await NearbyManager.sendPeerData(PeerData(rssi: _rawRssi, lat: p.latitude, lon: p.longitude, heading: _compassHeading, timestamp: DateTime.now().millisecondsSinceEpoch, roomCode: SharedBleState.roomCode ?? '', deviceId: SharedBleState.pairedDeviceId ?? '', deviceType: Platform.isIOS ? 'ios' : 'android'));
      } catch (_) {}
    });
  }

  void _listenNearby() {
    if (_peerIsIOS) return;
    NearbyManager.onFriendFound = (_, __) { if (mounted) setState(() => _wifiConnected = true); };
    NearbyManager.onFriendLost = (_) {
      if (!mounted || _peerIsIOS) return;
      setState(() => _wifiConnected = false);
      Future.delayed(const Duration(seconds: 2), () async {
        if (!mounted || _peerIsIOS) return;
        final code = SharedBleState.roomCode ?? ''; final name = SharedBleState.myName ?? 'User'; final id = SharedBleState.pairedDeviceId ?? '';
        await NearbyManager.stopAll();
        if (SharedBleState.roomCode != null) { await NearbyManager.startAdvertising(name, code, id); await NearbyManager.startDiscovery(name, code, id); }
        if (mounted) setState(() {});
      });
    };
    NearbyManager.onPeerData = (data) {
      if (!mounted) return;
      _checkIOS(data.deviceType);
      if (_peerIsIOS) return;
      _wifiConnected = true;
      setState(() {
        final now = DateTime.now();
        if (_lastPeerDataTime != null && _lastPeerLat != null && data.lat != null) {
          final dt = now.difference(_lastPeerDataTime!).inMilliseconds / 1000.0;
          if (dt > 0 && dt < 5) { _friendVelLat = (data.lat! - _lastPeerLat!) / dt; _friendVelLon = (data.lon! - _lastPeerLon!) / dt; }
        }
        _lastPeerDataTime = now; _lastPeerLat = data.lat; _lastPeerLon = data.lon;
        double? eLat = data.lat, eLon = data.lon;
        if (_friendVelLat != null && data.lat != null) {
          final ageSec = (now.millisecondsSinceEpoch - data.timestamp) / 1000.0;
          if (ageSec > 0 && ageSec < 3) { eLat = data.lat! + _friendVelLat! * ageSec; eLon = data.lon! + _friendVelLon! * ageSec; }
        }
        _friendLat = eLat; _friendLon = eLon; _peerRssi = data.rssi; _peerDataTs = data.timestamp;
        final fresh = DateTime.now().millisecondsSinceEpoch - _peerDataTs! < kMaxPacketAgeMs;
        if (fresh && _peerRssi != null && _rawRssi < 0 && _peerRssi! < 0) {
          final w = _fusion.fuse(0.6 * _rawRssi + 0.4 * _peerRssi!);
          _distMeters = _stabilizeDistance(w); _level = PLExt.fromMeters(_distMeters);
        }
      });
    };
  }

  @override
  void dispose() {
    _rssiTimer?.cancel(); _gpsTimer?.cancel();
    _accelSub?.cancel(); _compassSub?.cancel();
    _connSM.dispose(); _pulseCtrl.dispose(); _arrowCtrl.dispose(); _modeSwitchCtrl.dispose();
    super.dispose();
  }

  void _disconnect() async {
    try { await widget.device.disconnect(); } catch (_) {}
    SharedBleState.unpair();
    NearbyManager.stopAll();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Disconnected'), backgroundColor: kSurface,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLost    = _trackingMode == TrackingMode.lost;
    final proxColor = isLost ? kRed : _level.color;
    final modeColor = _trackingMode.color;
    final conf      = _confidence.level;
    final glowAmt   = isLost ? 0.0 : (_connSM.isConnected ? (1.0 - (_distMeters / 30).clamp(0, 1)) * 0.4 : 0.08);

    return Scaffold(
      backgroundColor: kBg,
      body: Stack(children: [
        // Ambient glow bg
        AnimatedContainer(duration: const Duration(milliseconds: 1000),
          decoration: BoxDecoration(gradient: RadialGradient(
            colors: [proxColor.withOpacity(0.05 + glowAmt * 0.04), kBg], radius: 1.0, center: const Alignment(0, -0.3)))),

        SafeArea(child: Column(children: [
          // ── Top bar
          Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 8), child: Row(children: [
            _IconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.pop(context)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.deviceName, style: const TextStyle(color: kText, fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.3)),
              Text(_connSM.statusText, style: TextStyle(color: _connSM.statusColor, fontSize: 11)),
            ])),
            // Disconnect button
            _IconBtn(icon: Icons.link_off_rounded, onTap: _disconnect),
            const SizedBox(width: 8),
            // Mode badge
            _ModeBadge(mode: _trackingMode, anim: _modeSwitchCtrl),
          ])),

          // ── Sub row: conf + wifi + GPS
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Row(children: [
            _MicroBadge(label: 'CONF ${conf.label}', color: conf.color),
            const SizedBox(width: 6),
            if (_wifiConnected) _MicroBadge(label: 'WIFI', color: kTeal),
            if (_gpsActive && !isLost) ...[
              const SizedBox(width: 6),
              _MicroBadge(label: 'GPS ±${_gpsAccuracy.toStringAsFixed(0)}m', color: kBlue),
            ],
            const Spacer(),
            _DirBadge(source: _dirResult.source),
          ])),

          // ── Lost banner
          if (isLost) Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: kRed.withOpacity(0.07), borderRadius: BorderRadius.circular(12), border: Border.all(color: kRed.withOpacity(0.2))),
              child: Row(children: [
                const Icon(Icons.signal_wifi_off_rounded, color: kRed, size: 15),
                const SizedBox(width: 8),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_connSM.statusText, style: const TextStyle(color: kRed, fontSize: 12, fontWeight: FontWeight.w600)),
                  if (_lastSeen.hasData) Text('Last seen: ${DistanceConfig.fmt(_lastSeen.distMeters!)} — ${_lastSeen.ageStr}', style: const TextStyle(color: kMuted, fontSize: 11)),
                ])),
              ])),
          ),

          const Spacer(),

          // ── Distance
          AnimatedSwitcher(duration: const Duration(milliseconds: 500),
            child: Text(
              isLost && _lastSeen.hasData ? '~${DistanceConfig.fmt(_lastSeen.distMeters!)}' : isLost ? '—' : DistanceConfig.fmt(_distMeters),
              key: ValueKey(DistanceConfig.fmt(_distMeters)),
              style: TextStyle(fontSize: 60, fontWeight: FontWeight.w700, color: isLost ? kRed.withOpacity(0.4) : proxColor, letterSpacing: -2),
            )),

          const SizedBox(height: 2),

          Text(_buildHint(isLost, conf),
            style: const TextStyle(color: kMuted, fontSize: 14), textAlign: TextAlign.center),

          const SizedBox(height: 4),

          AnimatedOpacity(duration: const Duration(milliseconds: 400), opacity: _isMoving ? 1.0 : 0.35,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.directions_walk_rounded, color: proxColor, size: 12),
              const SizedBox(width: 4),
              Text(_isMoving ? 'Moving' : 'Still', style: TextStyle(color: proxColor.withOpacity(0.7), fontSize: 11)),
            ])),

          const SizedBox(height: 24),

          // ── Radar + Arrow
          AnimatedBuilder(animation: _pulseScale, builder: (_, __) =>
            Transform(
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.001)
                ..rotateX(_smoothPitch)
                ..rotateY(_smoothRoll),
              alignment: FractionalOffset.center,
              child: Stack(alignment: Alignment.center, children: [
              // Outer pulse ring
              Transform.scale(scale: _pulseScale.value * 1.25, child: Container(
                width: 220, height: 220,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: proxColor.withOpacity(0.06 + glowAmt * 0.06), width: 1)))),
              // Mid ring
              Transform.scale(scale: _pulseScale.value, child: Container(
                width: 170, height: 170,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: proxColor.withOpacity(0.10 + glowAmt * 0.08), width: 1)))),
              // Compass
              CustomPaint(size: const Size(220, 220), painter: _MinimalCompassPainter(color: proxColor, heading: _uiCompassHeading)),
              // Arrow circle
              _ArrowWidget(result: _dirResult, conf: conf, color: proxColor, anim: _arrowCtrl, glow: glowAmt, prox: _level),
            ]))),

          const SizedBox(height: 24),

          // ── Stats strip
          Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Column(children: [
            // Signal bar
            Row(children: [
              Text('Signal', style: const TextStyle(color: kMuted, fontSize: 11)),
              const Spacer(),
              Text('${_fusion.kalmanValue.toStringAsFixed(1)} dBm', style: const TextStyle(color: kMuted, fontSize: 11)),
            ]),
            const SizedBox(height: 4),
            ClipRRect(borderRadius: BorderRadius.circular(4), child: Container(height: 4, color: kBorder,
              child: AnimatedFractionallySizedBox(duration: const Duration(milliseconds: 600),
                widthFactor: ((_fusion.kalmanValue + 40) / 50).clamp(0.0, 1.0),
                child: Container(decoration: BoxDecoration(borderRadius: BorderRadius.circular(4),
                  gradient: LinearGradient(colors: [proxColor.withOpacity(0.7), proxColor])))))),
            const SizedBox(height: 12),
            // Stats row
            Container(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(14), border: Border.all(color: kBorder)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                _Stat(label: 'RAW',  value: '${_rawRssi.toInt()} dBm'),
                _Divider(),
                _Stat(label: 'DIST', value: DistanceConfig.fmt(_distMeters)),
                _Divider(),
                _Stat(label: 'MODE', value: '${_trackingMode.label} · ${_trackingMode.sub}', color: modeColor),
                _Divider(),
                _Stat(label: 'CONF', value: conf.label, color: conf.color),
              ])),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _Dot(color: kGreen,  label: '< 5m'),
              const SizedBox(width: 16),
              _Dot(color: kAmber,  label: '5–20m'),
              const SizedBox(width: 16),
              _Dot(color: kRed,    label: '> 20m'),
            ]),
          ])),

          const Spacer(),

          // ── Debug panel (debug only)
          if (!kReleaseMode) Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10), border: Border.all(color: kBorder)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _dbg('RAW: ${_rawRssi.toStringAsFixed(1)} dBm  KALMAN: ${_fusion.kalmanValue.toStringAsFixed(1)}'),
                  _dbg('MODE: ${_trackingMode.label}  MOVING: ${_isMoving ? "Moving" : "Still"}  CONF: ${conf.label}'),
                  _dbg('GPS: ±${_gpsAccuracy.toStringAsFixed(0)}m  active=$_gpsActive  wifi=$_wifiConnected'),
                  _dbg('DIR: ${_dirResult.source.name}  "${_dirResult.label}"'),
                ])),
            ),
          ),

          if (widget.fromChat) Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: _TapTarget(
              onTap: () => Navigator.pop(context),
              child: Container(height: 44, width: double.infinity, decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(12), border: Border.all(color: kBorder)),
                child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.chat_bubble_outline_rounded, color: kAccent, size: 14),
                  SizedBox(width: 7),
                  Text('Back to Chat', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: kAccent)),
                ])),
            ),
          ) else const SizedBox(height: 16),
        ])),
      ]),
    );
  }

  Widget _dbg(String t) => Text(t, style: const TextStyle(fontSize: 10, color: Colors.white38, fontFamily: 'monospace', height: 1.5));

  String _buildHint(bool isLost, ConfidenceLevel conf) {
    if (_friendLat == null && !_connSM.isConnected) return 'Waiting for signal...';
    if (isLost) return _lastSeen.hasData ? 'Last: ${_lastSeen.ageStr}' : 'Signal lost — move closer';
    if (_distMeters < 1.5) return 'Right next to each other!';
    if (_dirResult.source == DirectionSource.gps) return _dirResult.label;
    if (!_isMoving) return 'Walk to improve accuracy';
    return _dirResult.label;
  }
}

// ══════════════════════════════════════════
// DIRECTION ARROW WIDGET — Premium
// ══════════════════════════════════════════
class _ArrowWidget extends StatelessWidget {
  final DirectionResult result;
  final ConfidenceLevel conf;
  final Color color;
  final AnimationController anim;
  final double glow;
  final ProximityLevel prox;

  const _ArrowWidget({required this.result, required this.conf, required this.color, required this.anim, required this.glow, required this.prox});

  @override
  Widget build(BuildContext context) {
    final showArrow = result.arrowAngle != null;
    final dimmed    = result.source == DirectionSource.lastKnown;
    final isNear    = prox == ProximityLevel.near;

    return AnimatedContainer(duration: const Duration(milliseconds: 500),
      width: 110, height: 110,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withOpacity(0.07),
        border: Border.all(color: color.withOpacity(dimmed ? 0.2 : 0.4), width: 1.5),
        boxShadow: [BoxShadow(color: color.withOpacity(isNear ? 0.3 + glow * 0.15 : 0.08), blurRadius: isNear ? 32 + glow * 16 : 10, spreadRadius: isNear ? 4 : 0)],
      ),
      child: Center(child: showArrow
          ? AnimatedRotation(
              turns: result.arrowAngle! / (2 * math.pi),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeInOutSine,
              child: AnimatedBuilder(animation: anim, builder: (_, __) =>
                Transform.translate(offset: Offset(0, -anim.value * 3),
                  child: Icon(Icons.navigation_rounded,
                    color: dimmed ? color.withOpacity(0.4) : color, size: 44))),
            )
          : Icon(conf == ConfidenceLevel.low ? Icons.directions_walk_rounded : Icons.search_rounded,
              color: color.withOpacity(0.4), size: 32)),
    );
  }
}

// ══════════════════════════════════════════
// MINIMAL COMPASS PAINTER
// ══════════════════════════════════════════
class _MinimalCompassPainter extends CustomPainter {
  final Color color; final double heading;
  const _MinimalCompassPainter({required this.color, required this.heading});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2, cy = size.height / 2, r = size.width / 2 - 6;
    final p  = Paint()..style = PaintingStyle.stroke;
    p.color      = color.withOpacity(0.08);
    p.strokeWidth = 1;
    canvas.drawCircle(Offset(cx, cy), r, p);

    for (int i = 0; i < 72; i++) {
      final angle  = (i * 5 - heading) * math.pi / 180 - math.pi / 2;
      final isCard = i % 18 == 0;
      final isMaj  = i % 6 == 0;
      final len    = isCard ? 10.0 : isMaj ? 5.0 : 3.0;
      canvas.drawLine(
        Offset(cx + r * math.cos(angle), cy + r * math.sin(angle)),
        Offset(cx + (r - len) * math.cos(angle), cy + (r - len) * math.sin(angle)),
        p..color = color.withOpacity(isCard ? 0.5 : 0.12)..strokeWidth = isCard ? 1.5 : 0.5);
    }

    // N label
    final na = (-heading) * math.pi / 180 - math.pi / 2;
    final tp = TextPainter(text: TextSpan(text: 'N', style: TextStyle(color: color.withOpacity(0.65), fontSize: 9, fontWeight: FontWeight.w700)), textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, Offset(cx + (r - 18) * math.cos(na) - tp.width / 2, cy + (r - 18) * math.sin(na) - tp.height / 2));
  }

  @override bool shouldRepaint(_MinimalCompassPainter o) => o.heading != heading || o.color != color;
}

// ══════════════════════════════════════════
// SWEEP ARC PAINTER (join screen scanning)
// ══════════════════════════════════════════
class _SweepArcPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2), r = size.width / 2;
    canvas.drawCircle(c, r, Paint()
      ..shader = SweepGradient(colors: [Colors.transparent, kAccent.withOpacity(0.5), Colors.transparent], stops: const [0.0, 0.7, 1.0])
        .createShader(Rect.fromCircle(center: c, radius: r))
      ..style = PaintingStyle.fill);
    canvas.drawCircle(c, r, Paint()..style = PaintingStyle.stroke..color = kAccent.withOpacity(0.2)..strokeWidth = 1);
  }

  @override bool shouldRepaint(_) => false;
}

// ══════════════════════════════════════════
// CHAT SCREEN — Premium redesign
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
    _roomDoc.set({'createdAt': FieldValue.serverTimestamp()}, SetOptions(merge: true)).catchError((e) {
      debugPrint('[FMF] Firestore write error: $e');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Connection error — check internet or room code'),
        backgroundColor: kSurface, behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
    });
    _compassSub = FlutterCompass.events?.listen((e) { if (e.heading != null && mounted) setState(() => _compassHeading = _compassFilter.update(e.heading!)); });
    _friendLocSub = _roomDoc.collection('locations').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        if (doc.id != widget.displayName) { final d = doc.data(); if (mounted) setState(() { _friendLat = d['lat']?.toDouble(); _friendLon = d['lon']?.toDouble(); _friendName = doc.id; }); }
      }
    }, onError: (e) {
      debugPrint('[FMF] Firestore location listen error: $e');
    });
  }

  Future<void> _shareLocation() async {
    final ok = await PermHelper.location(context); if (!ok || !mounted) return;
    final on = await Geolocator.isLocationServiceEnabled();
    if (!on && mounted) { showDialog(context: context, builder: (_) => _PermDialog(title: 'GPS is off', msg: 'Enable GPS in Settings.', icon: Icons.gps_off_rounded, color: kAmber, action: 'Open Settings', onAction: Geolocator.openLocationSettings)); return; }
    final pos = await LocationService.get(); if (pos == null) return;
    setState(() { _myPos = pos; _sharingLocation = true; });
    await _updateLoc(pos);
    await _msgs.add({'type': 'location', 'text': 'Shared location', 'sender': widget.displayName, 'role': widget.role, 'lat': pos.latitude, 'lon': pos.longitude, 'time': _now(), 'timestamp': FieldValue.serverTimestamp()});
    _locationTimer = Timer.periodic(const Duration(seconds: 3), (_) async { try { final p = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high); if (mounted) { setState(() => _myPos = p); await _updateLoc(p); } } catch (_) {} });
  }

  void _stopLocation() { _locationTimer?.cancel(); setState(() => _sharingLocation = false); _roomDoc.collection('locations').doc(widget.displayName).delete(); }
  Future<void> _updateLoc(Position p) => _roomDoc.collection('locations').doc(widget.displayName).set({'lat': p.latitude, 'lon': p.longitude, 'heading': _compassHeading, 'updatedAt': FieldValue.serverTimestamp()});

  void _openFindFriend() {
    debugPrint('[FMF] Find tapped');
    final device     = SharedBleState.pairedDevice;
    final deviceName = SharedBleState.pairedDeviceName ?? 'Friend';
    if (device == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('No device paired — go to Join and tap a nearby device first'),
        backgroundColor: kSurface,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        action: SnackBarAction(label: 'OK', textColor: kAccent, onPressed: () {}),
      ));
      return;
    }
    Navigator.push(context, _fadeRoute(RadarScreen(device: device, deviceName: deviceName, fromChat: true)));
  }

  String _now() { final t = DateTime.now(); return '${t.hour.toString().padLeft(2,'0')}:${t.minute.toString().padLeft(2,'0')}'; }

  Future<void> _send() async {
    final text = _msgCtrl.text.trim(); if (text.isEmpty) return; _msgCtrl.clear();
    final local = {'type': 'text', 'text': text, 'sender': widget.displayName, 'role': widget.role, 'time': _now(), 'pending': true};
    setState(() => _localMsgs.add(local)); _scrollToBottom();
    await _msgs.add({'type': 'text', 'text': text, 'sender': widget.displayName, 'role': widget.role, 'time': _now(), 'timestamp': FieldValue.serverTimestamp()});
    if (mounted) setState(() => _localMsgs.remove(local));
  }

  void _scrollToBottom() => Future.delayed(const Duration(milliseconds: 100), () { if (_scrollCtrl.hasClients) _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent, duration: const Duration(milliseconds: 300), curve: Curves.easeOut); });
  void _openMaps(double lat, double lon) async { final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lon'); if (await canLaunchUrl(url)) launchUrl(url, mode: LaunchMode.externalApplication); }

  String? get _friendDist { if (_myPos == null || _friendLat == null) return null; return DirectionEngine.fmtDist(DirectionEngine.distBetween(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!)); }
  String? get _friendDir { if (_myPos == null || _friendLat == null) return null; final b = DirectionEngine._bearing(_myPos!.latitude, _myPos!.longitude, _friendLat!, _friendLon!); double d = b - _compassHeading; while (d > 180) d -= 360; while (d < -180) d += 360; if (d.abs() <= 22.5) return '↑'; if (d > 22.5 && d <= 67.5) return '↗'; if (d > 67.5 && d <= 112.5) return '→'; if (d.abs() > 157.5) return '↓'; if (d < -22.5 && d >= -67.5) return '↖'; if (d < -67.5 && d >= -112.5) return '←'; return d > 0 ? '↘' : '↙'; }

  @override void dispose() { _msgCtrl.dispose(); _scrollCtrl.dispose(); _compassSub?.cancel(); _locationTimer?.cancel(); _friendLocSub?.cancel(); if (_sharingLocation) _stopLocation(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: SafeArea(child: Column(children: [
      // Top bar
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), child: Row(children: [
        _IconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.pushNamedAndRemoveUntil(context, '/', (r) => false)),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.displayName, style: const TextStyle(color: kText, fontSize: 16, fontWeight: FontWeight.w600, letterSpacing: -0.3)),
          Text(widget.roomCode, style: const TextStyle(color: kMuted, fontSize: 11, letterSpacing: 0.5)),
        ])),
        // Find button
        Builder(builder: (ctx) {
          final has = SharedBleState.hasPairedDevice;
          return _TapTarget(onTap: _openFindFriend, child: AnimatedContainer(duration: const Duration(milliseconds: 300),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(color: has ? kTeal.withOpacity(0.1) : kSurface, borderRadius: BorderRadius.circular(10), border: Border.all(color: has ? kTeal.withOpacity(0.25) : kBorder)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.radar_rounded, color: has ? kTeal : kMuted, size: 14),
              const SizedBox(width: 5),
              Text('Find', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: has ? kTeal : kMuted)),
            ])));
        }),
        const SizedBox(width: 8),
        _StatusPill(label: widget.role == 'host' ? 'Host' : 'Guest', active: true),
      ])),

      Container(height: 1, color: kBorder),

      // Paired banner
      if (SharedBleState.hasPairedDevice) GestureDetector(
        onTap: () async {
          final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
            backgroundColor: kSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Disconnect?', style: TextStyle(color: kText, fontSize: 18)),
            content: Text('Disconnect from ${SharedBleState.pairedDeviceName}?', style: const TextStyle(color: kMuted, fontSize: 14)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel', style: TextStyle(color: kMuted))),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Disconnect', style: TextStyle(color: kRed))),
            ],
          ));
          if (confirmed == true) {
            try { await SharedBleState.pairedDevice?.disconnect(); } catch (_) {}
            SharedBleState.unpair();
            if (mounted) setState(() {});
          }
        },
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(color: kGreen.withOpacity(0.05), borderRadius: BorderRadius.circular(10), border: Border.all(color: kGreen.withOpacity(0.15))),
          child: Row(children: [
            const Icon(Icons.bluetooth_connected_rounded, color: kGreen, size: 12),
            const SizedBox(width: 7),
            Expanded(child: Text('${SharedBleState.pairedDeviceName} — tap Find for radar', style: const TextStyle(fontSize: 11, color: kMuted))),
            const Icon(Icons.close_rounded, color: kMuted, size: 14),
          ]),
        ),
      ),

      // Friend location banner
      if (_friendLat != null && _myPos != null) GestureDetector(
        onTap: () => _openMaps(_friendLat!, _friendLon!),
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: kGreen.withOpacity(0.05), borderRadius: BorderRadius.circular(10), border: Border.all(color: kGreen.withOpacity(0.2))),
          child: Row(children: [
            const Icon(Icons.location_on_rounded, color: kGreen, size: 13),
            const SizedBox(width: 7),
            Expanded(child: Text('${_friendDir ?? ''} ${_friendDist ?? ''} — ${_friendName ?? 'Friend'} is sharing location', style: const TextStyle(color: kGreen, fontSize: 11, fontWeight: FontWeight.w500))),
            const Icon(Icons.open_in_new_rounded, color: kMuted, size: 12),
          ])),
      ),

      // Messages
      Expanded(child: StreamBuilder<QuerySnapshot>(stream: _msgStream, builder: (ctx, snap) {
        if (snap.hasError) return Center(child: Padding(padding: const EdgeInsets.all(32), child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.cloud_off_rounded, color: kMuted, size: 40),
          const SizedBox(height: 12),
          const Text('Could not load chat', style: TextStyle(color: kText, fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Check your internet connection\nor try a different room code.', textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 13, height: 1.5)),
        ])));
        if (_firstLoad && !snap.hasData) return const Center(child: CircularProgressIndicator(color: kAccent, strokeWidth: 2));
        if (snap.hasData) _firstLoad = false;
        final docs = snap.data?.docs ?? [];
        if (docs.isEmpty && _localMsgs.isEmpty) return Center(child: Text('Say hello!', style: const TextStyle(color: kMuted, fontSize: 14)));
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        return ListView(controller: _scrollCtrl, padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), children: [
          ...docs.map((doc) { final d = doc.data() as Map<String, dynamic>; final mine = d['sender'] == widget.displayName && d['role'] == widget.role; if ((d['type'] ?? 'text') == 'location') return _LocBubble(sender: d['sender'] ?? '', time: d['time'] ?? '', lat: (d['lat'] ?? 0).toDouble(), lon: (d['lon'] ?? 0).toDouble(), isMine: mine, onTap: () => _openMaps((d['lat'] ?? 0).toDouble(), (d['lon'] ?? 0).toDouble())); return _MsgBubble(text: d['text'] ?? '', sender: d['sender'] ?? '', time: d['time'] ?? '', isMine: mine); }),
          ..._localMsgs.map((m) => _MsgBubble(text: m['text'], sender: m['sender'], time: m['time'], isMine: true, pending: true)),
        ]);
      })),

      // Input bar
      Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        decoration: BoxDecoration(color: kBg, border: Border(top: BorderSide(color: kBorder))),
        child: Row(children: [
          // Location toggle
          _TapTarget(onTap: _sharingLocation ? _stopLocation : _shareLocation, child: AnimatedContainer(duration: const Duration(milliseconds: 300),
            width: 40, height: 40,
            decoration: BoxDecoration(color: _sharingLocation ? kGreen.withOpacity(0.12) : kSurface, borderRadius: BorderRadius.circular(12), border: Border.all(color: _sharingLocation ? kGreen.withOpacity(0.3) : kBorder)),
            child: Icon(_sharingLocation ? Icons.location_on_rounded : Icons.location_off_rounded, color: _sharingLocation ? kGreen : kMuted, size: 17))),
          const SizedBox(width: 8),
          Expanded(child: Container(
            decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(20), border: Border.all(color: kBorder)),
            child: TextField(controller: _msgCtrl, style: const TextStyle(color: kText, fontSize: 15),
              decoration: InputDecoration(hintText: 'Message...', hintStyle: const TextStyle(color: kMuted, fontSize: 15), border: InputBorder.none, contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
              onSubmitted: (_) => _send()),
          )),
          const SizedBox(width: 8),
          _TapTarget(onTap: _send, child: Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: kAccent, borderRadius: BorderRadius.circular(12), boxShadow: [BoxShadow(color: kAccent.withOpacity(0.3), blurRadius: 8, offset: const Offset(0, 3))]),
            child: const Icon(Icons.send_rounded, color: Colors.white, size: 17))),
        ]),
      ),
    ])),
  );
}

// ══════════════════════════════════════════
// MESSAGE BUBBLES — Premium
// ══════════════════════════════════════════
class _MsgBubble extends StatelessWidget {
  final String text, sender, time; final bool isMine; final bool pending;
  const _MsgBubble({required this.text, required this.sender, required this.time, required this.isMine, this.pending = false});

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Row(
    mainAxisAlignment: isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      if (!isMine) ...[_Avatar(isMine: false), const SizedBox(width: 8)],
      Column(crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
        if (!isMine) Padding(padding: const EdgeInsets.only(bottom: 3, left: 4), child: Text(sender, style: const TextStyle(fontSize: 10, color: kMuted, fontWeight: FontWeight.w500))),
        Opacity(opacity: pending ? 0.55 : 1.0, child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.66),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isMine ? kAccent : kSurface,
            borderRadius: BorderRadius.only(topLeft: const Radius.circular(16), topRight: const Radius.circular(16), bottomLeft: isMine ? const Radius.circular(16) : const Radius.circular(4), bottomRight: isMine ? const Radius.circular(4) : const Radius.circular(16)),
            border: isMine ? null : Border.all(color: kBorder),
            boxShadow: isMine ? [BoxShadow(color: kAccent.withOpacity(0.18), blurRadius: 8, offset: const Offset(0, 2))] : null,
          ),
          child: Text(text, style: TextStyle(fontSize: 15, height: 1.4, color: isMine ? Colors.white : kText)),
        )),
        const SizedBox(height: 2),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text(time, style: const TextStyle(fontSize: 9, color: kMuted)),
          if (pending) ...[const SizedBox(width: 3), const Icon(Icons.schedule_rounded, size: 8, color: kMuted)],
          if (!pending && isMine) ...[const SizedBox(width: 3), Icon(Icons.done_rounded, size: 8, color: kGreen.withOpacity(0.6))],
        ]),
      ]),
      if (isMine) ...[const SizedBox(width: 8), _Avatar(isMine: true)],
    ]));
}

class _LocBubble extends StatelessWidget {
  final String sender, time; final double lat, lon; final bool isMine; final VoidCallback onTap;
  const _LocBubble({required this.sender, required this.time, required this.lat, required this.lon, required this.isMine, required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Row(
    mainAxisAlignment: isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      if (!isMine) ...[_Avatar(isMine: false), const SizedBox(width: 8)],
      Column(crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
        if (!isMine) Padding(padding: const EdgeInsets.only(bottom: 3, left: 4), child: Text(sender, style: const TextStyle(fontSize: 10, color: kMuted))),
        GestureDetector(onTap: onTap, child: Container(width: 200, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: isMine ? kAccent : kSurface, borderRadius: BorderRadius.circular(14), border: isMine ? null : Border.all(color: kBorder)),
          child: Row(children: [
            Container(width: 36, height: 36, decoration: BoxDecoration(color: kGreen.withOpacity(0.15), borderRadius: BorderRadius.circular(10)), child: const Icon(Icons.location_on_rounded, color: kGreen, size: 18)),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(isMine ? 'My Location' : '$sender\'s Location', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kText)),
              const Text('Tap to open Maps', style: TextStyle(fontSize: 10, color: kMuted)),
            ])),
          ]))),
        const SizedBox(height: 2),
        Text(time, style: const TextStyle(fontSize: 9, color: kMuted)),
      ]),
      if (isMine) ...[const SizedBox(width: 8), _Avatar(isMine: true)],
    ]));
}

class _Avatar extends StatelessWidget {
  final bool isMine;
  const _Avatar({required this.isMine});
  @override Widget build(BuildContext context) => Container(
    width: 26, height: 26,
    decoration: BoxDecoration(shape: BoxShape.circle, color: (isMine ? kAccent : kTeal).withOpacity(0.15)),
    child: Icon(Icons.person_rounded, color: isMine ? kAccent : kTeal, size: 13));
}

BorderRadius _bubbleRadius(bool isMine) => BorderRadius.only(
  topLeft: const Radius.circular(16), topRight: const Radius.circular(16),
  bottomLeft: isMine ? const Radius.circular(16) : const Radius.circular(4),
  bottomRight: isMine ? const Radius.circular(4) : const Radius.circular(16));

// ══════════════════════════════════════════
// SHARED UI COMPONENTS — Premium
// ══════════════════════════════════════════

class _ActionButton extends StatefulWidget {
  final String label, sublabel; final IconData icon; final bool isPrimary; final VoidCallback onTap;
  const _ActionButton({required this.label, required this.sublabel, required this.icon, required this.isPrimary, required this.onTap});
  @override State<_ActionButton> createState() => _ActionButtonState();
}
class _ActionButtonState extends State<_ActionButton> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 80), lowerBound: 0.95, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTapDown: (_) => _p.reverse(),
    onTapUp: (_) { _p.forward(); widget.onTap(); },
    onTapCancel: () => _p.forward(),
    child: ScaleTransition(scale: _p, child: Container(
      width: double.infinity, height: 68,
      decoration: BoxDecoration(
        color: widget.isPrimary ? kAccent : kSurface,
        borderRadius: BorderRadius.circular(16),
        border: widget.isPrimary ? null : Border.all(color: kBorder),
        boxShadow: widget.isPrimary ? [BoxShadow(color: kAccent.withOpacity(0.22), blurRadius: 20, offset: const Offset(0, 6))] : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(children: [
        Container(width: 38, height: 38, decoration: BoxDecoration(color: widget.isPrimary ? Colors.white.withOpacity(0.15) : kBorder, borderRadius: BorderRadius.circular(10)),
          child: Icon(widget.icon, color: widget.isPrimary ? Colors.white : kMuted, size: 18)),
        const SizedBox(width: 14),
        Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: widget.isPrimary ? Colors.white : kText, letterSpacing: -0.2)),
          Text(widget.sublabel, style: TextStyle(fontSize: 11, color: widget.isPrimary ? Colors.white.withOpacity(0.65) : kMuted)),
        ])),
        Icon(Icons.arrow_forward_ios_rounded, color: widget.isPrimary ? Colors.white.withOpacity(0.5) : kMuted.withOpacity(0.4), size: 13),
      ])),
    ),
  );
}

class _PremiumField extends StatelessWidget {
  final TextEditingController controller;
  final String hint; final IconData icon;
  final bool isCode; final bool hasError;
  final ValueChanged<String>? onChanged;
  const _PremiumField({required this.controller, required this.hint, required this.icon, this.isCode = false, this.hasError = false, this.onChanged});

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(14), border: Border.all(color: hasError ? kRed.withOpacity(0.4) : kBorder)),
    child: TextField(
      controller: controller,
      textCapitalization: isCode ? TextCapitalization.characters : TextCapitalization.none,
      style: TextStyle(color: kText, fontSize: isCode ? 20 : 15, fontWeight: isCode ? FontWeight.w700 : FontWeight.w400, letterSpacing: isCode ? 3 : 0),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: kMuted.withOpacity(0.4), fontSize: isCode ? 20 : 15, letterSpacing: isCode ? 3 : 0),
        border: InputBorder.none,
        prefixIcon: Icon(icon, color: kMuted.withOpacity(0.4), size: 18),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      onChanged: onChanged,
    ),
  );
}

class _IconBtn extends StatefulWidget {
  final IconData icon; final VoidCallback onTap;
  const _IconBtn({required this.icon, required this.onTap});
  @override State<_IconBtn> createState() => _IconBtnState();
}
class _IconBtnState extends State<_IconBtn> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 80), lowerBound: 0.95, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: (_) => _p.reverse(),
    onTapUp: (_) { _p.forward(); widget.onTap(); },
    onTapCancel: () => _p.forward(),
    child: ScaleTransition(scale: _p, child: Padding(
      padding: const EdgeInsets.all(4),
      child: Container(
        width: 44, height: 44,
        decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(12), border: Border.all(color: kBorder)),
        child: Icon(widget.icon, color: kMuted, size: 18)))));
}

class _TapTarget extends StatefulWidget {
  final Widget child; final VoidCallback? onTap;
  const _TapTarget({required this.child, this.onTap});
  @override State<_TapTarget> createState() => _TapTargetState();
}
class _TapTargetState extends State<_TapTarget> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 80), lowerBound: 0.95, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => GestureDetector(
    onTapDown: widget.onTap != null ? (_) => _p.reverse() : null,
    onTapUp: widget.onTap != null ? (_) { _p.forward(); widget.onTap!(); } : null,
    onTapCancel: () => _p.forward(),
    child: ScaleTransition(scale: _p, child: widget.child));
}

class _StatusPill extends StatelessWidget {
  final String label; final bool active;
  const _StatusPill({required this.label, required this.active});
  @override Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(color: active ? kGreen.withOpacity(0.1) : kSurface, borderRadius: BorderRadius.circular(20), border: Border.all(color: active ? kGreen.withOpacity(0.25) : kBorder)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle, color: active ? kGreen : kMuted)),
      const SizedBox(width: 6),
      Text(label, style: TextStyle(color: active ? kGreen : kMuted, fontSize: 11, fontWeight: FontWeight.w500)),
    ]));
}

class _ModeBadge extends StatelessWidget {
  final TrackingMode mode; final AnimationController anim;
  const _ModeBadge({required this.mode, required this.anim});
  @override Widget build(BuildContext context) => AnimatedBuilder(animation: anim, builder: (_, __) {
    final pulse = math.sin(anim.value * math.pi) * 3;
    return AnimatedContainer(duration: const Duration(milliseconds: 400),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: mode.color.withOpacity(0.1), borderRadius: BorderRadius.circular(20), border: Border.all(color: mode.color.withOpacity(0.3)), boxShadow: [BoxShadow(color: mode.color.withOpacity(0.12 + pulse * 0.01), blurRadius: 6 + pulse)]),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        AnimatedSwitcher(duration: const Duration(milliseconds: 300), child: Icon(mode.icon, color: mode.color, size: 11, key: ValueKey(mode))),
        const SizedBox(width: 5),
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          AnimatedSwitcher(duration: const Duration(milliseconds: 300), child: Text(mode.label, key: ValueKey(mode.label), style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: mode.color, letterSpacing: 0.3))),
          Text(mode.sub, style: TextStyle(fontSize: 7.5, color: mode.color.withOpacity(0.65))),
        ]),
      ]));
  });
}

class _MicroBadge extends StatelessWidget {
  final String label; final Color color;
  const _MicroBadge({required this.label, required this.color});
  @override Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: color.withOpacity(0.08), borderRadius: BorderRadius.circular(6), border: Border.all(color: color.withOpacity(0.2))),
    child: Text(label, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w600, color: color)));
}

class _DirBadge extends StatelessWidget {
  final DirectionSource source;
  const _DirBadge({required this.source});
  @override Widget build(BuildContext context) {
    if (source == DirectionSource.unknown) return const SizedBox.shrink();
    final (label, color) = switch (source) {
      DirectionSource.gps       => ('GPS', kBlue),
      DirectionSource.bleTrend  => ('BLE', kGreen),
      DirectionSource.lastKnown => ('LAST', kAmber),
      _                         => ('', kMuted),
    };
    return Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: color.withOpacity(0.08), borderRadius: BorderRadius.circular(6), border: Border.all(color: color.withOpacity(0.2))),
      child: Text(label, style: TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: color)));
  }
}

class _InfoStrip extends StatelessWidget {
  final IconData icon; final Color color; final String text;
  const _InfoStrip({required this.icon, required this.color, required this.text});
  @override Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9), decoration: BoxDecoration(color: color.withOpacity(0.05), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withOpacity(0.18))),
    child: Row(children: [Icon(icon, color: color, size: 13), const SizedBox(width: 8), Expanded(child: Text(text, style: const TextStyle(fontSize: 11, color: kMuted)))]));
}

class _PairedBanner extends StatelessWidget {
  const _PairedBanner();
  @override Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), decoration: BoxDecoration(color: kGreen.withOpacity(0.06), borderRadius: BorderRadius.circular(12), border: Border.all(color: kGreen.withOpacity(0.2))),
    child: Row(children: [
      const Icon(Icons.bluetooth_connected_rounded, color: kGreen, size: 14),
      const SizedBox(width: 8),
      Expanded(child: Text('Paired: ${SharedBleState.pairedDeviceName}', style: const TextStyle(fontSize: 12, color: kGreen, fontWeight: FontWeight.w500))),
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          try { await SharedBleState.pairedDevice?.disconnect(); } catch (_) {}
          SharedBleState.unpair();
          if (context.mounted) {
            (context as Element).markNeedsBuild();
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: const Text('Disconnected'), backgroundColor: kSurface,
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ));
          }
        },
        child: const Padding(
          padding: EdgeInsets.all(8),
          child: Icon(Icons.close_rounded, color: kMuted, size: 16),
        ),
      ),
    ]));
}

class _DeviceTile extends StatefulWidget {
  final String name; final int rssi; final bool isPaired; final VoidCallback onTap; final VoidCallback? onLongPress;
  const _DeviceTile({required this.name, required this.rssi, required this.isPaired, required this.onTap, this.onLongPress});
  @override State<_DeviceTile> createState() => _DeviceTileState();
}
class _DeviceTileState extends State<_DeviceTile> with SingleTickerProviderStateMixin {
  late AnimationController _p;
  @override void initState() { super.initState(); _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 80), lowerBound: 0.95, upperBound: 1.0, value: 1.0); }
  @override void dispose() { _p.dispose(); super.dispose(); }
  String get _sig { if (widget.rssi >= -60) return 'Strong'; if (widget.rssi >= -75) return 'Medium'; return 'Weak'; }
  Color  get _col { if (widget.rssi >= -60) return kGreen; if (widget.rssi >= -75) return kAmber; return kRed; }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTapDown: (_) => _p.reverse(),
    onTapUp: (_) { _p.forward(); widget.onTap(); },
    onTapCancel: () => _p.forward(),
    onLongPress: widget.onLongPress,
    child: ScaleTransition(scale: _p, child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(color: widget.isPaired ? kGreen.withOpacity(0.05) : kSurface, borderRadius: BorderRadius.circular(14), border: Border.all(color: widget.isPaired ? kGreen.withOpacity(0.2) : kBorder)),
      child: Row(children: [
        Container(width: 38, height: 38, decoration: BoxDecoration(color: kAccent.withOpacity(0.08), borderRadius: BorderRadius.circular(10)), child: Icon(Icons.phone_android_rounded, color: kAccent, size: 18)),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(widget.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kText)),
            if (widget.isPaired) ...[const SizedBox(width: 5), const Icon(Icons.link_rounded, color: kGreen, size: 12)],
          ]),
          Text('${widget.rssi} dBm', style: const TextStyle(fontSize: 11, color: kMuted)),
        ])),
        Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: _col.withOpacity(0.1), borderRadius: BorderRadius.circular(20)),
          child: Text(_sig, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: _col))),
        const SizedBox(width: 6),
        const Icon(Icons.radar_rounded, color: kMuted, size: 14),
      ]))));
}

class _EmptyState extends StatelessWidget {
  final bool isScanning;
  const _EmptyState({required this.isScanning});
  @override Widget build(BuildContext context) => Container(width: double.infinity, padding: const EdgeInsets.symmetric(vertical: 32), decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(14), border: Border.all(color: kBorder)),
    child: Column(children: [
      Icon(isScanning ? Icons.bluetooth_searching_rounded : Icons.devices_rounded, color: kMuted.withOpacity(0.25), size: 28),
      const SizedBox(height: 8),
      Text(isScanning ? 'Searching nearby...' : 'No devices found', style: const TextStyle(fontSize: 13, color: kMuted)),
    ]));
}

class _Stat extends StatelessWidget {
  final String label, value; final Color? color;
  const _Stat({required this.label, required this.value, this.color});
  @override Widget build(BuildContext context) => Column(children: [
    Text(label, style: const TextStyle(fontSize: 8, color: kMuted, fontWeight: FontWeight.w600, letterSpacing: 0.5)),
    const SizedBox(height: 4),
    Text(value, style: TextStyle(fontSize: 12, color: color ?? kText, fontWeight: FontWeight.w600)),
  ]);
}

class _Divider extends StatelessWidget {
  @override Widget build(BuildContext context) => Container(width: 1, height: 20, color: kBorder);
}

class _Dot extends StatelessWidget {
  final Color color; final String label;
  const _Dot({required this.color, required this.label});
  @override Widget build(BuildContext context) => Row(children: [
    Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
    const SizedBox(width: 4),
    Text(label, style: const TextStyle(fontSize: 10, color: kMuted)),
  ]);
}

SnackBar _toast(String msg) => SnackBar(content: Text(msg), backgroundColor: kSurface, behavior: SnackBarBehavior.floating, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: kBorder)));
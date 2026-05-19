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

// Unified UI imports
import 'ui/screens/splash_screen.dart' as unified;
import 'ui/screens/home_screen.dart' as unified;
import 'ui/screens/host_screen.dart' as unified;
import 'ui/screens/join_screen.dart' as unified;
import 'ui/screens/chat_screen.dart' as unified;
import 'ui/screens/radar_screen.dart' as unified;
import 'ui/screens/bento_dashboard.dart' as unified;
import 'core/theme/app_theme.dart';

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
    theme: buildV13Theme(),
    initialRoute: '/',
    routes: {
      '/': (_) => const unified.SplashScreen(),
      '/home': (_) => const unified.HomeScreen(),
      '/host': (_) => const unified.HostScreen(),
      '/join': (_) => const unified.JoinScreen(),
    },
    onGenerateRoute: (s) {
      if (s.name == '/chat') { final a = s.arguments as Map<String, String>; return _fadeRoute(unified.ChatScreen(roomCode: a['roomCode']!, role: a['role']!, displayName: a['displayName'] ?? 'Me')); }
      if (s.name == '/radar') { return _fadeRoute(const unified.RadarScreen()); }
      if (s.name == '/dashboard') { return _fadeRoute(const unified.BentoDashboard()); }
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


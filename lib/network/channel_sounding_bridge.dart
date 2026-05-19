// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V12 — BT 6.0 Channel Sounding Dart Bridge                           ║
// ║  MethodChannel/EventChannel for ChannelSoundingManager.kt            ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'package:flutter/services.dart';

/// Dart bridge to BT 6.0 Channel Sounding.
/// Returns isSupported=false on current hardware (Android 16 + BT 6.0 required).
/// Graceful degradation: engine falls back to Coded PHY RSSI / UWB automatically.
class ChannelSoundingBridge {
  static const _method = MethodChannel('com.findmyfriend.v12/channel_sounding');
  static const _events = EventChannel('com.findmyfriend.v12/channel_sounding_events');

  bool _supported = false;
  bool get isSupported => _supported;
  StreamSubscription? _eventSub;
  final _rangingController = StreamController<CsRangingResult>.broadcast();
  Stream<CsRangingResult> get rangingStream => _rangingController.stream;

  Future<bool> initialize() async {
    try {
      final result = await _method.invokeMethod<Map>('initialize');
      _supported = result?['supported'] == true;
      if (_supported) {
        _eventSub = _events.receiveBroadcastStream().listen((event) {
          if (event is Map && event['type'] == 'rangingResult') {
            _rangingController.add(CsRangingResult(
              distanceM: (event['distance'] as num?)?.toDouble() ?? 0,
              accuracyM: (event['accuracy'] as num?)?.toDouble() ?? 1.0,
              timestampMs: event['timestampMs'] as int? ?? DateTime.now().millisecondsSinceEpoch,
            ));
          }
        });
      }
      return _supported;
    } catch (_) { return false; }
  }

  Future<void> startRanging(String peerAddress) async {
    if (!_supported) return;
    await _method.invokeMethod('startRanging', {'peerAddress': peerAddress});
  }

  Future<void> stopRanging() async => _method.invokeMethod('stopRanging');

  void dispose() {
    _eventSub?.cancel();
    _rangingController.close();
  }
}

class CsRangingResult {
  final double distanceM;
  final double accuracyM;
  final int timestampMs;
  const CsRangingResult({required this.distanceM, required this.accuracyM, required this.timestampMs});
}

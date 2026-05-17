// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V12 — BLE Coded PHY Dart Bridge                                     ║
// ║  MethodChannel/EventChannel for CodedPhyManager.kt                   ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// Dart bridge to the native BLE Coded PHY manager.
///
/// Coded PHY S=8: 125 kbps, ~400m range (vs ~100m for 1M PHY).
/// Graceful fallback to PHY_LE_1M if Coded PHY unsupported.
class CodedPhyBridge {
  static const _method = MethodChannel('com.findmyfriend.v12/coded_phy');
  static const _events = EventChannel('com.findmyfriend.v12/coded_phy_events');

  bool _supported = false;
  bool get isSupported => _supported;

  StreamSubscription? _eventSub;
  final _dataController = StreamController<Uint8List>.broadcast();
  final _connectionController = StreamController<CodedPhyEvent>.broadcast();

  Stream<Uint8List> get dataStream => _dataController.stream;
  Stream<CodedPhyEvent> get connectionEvents => _connectionController.stream;

  Future<bool> initialize() async {
    try {
      final result = await _method.invokeMethod<Map>('initialize');
      _supported = result?['supported'] == true;

      _eventSub = _events.receiveBroadcastStream().listen((event) {
        if (event is Map) {
          final type = event['type'] as String?;
          switch (type) {
            case 'dataReceived':
              final data = (event['data'] as List?)?.cast<int>();
              if (data != null) _dataController.add(Uint8List.fromList(data));
            case 'connected':
              _connectionController.add(CodedPhyEvent.connected(event['address'] as String? ?? ''));
            case 'disconnected':
              _connectionController.add(CodedPhyEvent.disconnected(event['address'] as String? ?? ''));
            case 'deviceFound':
              _connectionController.add(CodedPhyEvent.deviceFound(
                event['address'] as String? ?? '',
                event['rssi'] as int? ?? -100,
              ));
            case 'phyUpdate':
              _connectionController.add(CodedPhyEvent.phyUpdate(event['isCodedPhy'] as bool? ?? false));
          }
        }
      });
      return _supported;
    } catch (_) {
      return false;
    }
  }

  Future<void> startAdvertising([Uint8List? payload]) async {
    await _method.invokeMethod('startAdvertising', {'payload': payload});
  }

  Future<void> startScanning() async => _method.invokeMethod('startScanning');
  Future<void> stopScanning() async => _method.invokeMethod('stopScanning');

  Future<void> connect(String address) async {
    await _method.invokeMethod('connect', {'address': address});
  }

  Future<void> sendData(Uint8List data) async {
    await _method.invokeMethod('sendData', {'data': data});
  }

  Future<void> disconnect() async => _method.invokeMethod('disconnect');

  void dispose() {
    _eventSub?.cancel();
    _dataController.close();
    _connectionController.close();
  }
}

class CodedPhyEvent {
  final String type;
  final String address;
  final int rssi;
  final bool isCodedPhy;

  CodedPhyEvent._(this.type, {this.address = '', this.rssi = 0, this.isCodedPhy = false});
  factory CodedPhyEvent.connected(String addr) => CodedPhyEvent._('connected', address: addr);
  factory CodedPhyEvent.disconnected(String addr) => CodedPhyEvent._('disconnected', address: addr);
  factory CodedPhyEvent.deviceFound(String addr, int rssi) => CodedPhyEvent._('deviceFound', address: addr, rssi: rssi);
  factory CodedPhyEvent.phyUpdate(bool coded) => CodedPhyEvent._('phyUpdate', isCodedPhy: coded);
}

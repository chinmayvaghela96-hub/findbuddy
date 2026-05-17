// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V12 — WiFi Direct 2.4GHz Dart Bridge                                ║
// ║  MethodChannel/EventChannel for WifiDirectManager.kt                 ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// Dart bridge to WiFi Direct native manager.
/// Forces 2.4GHz band for maximum wall penetration.
class WifiDirectBridge {
  static const _method = MethodChannel('com.findmyfriend.v12/wifi_direct');
  static const _events = EventChannel('com.findmyfriend.v12/wifi_direct_events');

  StreamSubscription? _eventSub;
  final _dataController = StreamController<Uint8List>.broadcast();
  final _peerController = StreamController<List<WifiDirectPeer>>.broadcast();
  bool _connected = false;
  bool _isGroupOwner = false;

  bool get isConnected => _connected;
  bool get isGroupOwner => _isGroupOwner;
  Stream<Uint8List> get dataStream => _dataController.stream;
  Stream<List<WifiDirectPeer>> get peerStream => _peerController.stream;

  Future<void> initialize() async {
    await _method.invokeMethod('initialize');
    _eventSub = _events.receiveBroadcastStream().listen((event) {
      if (event is Map) {
        switch (event['type']) {
          case 'connected':
            _connected = true;
            _isGroupOwner = event['isGroupOwner'] == true;
          case 'peersChanged':
            final peers = (event['peers'] as List? ?? []).map((p) => WifiDirectPeer(
              name: (p as Map)['name'] as String? ?? '',
              address: p['address'] as String? ?? '',
            )).toList();
            _peerController.add(peers);
          case 'dataReceived':
            final data = (event['data'] as List?)?.cast<int>();
            if (data != null) _dataController.add(Uint8List.fromList(data));
        }
      }
    });
  }

  Future<void> createGroup() => _method.invokeMethod('createGroup');
  Future<void> discoverPeers() => _method.invokeMethod('discoverPeers');
  Future<void> connect(String address) => _method.invokeMethod('connect', {'address': address});
  Future<void> sendData(Uint8List data) => _method.invokeMethod('sendData', {'data': data});
  Future<void> disconnect() async {
    await _method.invokeMethod('disconnect');
    _connected = false;
  }

  void dispose() {
    _eventSub?.cancel();
    _dataController.close();
    _peerController.close();
  }
}

class WifiDirectPeer {
  final String name;
  final String address;
  const WifiDirectPeer({required this.name, required this.address});
}

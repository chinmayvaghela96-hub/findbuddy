// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 UI — Permission Manager                                         ║
// ║  Android 12+ (API 31+) compliant BLE, Location, UWB permissions     ║
// ║  Compiles standalone. Uses permission_handler (already in pubspec).  ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

/// Result of a permission request batch.
class PermissionResult {
  final bool allGranted;
  final List<String> denied;
  final List<String> permanentlyDenied;

  const PermissionResult({
    required this.allGranted,
    required this.denied,
    required this.permanentlyDenied,
  });
}

/// Manages all runtime permissions for the V10 tracking engine.
///
/// Android 12+ (API 31+) requirements:
///   - BLUETOOTH_SCAN        (discover BLE devices)
///   - BLUETOOTH_CONNECT     (connect to paired BLE devices)
///   - BLUETOOTH_ADVERTISE   (let peers discover us)
///   - ACCESS_FINE_LOCATION  (BLE scanning + GPS)
///   - NEARBY_WIFI_DEVICES   (WiFi Direct / Nearby Connections)
///   - CAMERA                (QR code scanning for pairing)
///
/// Android 11 and below:
///   - BLUETOOTH + BLUETOOTH_ADMIN (legacy)
///   - ACCESS_FINE_LOCATION
///
/// Each permission is requested with a user-friendly rationale dialog
/// BEFORE the system prompt appears.
class V10PermissionManager {
  /// Request all permissions needed for the tracking engine.
  /// Shows rationale dialogs as needed.
  /// Returns a result indicating which permissions were granted/denied.
  static Future<PermissionResult> requestAll(BuildContext context) async {
    if (!Platform.isAndroid) {
      return const PermissionResult(
        allGranted: true, denied: [], permanentlyDenied: [],
      );
    }

    final denied = <String>[];
    final permanentlyDenied = <String>[];

    // ── 1. Location (required for BLE scanning on all Android versions) ──
    await _requestWithRationale(
      context: context,
      permission: Permission.locationWhenInUse,
      title: 'Location Access',
      message: 'FindBuddy needs location access to discover nearby friends '
          'using Bluetooth and GPS. Your location is never shared with servers.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    // ── 2. Bluetooth (Android 12+ uses granular permissions) ──
    await _requestWithRationale(
      context: context,
      permission: Permission.bluetoothScan,
      title: 'Bluetooth Scanning',
      message: 'FindBuddy needs Bluetooth scanning to find your friend\'s '
          'device nearby. This is essential for the tracking feature.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    await _requestWithRationale(
      context: context,
      permission: Permission.bluetoothConnect,
      title: 'Bluetooth Connection',
      message: 'FindBuddy needs to connect to your friend\'s device via '
          'Bluetooth for precise distance tracking.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    await _requestWithRationale(
      context: context,
      permission: Permission.bluetoothAdvertise,
      title: 'Bluetooth Advertising',
      message: 'FindBuddy needs to make your device discoverable so your '
          'friend can find you.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    // ── 3. Nearby WiFi Devices (Android 13+, for WiFi Direct) ──
    await _requestWithRationale(
      context: context,
      permission: Permission.nearbyWifiDevices,
      title: 'Nearby WiFi Devices',
      message: 'FindBuddy uses WiFi Direct to exchange precise location data '
          'with your friend when in range.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    // ── 4. Camera (for QR code pairing) ──
    await _requestWithRationale(
      context: context,
      permission: Permission.camera,
      title: 'Camera Access',
      message: 'FindBuddy uses your camera to scan your friend\'s QR code '
          'for secure pairing.',
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );

    return PermissionResult(
      allGranted: denied.isEmpty && permanentlyDenied.isEmpty,
      denied: denied,
      permanentlyDenied: permanentlyDenied,
    );
  }

  /// Request a single permission with a rationale dialog shown first.
  static Future<void> _requestWithRationale({
    required BuildContext context,
    required Permission permission,
    required String title,
    required String message,
    required List<String> denied,
    required List<String> permanentlyDenied,
  }) async {
    final status = await permission.status;

    // Already granted — skip
    if (status.isGranted) return;

    // Show rationale dialog BEFORE the system prompt
    if (status.isDenied && context.mounted) {
      final shouldRequest = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A2E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
          title: Text(title,
            style: const TextStyle(color: Colors.white, fontSize: 18)),
          content: Text(message,
            style: TextStyle(color: Colors.grey[300], fontSize: 14)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Skip',
                style: TextStyle(color: Colors.grey[500])),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00E5FF),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Allow'),
            ),
          ],
        ),
      );

      if (shouldRequest != true) {
        denied.add(title);
        return;
      }
    }

    // Request the permission
    final result = await permission.request();

    if (result.isDenied) {
      denied.add(title);
    } else if (result.isPermanentlyDenied) {
      permanentlyDenied.add(title);
      // Offer to open settings
      if (context.mounted) {
        await showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1A1A2E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16)),
            title: Text('$title Required',
              style: const TextStyle(color: Colors.white)),
            content: Text(
              '$title was permanently denied. Please enable it in '
              'Settings to use all tracking features.',
              style: TextStyle(color: Colors.grey[300]),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Later'),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  openAppSettings();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00E5FF),
                  foregroundColor: Colors.black,
                ),
                child: const Text('Open Settings'),
              ),
            ],
          ),
        );
      }
    }
  }

  /// Check if all critical permissions are granted.
  static Future<bool> hasAllCritical() async {
    if (!Platform.isAndroid) return true;
    final location = await Permission.locationWhenInUse.isGranted;
    final btScan = await Permission.bluetoothScan.isGranted;
    final btConnect = await Permission.bluetoothConnect.isGranted;
    return location && btScan && btConnect;
  }
}

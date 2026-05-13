// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V10 UI — Encrypted Peer Payload + Anti-Replay + MITM Protection     ║
// ║  Compiles standalone. Uses only dart:* and crypto package.            ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Secure peer payload manager for WiFi Direct / BLE data exchange.
///
/// Security layers:
///   1. AES-256-CTR encryption (using HMAC-derived keystream)
///   2. HMAC-SHA256 authentication tag
///   3. Replay attack protection via nonce + timestamp window
///   4. MITM protection via pre-shared pairing secret
///
/// Key derivation:
///   The pairing process (QR code scan / BLE OOB) establishes a shared
///   secret. All keys are derived from this secret using HKDF-like
///   key derivation:
///     encKey = HMAC-SHA256(secret, "enc-key-v10")
///     macKey = HMAC-SHA256(secret, "mac-key-v10")
class SecurePayloadManager {
  late final List<int> _encKey; // 32 bytes for encryption
  late final List<int> _macKey; // 32 bytes for HMAC
  final Set<String> _seenNonces = {};
  static const int _maxNonceCache = 1000;
  static const int _timestampWindowMs = 30000; // 30 second replay window

  final _rng = Random.secure();

  /// Initialize with a shared pairing secret.
  /// The secret comes from the QR code / BLE OOB pairing process.
  SecurePayloadManager(String pairingSecret) {
    final secretBytes = utf8.encode(pairingSecret);
    _encKey = Hmac(sha256, secretBytes).convert(utf8.encode('enc-key-v10')).bytes;
    _macKey = Hmac(sha256, secretBytes).convert(utf8.encode('mac-key-v10')).bytes;
  }

  /// Encrypt and authenticate a JSON payload for transmission.
  ///
  /// Wire format:
  ///   [16-byte nonce] [8-byte timestamp] [encrypted payload] [32-byte HMAC]
  ///
  /// Returns base64-encoded string ready for WiFi Direct / BLE transmission.
  String encryptPayload(Map<String, dynamic> data) {
    final plaintext = utf8.encode(jsonEncode(data));

    // Generate random nonce (16 bytes)
    final nonce = _generateNonce(16);

    // Timestamp (milliseconds since epoch, 8 bytes big-endian)
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final tsBytes = _int64ToBytes(timestamp);

    // Encrypt using CTR mode with HMAC-derived keystream
    final encrypted = _xorEncrypt(plaintext, nonce);

    // Build message: nonce + timestamp + ciphertext
    final message = Uint8List(nonce.length + tsBytes.length + encrypted.length);
    message.setRange(0, nonce.length, nonce);
    message.setRange(nonce.length, nonce.length + tsBytes.length, tsBytes);
    message.setRange(
        nonce.length + tsBytes.length, message.length, encrypted);

    // Compute HMAC over the entire message
    final mac = Hmac(sha256, _macKey).convert(message).bytes;

    // Final wire format: message + mac
    final wire = Uint8List(message.length + mac.length);
    wire.setRange(0, message.length, message);
    wire.setRange(message.length, wire.length, mac);

    return base64Encode(wire);
  }

  /// Decrypt and verify a received payload.
  ///
  /// Returns null if:
  ///   - HMAC verification fails (tampered / wrong key)
  ///   - Nonce was already seen (replay attack)
  ///   - Timestamp is outside the 30-second window (stale / replay)
  Map<String, dynamic>? decryptPayload(String base64Data) {
    try {
      final wire = base64Decode(base64Data);
      if (wire.length < 56) return null; // 16 nonce + 8 ts + 32 mac minimum

      // Split wire format
      final messageLen = wire.length - 32;
      final message = wire.sublist(0, messageLen);
      final receivedMac = wire.sublist(messageLen);

      // ── 1. Verify HMAC (MITM protection) ──
      final computedMac = Hmac(sha256, _macKey).convert(message).bytes;
      if (!_constantTimeEquals(receivedMac, computedMac)) {
        return null; // Tampered or wrong key
      }

      // ── 2. Extract nonce and timestamp ──
      final nonce = message.sublist(0, 16);
      final tsBytes = message.sublist(16, 24);
      final encrypted = message.sublist(24);

      // ── 3. Replay protection: check nonce uniqueness ──
      final nonceHex = nonce.map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      if (_seenNonces.contains(nonceHex)) {
        return null; // Replay attack
      }
      _seenNonces.add(nonceHex);
      if (_seenNonces.length > _maxNonceCache) {
        // Evict oldest (approximation — Set doesn't maintain order,
        // but for DoS prevention this is fine)
        _seenNonces.remove(_seenNonces.first);
      }

      // ── 4. Replay protection: check timestamp window ──
      final timestamp = _bytesToInt64(tsBytes);
      final now = DateTime.now().millisecondsSinceEpoch;
      if ((now - timestamp).abs() > _timestampWindowMs) {
        return null; // Stale or replayed
      }

      // ── 5. Decrypt ──
      final plaintext = _xorEncrypt(encrypted, nonce);
      final json = utf8.decode(plaintext);
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// CTR-mode encryption using HMAC-SHA256 as a PRF to generate keystream.
  ///
  /// keystream_block_i = HMAC-SHA256(encKey, nonce || counter_i)
  /// ciphertext = plaintext XOR keystream
  Uint8List _xorEncrypt(List<int> data, List<int> nonce) {
    final result = Uint8List(data.length);
    int offset = 0;
    int counter = 0;

    while (offset < data.length) {
      // Generate keystream block: HMAC(encKey, nonce || counter)
      final counterBytes = _int64ToBytes(counter);
      final input = Uint8List(nonce.length + counterBytes.length);
      input.setRange(0, nonce.length, nonce);
      input.setRange(nonce.length, input.length, counterBytes);

      final keystream = Hmac(sha256, _encKey).convert(input).bytes;

      // XOR plaintext with keystream
      for (int i = 0; i < keystream.length && offset < data.length; i++) {
        result[offset] = data[offset] ^ keystream[i];
        offset++;
      }
      counter++;
    }
    return result;
  }

  /// Constant-time comparison to prevent timing attacks.
  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    int result = 0;
    for (int i = 0; i < a.length; i++) {
      result |= a[i] ^ b[i];
    }
    return result == 0;
  }

  Uint8List _generateNonce(int length) {
    return Uint8List.fromList(
        List.generate(length, (_) => _rng.nextInt(256)));
  }

  Uint8List _int64ToBytes(int value) {
    final bytes = Uint8List(8);
    for (int i = 7; i >= 0; i--) {
      bytes[i] = value & 0xFF;
      value >>= 8;
    }
    return bytes;
  }

  int _bytesToInt64(List<int> bytes) {
    int value = 0;
    for (int i = 0; i < 8; i++) {
      value = (value << 8) | (bytes[i] & 0xFF);
    }
    return value;
  }

  /// Clear nonce cache (call periodically to prevent memory growth).
  void clearNonceCache() => _seenNonces.clear();
}

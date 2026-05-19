// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Chat Screen                                                    ║
// ║  Firestore-backed messaging with V14 aesthetic                        ║
// ║  Liquid glass bubbles, grain overlay, staggered entrance              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../main.dart';
import '../../core/theme/design_tokens.dart';
import '../../rendering/grain_overlay.dart';

class V14ChatScreen extends StatefulWidget {
  final String roomCode, role, displayName;
  const V14ChatScreen({
    super.key,
    required this.roomCode,
    required this.role,
    required this.displayName,
  });
  @override
  State<V14ChatScreen> createState() => _V14ChatScreenState();
}

class _V14ChatScreenState extends State<V14ChatScreen> {
  final _msgCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final CollectionReference _msgs;
  late final DocumentReference _roomDoc;
  late final Stream<QuerySnapshot> _msgStream;
  final List<Map<String, dynamic>> _localMsgs = [];
  bool _firstLoad = true;
  Position? _myPos;
  double _compassHeading = 0;
  final _compassFilter = CompassFilter();
  StreamSubscription? _compassSub;
  Timer? _locationTimer;
  bool _sharingLocation = false;
  double? _friendLat, _friendLon;
  String? _friendName;
  StreamSubscription? _friendLocSub;

  @override
  void initState() {
    super.initState();
    _msgs = FirebaseFirestore.instance
        .collection('rooms')
        .doc(widget.roomCode)
        .collection('messages');
    _roomDoc = FirebaseFirestore.instance
        .collection('rooms')
        .doc(widget.roomCode);
    _msgStream = _msgs.orderBy('timestamp', descending: false).snapshots();

    _roomDoc
        .set({'createdAt': FieldValue.serverTimestamp()}, SetOptions(merge: true))
        .catchError((e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connection hiccup — check your internet'),
          ),
        );
      }
    });

    _compassSub = FlutterCompass.events?.listen((e) {
      if (e.heading != null && mounted) {
        setState(() => _compassHeading = _compassFilter.update(e.heading!));
      }
    });

    _friendLocSub = _roomDoc.collection('locations').snapshots().listen(
      (snap) {
        for (final doc in snap.docs) {
          if (doc.id != widget.displayName) {
            final d = doc.data();
            if (mounted) {
              setState(() {
                _friendLat = d['lat']?.toDouble();
                _friendLon = d['lon']?.toDouble();
                _friendName = doc.id;
              });
            }
          }
        }
      },
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    _compassSub?.cancel();
    _locationTimer?.cancel();
    _friendLocSub?.cancel();
    if (_sharingLocation) _stopLocation();
    super.dispose();
  }

  String _now() {
    final t = DateTime.now();
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _send() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;
    _msgCtrl.clear();
    final local = {
      'type': 'text',
      'text': text,
      'sender': widget.displayName,
      'role': widget.role,
      'time': _now(),
      'pending': true,
    };
    setState(() => _localMsgs.add(local));
    _scrollToBottom();
    await _msgs.add({
      'type': 'text',
      'text': text,
      'sender': widget.displayName,
      'role': widget.role,
      'time': _now(),
      'timestamp': FieldValue.serverTimestamp(),
    });
    if (mounted) setState(() => _localMsgs.remove(local));
  }

  void _scrollToBottom() {
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _shareLocation() async {
    final ok = await PermHelper.location(context);
    if (!ok || !mounted) return;
    final pos = await LocationService.get();
    if (pos == null) return;
    setState(() {
      _myPos = pos;
      _sharingLocation = true;
    });
    await _updateLoc(pos);
    await _msgs.add({
      'type': 'location',
      'text': 'Shared location',
      'sender': widget.displayName,
      'role': widget.role,
      'lat': pos.latitude,
      'lon': pos.longitude,
      'time': _now(),
      'timestamp': FieldValue.serverTimestamp(),
    });
    _locationTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final p = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
        );
        if (mounted) {
          setState(() => _myPos = p);
          await _updateLoc(p);
        }
      } catch (_) {}
    });
  }

  void _stopLocation() {
    _locationTimer?.cancel();
    setState(() => _sharingLocation = false);
    _roomDoc
        .collection('locations')
        .doc(widget.displayName)
        .delete();
  }

  Future<void> _updateLoc(Position p) => _roomDoc
      .collection('locations')
      .doc(widget.displayName)
      .set({
        'lat': p.latitude,
        'lon': p.longitude,
        'heading': _compassHeading,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  void _openFindFriend() {
    Navigator.pushNamed(context, '/radar');
  }

  void _openMaps(double lat, double lon) async {
    final url = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=$lat,$lon',
    );
    if (await canLaunchUrl(url)) {
      launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Tok.color.base,
      body: GrainOverlay(
        child: SafeArea(
          child: Column(
            children: [
              // ── Top bar ──
              _buildTopBar(),
              Divider(height: 1, color: Tok.color.border),

              // ── Paired device banner ──
              if (SharedBleState.hasPairedDevice) _buildPairedBanner(),

              // ── Friend location banner ──
              if (_friendLat != null && _myPos != null) _buildFriendBanner(),

              // ── Messages ──
              Expanded(child: _buildMessageList()),

              // ── Input bar ──
              _buildInputBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.pushNamedAndRemoveUntil(
              context, '/', (r) => false,
            ),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: Tok.color.raised,
                borderRadius: Tok.radius.button,
                border: Border.all(color: Tok.color.border, width: 0.5),
              ),
              child: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Tok.color.textSecondary,
                size: 14,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.displayName,
                  style: Tok.type.heading.copyWith(fontSize: 15),
                ),
                Text(
                  widget.roomCode,
                  style: Tok.type.mono.copyWith(
                    fontSize: 11,
                    color: Tok.color.textMuted,
                  ),
                ),
              ],
            ),
          ),
          // Find button
          GestureDetector(
            onTap: _openFindFriend,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: Tok.color.aligned.withValues(alpha: 0.08),
                borderRadius: Tok.radius.button,
                border: Border.all(
                  color: Tok.color.aligned.withValues(alpha: 0.2),
                  width: 0.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.radar_rounded, color: Tok.color.aligned, size: 14),
                  const SizedBox(width: 5),
                  Text(
                    'Find',
                    style: Tok.type.label.copyWith(
                      fontSize: 11,
                      color: Tok.color.aligned,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPairedBanner() {
    return GestureDetector(
      onTap: () async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Disconnect?'),
            content: Text(
              'Disconnect from ${SharedBleState.pairedDeviceName}?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  'Disconnect',
                  style: TextStyle(color: Tok.color.danger),
                ),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          try {
            await SharedBleState.pairedDevice?.disconnect();
          } catch (_) {}
          SharedBleState.unpair();
          if (mounted) setState(() {});
        }
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: Tok.color.aligned.withValues(alpha: 0.05),
          borderRadius: Tok.radius.button,
          border: Border.all(
            color: Tok.color.aligned.withValues(alpha: 0.15),
            width: 0.5,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.bluetooth_connected_rounded,
              color: Tok.color.aligned,
              size: 12,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                '${SharedBleState.pairedDeviceName} — tap Find for radar',
                style: Tok.type.bodyMedium.copyWith(
                  fontSize: 11,
                  color: Tok.color.textMuted,
                ),
              ),
            ),
            Icon(Icons.close_rounded, color: Tok.color.textMuted, size: 14),
          ],
        ),
      ),
    );
  }

  Widget _buildFriendBanner() {
    return GestureDetector(
      onTap: () => _openMaps(_friendLat!, _friendLon!),
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Tok.color.aligned.withValues(alpha: 0.05),
          borderRadius: Tok.radius.button,
          border: Border.all(
            color: Tok.color.aligned.withValues(alpha: 0.2),
            width: 0.5,
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.location_on_rounded, color: Tok.color.aligned, size: 13),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                '${_friendName ?? 'Friend'} is sharing location',
                style: Tok.type.bodyMedium.copyWith(
                  fontSize: 11,
                  color: Tok.color.aligned,
                ),
              ),
            ),
            Icon(
              Icons.open_in_new_rounded,
              color: Tok.color.textMuted,
              size: 12,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageList() {
    return StreamBuilder<QuerySnapshot>(
      stream: _msgStream,
      builder: (ctx, snap) {
        if (snap.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  color: Tok.color.textMuted,
                  size: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  'Couldn\'t load the chat',
                  style: Tok.type.heading.copyWith(fontSize: 16),
                ),
                const SizedBox(height: 6),
                Text(
                  'Check your connection and try again.',
                  style: Tok.type.bodyMedium.copyWith(
                    color: Tok.color.textMuted,
                  ),
                ),
              ],
            ),
          );
        }

        if (_firstLoad && !snap.hasData) {
          return Center(
            child: CircularProgressIndicator(
              color: Tok.color.primary,
              strokeWidth: 2,
            ),
          );
        }
        if (snap.hasData) _firstLoad = false;

        final docs = snap.data?.docs ?? [];
        if (docs.isEmpty && _localMsgs.isEmpty) {
          return Center(
            child: Text(
              'Say hello 👋',
              style: Tok.type.bodyMedium.copyWith(
                color: Tok.color.textMuted,
                fontSize: 15,
              ),
            ),
          );
        }

        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());

        return ListView(
          controller: _scrollCtrl,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          children: [
            ...docs.map((doc) {
              final d = doc.data() as Map<String, dynamic>;
              final mine = d['sender'] == widget.displayName &&
                  d['role'] == widget.role;

              if ((d['type'] ?? 'text') == 'location') {
                return _V14LocBubble(
                  sender: d['sender'] ?? '',
                  time: d['time'] ?? '',
                  isMine: mine,
                  onTap: () => _openMaps(
                    (d['lat'] ?? 0).toDouble(),
                    (d['lon'] ?? 0).toDouble(),
                  ),
                );
              }
              return _V14MsgBubble(
                text: d['text'] ?? '',
                sender: d['sender'] ?? '',
                time: d['time'] ?? '',
                isMine: mine,
              );
            }),
            ..._localMsgs.map(
              (m) => _V14MsgBubble(
                text: m['text'],
                sender: m['sender'],
                time: m['time'],
                isMine: true,
                pending: true,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildInputBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: Tok.color.base,
        border: Border(top: BorderSide(color: Tok.color.border, width: 0.5)),
      ),
      child: Row(
        children: [
          // Location toggle
          GestureDetector(
            onTap: _sharingLocation ? _stopLocation : _shareLocation,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _sharingLocation
                    ? Tok.color.aligned.withValues(alpha: 0.1)
                    : Tok.color.raised,
                borderRadius: Tok.radius.button,
                border: Border.all(
                  color: _sharingLocation
                      ? Tok.color.aligned.withValues(alpha: 0.25)
                      : Tok.color.border,
                  width: 0.5,
                ),
              ),
              child: Icon(
                _sharingLocation
                    ? Icons.location_on_rounded
                    : Icons.location_off_rounded,
                color: _sharingLocation
                    ? Tok.color.aligned
                    : Tok.color.textMuted,
                size: 17,
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Text field
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Tok.color.raised,
                borderRadius: const BorderRadius.all(Radius.circular(20)),
                border: Border.all(color: Tok.color.border, width: 0.5),
              ),
              child: TextField(
                controller: _msgCtrl,
                style: Tok.type.chatBody,
                decoration: InputDecoration(
                  hintText: 'Message...',
                  hintStyle: Tok.type.chatBody.copyWith(
                    color: Tok.color.textMuted,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                ),
                onSubmitted: (_) => _send(),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Send button
          GestureDetector(
            onTap: _send,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Tok.color.primary,
                borderRadius: Tok.radius.button,
                boxShadow: [
                  BoxShadow(
                    color: Tok.color.primary.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Icon(
                Icons.send_rounded,
                color: Tok.color.base,
                size: 17,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════
// MESSAGE BUBBLES
// ══════════════════════════════════════════

class _V14MsgBubble extends StatelessWidget {
  final String text, sender, time;
  final bool isMine;
  final bool pending;

  const _V14MsgBubble({
    required this.text,
    required this.sender,
    required this.time,
    required this.isMine,
    this.pending = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment:
            isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMine) ...[_V14Avatar(isMine: false), const SizedBox(width: 8)],
          Column(
            crossAxisAlignment:
                isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (!isMine)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3, left: 4),
                  child: Text(
                    sender,
                    style: Tok.type.chatMeta.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              Opacity(
                opacity: pending ? 0.55 : 1.0,
                child: Container(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.66,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: isMine ? Tok.color.primary : Tok.color.raised,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomLeft: isMine
                          ? const Radius.circular(16)
                          : const Radius.circular(4),
                      bottomRight: isMine
                          ? const Radius.circular(4)
                          : const Radius.circular(16),
                    ),
                    border: isMine
                        ? null
                        : Border.all(color: Tok.color.border, width: 0.5),
                    boxShadow: isMine
                        ? [
                            BoxShadow(
                              color: Tok.color.primary.withValues(alpha: 0.15),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    text,
                    style: Tok.type.chatBody.copyWith(
                      color: isMine ? Tok.color.base : Tok.color.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(time, style: Tok.type.chatMeta),
                  if (pending) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.schedule_rounded,
                      size: 8,
                      color: Tok.color.textMuted,
                    ),
                  ],
                  if (!pending && isMine) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.done_rounded,
                      size: 8,
                      color: Tok.color.aligned.withValues(alpha: 0.6),
                    ),
                  ],
                ],
              ),
            ],
          ),
          if (isMine) ...[const SizedBox(width: 8), _V14Avatar(isMine: true)],
        ],
      ),
    );
  }
}

class _V14LocBubble extends StatelessWidget {
  final String sender, time;
  final bool isMine;
  final VoidCallback onTap;

  const _V14LocBubble({
    required this.sender,
    required this.time,
    required this.isMine,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment:
            isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMine) ...[_V14Avatar(isMine: false), const SizedBox(width: 8)],
          Column(
            crossAxisAlignment:
                isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (!isMine)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3, left: 4),
                  child: Text(sender, style: Tok.type.chatMeta),
                ),
              GestureDetector(
                onTap: onTap,
                child: Container(
                  width: 200,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isMine ? Tok.color.primary : Tok.color.raised,
                    borderRadius: Tok.radius.button,
                    border: isMine
                        ? null
                        : Border.all(color: Tok.color.border, width: 0.5),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Tok.color.aligned.withValues(alpha: 0.15),
                          borderRadius: Tok.radius.button,
                        ),
                        child: Icon(
                          Icons.location_on_rounded,
                          color: Tok.color.aligned,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isMine ? 'My Location' : '$sender\'s Location',
                              style: Tok.type.heading.copyWith(fontSize: 12),
                            ),
                            Text(
                              'Tap to open Maps',
                              style: Tok.type.chatMeta,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(time, style: Tok.type.chatMeta),
            ],
          ),
          if (isMine) ...[const SizedBox(width: 8), _V14Avatar(isMine: true)],
        ],
      ),
    );
  }
}

class _V14Avatar extends StatelessWidget {
  final bool isMine;
  const _V14Avatar({required this.isMine});

  @override
  Widget build(BuildContext context) {
    final color = isMine ? Tok.color.primary : Tok.color.aligned;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.2), width: 0.5),
      ),
      child: Icon(Icons.person_rounded, color: color, size: 13),
    );
  }
}



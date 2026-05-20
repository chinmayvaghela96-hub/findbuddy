import 'package:flutter/material.dart';
import '../ui/state/engine_notifier.dart';
import '../engine/core/tracking_source.dart';
import '../engine/engine.dart';
import 'mock_tracking_provider.dart';

class MockPeerModeSheet extends StatefulWidget {
  final EngineNotifier engineNotifier;

  const MockPeerModeSheet({super.key, required this.engineNotifier});

  static void show(BuildContext context, EngineNotifier engineNotifier) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => MockPeerModeSheet(engineNotifier: engineNotifier),
    );
  }

  @override
  State<MockPeerModeSheet> createState() => _MockPeerModeSheetState();
}

class _MockPeerModeSheetState extends State<MockPeerModeSheet> {
  MockTrackingSource? _mockSource;

  @override
  void initState() {
    super.initState();
    // Check if we are already using a mock source
    if (widget.engineNotifier.source is MockTrackingSource) {
      _mockSource = widget.engineNotifier.source as MockTrackingSource;
    }
  }

  void _toggleMockMode(bool enable) {
    if (enable) {
      _mockSource = MockTrackingSource();
      _mockSource!.initialize();
      widget.engineNotifier.setSource(_mockSource!);
    } else {
      _mockSource?.dispose();
      _mockSource = null;
      // Revert to real engine
      final realSource = RealTrackingSource(V10Engine());
      realSource.initialize();
      widget.engineNotifier.setSource(realSource);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final isMockActive = _mockSource != null;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111113),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: const Color(0xFF1C1C1F)),
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Mock Peer Mode',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Switch(
                value: isMockActive,
                onChanged: _toggleMockMode,
                activeColor: const Color(0xFF34D399),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (isMockActive) ...[
            const Text(
              'Scenario Presets',
              style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 14),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildScenarioBtn('Nearby Lock', MockScenario.nearbyLock),
                _buildScenarioBtn('Weak Signal', MockScenario.weakSignal),
                _buildScenarioBtn('Lost Peer', MockScenario.lostPeer),
                _buildScenarioBtn('Circular Motion', MockScenario.circularMotion),
                _buildScenarioBtn('Random Walk', MockScenario.randomWalk),
                _buildScenarioBtn('Reconnect', MockScenario.reconnect),
              ],
            ),
            const SizedBox(height: 24),
            // Custom Distance Slider
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Manual Distance (m)',
                  style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 14),
                ),
                if (_mockSource!.distanceM > 100)
                  const Text(
                    'Peer Out of Range',
                    style: TextStyle(color: Color(0xFFF87171), fontSize: 12),
                  ),
              ],
            ),
            Slider(
              value: _mockSource!.distanceM.clamp(0.5, 100.0).toDouble(),
              min: 0.5,
              max: 100.0,
              activeColor: const Color(0xFF4F9CF9),
              onChanged: _mockSource!.distanceM > 100 ? null : (v) {
                setState(() => _mockSource!.distanceM = v);
              },
            ),
            // Custom Bearing Slider
            const Text(
              'Manual Bearing (rad)',
              style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 14),
            ),
            Slider(
              value: _mockSource!.bearingRad,
              min: -3.14159,
              max: 3.14159,
              activeColor: const Color(0xFF4F9CF9),
              onChanged: (v) {
                setState(() => _mockSource!.bearingRad = v);
              },
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildScenarioBtn(String label, MockScenario scenario) {
    return ActionChip(
      label: Text(label),
      backgroundColor: const Color(0xFF1C1C1F),
      labelStyle: const TextStyle(color: Colors.white, fontSize: 12),
      onPressed: () {
        _mockSource?.setScenario(scenario);
        setState(() {});
      },
    );
  }
}

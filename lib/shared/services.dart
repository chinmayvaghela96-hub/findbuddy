// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  Shared Services — Re-exports from main.dart                          ║
// ║  Temporary bridge: these classes still live in main.dart              ║
// ║  Phase 6 will physically extract them here                            ║
// ╚══════════════════════════════════════════════════════════════════════════╝

// Re-export all shared services that screens depend on
export '../main.dart'
    show
        SharedBleState,
        RoomSession,
        NearbyManager,
        PermHelper,
        LocationService,
        PeerData,
        DistanceConfig,
        TrackingMode,
        ProximityLevel;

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

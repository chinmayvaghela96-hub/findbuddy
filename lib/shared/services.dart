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
        CompassFilter,
        PeerData,
        DistanceConfig,
        TrackingMode,
        ProximityLevel;

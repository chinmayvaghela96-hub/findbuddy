# ══════════════════════════════════════════════════════════════════
# V10 Spatial Awareness Engine — ProGuard Rules
# Safe obfuscation for Play Store release builds.
# ══════════════════════════════════════════════════════════════════

# ── Flutter core (DO NOT TOUCH) ──
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.embedding.** { *; }
-dontwarn io.flutter.**

# ── Dart FFI (if native FGO solver is used) ──
-keep class com.sun.jna.** { *; }
-dontwarn com.sun.jna.**

# ── Firebase ──
-keep class com.google.firebase.** { *; }
-dontwarn com.google.firebase.**

# ── Flutter Blue Plus (BLE) ──
-keep class com.lib.flutter_blue_plus.** { *; }
-dontwarn com.lib.flutter_blue_plus.**

# ── Nearby Connections (WiFi Direct) ──
-keep class com.google.android.gms.nearby.** { *; }
-dontwarn com.google.android.gms.nearby.**

# ── Geolocator ──
-keep class com.baseflow.geolocator.** { *; }
-dontwarn com.baseflow.geolocator.**

# ── Permission Handler ──
-keep class com.baseflow.permissionhandler.** { *; }
-dontwarn com.baseflow.permissionhandler.**

# ── UWB (Android 12+) ──
-keep class androidx.core.uwb.** { *; }
-dontwarn androidx.core.uwb.**

# ── Platform Channels (our V10 channels) ──
-keep class com.example.find_my_friend.MainActivity { *; }

# ── Sensors ──
-keep class android.hardware.Sensor { *; }
-keep class android.hardware.SensorManager { *; }
-keep class android.hardware.SensorEvent { *; }

# ── Prevent stripping of annotations used by plugins ──
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod

# ── Suppress warnings for missing optional dependencies ──
-dontwarn javax.annotation.**
-dontwarn kotlin.Unit
-dontwarn retrofit2.**
-dontwarn okhttp3.**

# ── V12: Coded PHY / Channel Sounding / WiFi Direct ──
-keep class com.example.find_my_friend.CodedPhyManager { *; }
-keep class com.example.find_my_friend.WifiDirectManager { *; }
-keep class com.example.find_my_friend.ChannelSoundingManager { *; }
-keep class android.bluetooth.le.** { *; }
-dontwarn android.bluetooth.le.**
-keep class android.net.wifi.p2p.** { *; }
-dontwarn android.net.wifi.p2p.**


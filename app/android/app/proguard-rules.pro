# Rules for the release build's code shrinker (R8). Anything created by name at run time must be
# kept, or the app stops at start (found on the A13 on 2026-11-06: WorkManager's database).

# WorkManager makes its Room database by reflection (WorkDatabase_Impl and its constructor).
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }

# Waypoint's own Android code: services, receivers, widgets and the native core bridge are
# reached by name from the manifest, from Flutter channels and from the Rust library.
-keep class org.waypoint.** { *; }

# The UnifiedPush connector finds its service and receivers by name.
-keep class org.unifiedpush.** { *; }

# BRouter (on-phone routing): kept whole, as it is small and copied unchanged.
-keep class btools.** { *; }

# Credential Manager finds its Google Play services provider by reflection (passkeys, ADR 0012).
-if class androidx.credentials.CredentialManager
-keep class androidx.credentials.playservices.** { *; }

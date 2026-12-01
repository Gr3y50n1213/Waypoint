import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    // Home-screen widgets are written with Jetpack Glance (Compose): ADR 0015.
    id("org.jetbrains.kotlin.plugin.compose")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release key (docs/adr/0011-release-signing.md), from android/key.properties when that file
// exists. git ignores it and the key file. The two passwords may be left out of the file and given
// at build time instead (WAYPOINT_STORE_PASSWORD, WAYPOINT_KEY_PASSWORD), so they are never
// stored. Without the file a release build stops, unless it is asked for as a test build for the
// test phones (WAYPOINT_TEST_SIGNED=1, debug key). On Google Play this key is the upload key under
// Play App Signing.
val releaseKey = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// Firebase settings for Google push (WaypointFcm.kt), read from android/app/google-services.json
// when it is there. It is not in git: it comes from the owner's Firebase project. Without it the
// settings are empty and the app wakes only through UnifiedPush or its 15-minute check. The
// google-services Gradle plugin is not used, so Firebase never starts by itself.
val fcmSettings: Map<String, String> = run {
    val f = file("google-services.json")
    if (!f.exists()) return@run emptyMap()
    @Suppress("UNCHECKED_CAST")
    val j = groovy.json.JsonSlurper().parse(f) as Map<String, Any?>
    @Suppress("UNCHECKED_CAST")
    val project = j["project_info"] as Map<String, Any?>
    @Suppress("UNCHECKED_CAST")
    val clients = j["client"] as List<Map<String, Any?>>
    @Suppress("UNCHECKED_CAST")
    val client = clients.firstOrNull {
        val info = it["client_info"] as Map<String, Any?>
        (info["android_client_info"] as Map<String, Any?>)["package_name"] == "org.waypoint.waypoint_app"
    } ?: return@run emptyMap()
    @Suppress("UNCHECKED_CAST")
    val info = client["client_info"] as Map<String, Any?>
    @Suppress("UNCHECKED_CAST")
    val keys = client["api_key"] as List<Map<String, Any?>>
    mapOf(
        "wp_fcm_app_id" to info["mobilesdk_app_id"].toString(),
        "wp_fcm_api_key" to keys.first()["current_key"].toString(),
        "wp_fcm_project_id" to project["project_id"].toString(),
        "wp_fcm_sender_id" to project["project_number"].toString(),
    )
}

android {
    namespace = "org.waypoint.waypoint_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    // The Firebase settings below are resource values.
    buildFeatures {
        resValues = true
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Never change this once the app is published: a different id is a different app.
        applicationId = "org.waypoint.waypoint_app"
        // Android 8 or newer: Health Connect's library needs it (Health Connect itself runs on
        // Android 9 and newer). Android 7 is under 1% of phones in use.
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // The Rust core is built for these ABIs only (all current phones and tablets). Flutter's
        // plugin has already listed its own, x86_64 among them, so the list is started afresh:
        // an ABI without the core would install and then stop at its first call.
        ndk {
            abiFilters.clear()
            abiFilters += listOf("arm64-v8a", "armeabi-v7a")
        }
    }

    // Two builds (docs/fdroid.md): "play" for Google Play, with Google push and the passkey helper
    // for Android 13 and older; "fdroid" with no Google libraries at all, waking through a
    // UnifiedPush app or the 15-minute check. Everything else is the same.
    flavorDimensions += "store"
    productFlavors {
        create("play") {
            dimension = "store"
            for (k in listOf("wp_fcm_app_id", "wp_fcm_api_key", "wp_fcm_project_id", "wp_fcm_sender_id")) {
                resValue("string", k, fcmSettings[k] ?: "")
            }
        }
        create("fdroid") {
            dimension = "store"
        }
    }

    sourceSets["main"].jniLibs.srcDir(layout.buildDirectory.dir("rustJniLibs").get().asFile)

    signingConfigs {
        if (releaseKey.isNotEmpty()) {
            create("release") {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                    ?: System.getenv("WAYPOINT_STORE_PASSWORD")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
                    ?: System.getenv("WAYPOINT_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // A build asked for as a test build (WAYPOINT_TEST_SIGNED=1) uses the debug key, even
            // when the release key is here, so it installs over the test phones. Without either,
            // a release build stops before it starts (ADR 0011 step 3, security release check
            // M3). F-Droid builds from source and does its own signing, so WAYPOINT_UNSIGNED=1
            // leaves the build unsigned (docs/fdroid.md).
            signingConfig = when {
                System.getenv("WAYPOINT_TEST_SIGNED") == "1" -> signingConfigs.getByName("debug")
                System.getenv("WAYPOINT_UNSIGNED") == "1" -> null
                releaseKey.isNotEmpty() -> signingConfigs.getByName("release")
                else -> signingConfigs.getByName("debug")
            }
            // Keep what is made by name at run time (see proguard-rules.pro).
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.15.0")
    // Camera preview and frames for reading pairing QR codes (Apache-2.0), with the open-source
    // ZXing reader (Apache-2.0) to decode them. No Google ML Kit.
    implementation("androidx.camera:camera-core:1.4.1")
    implementation("androidx.camera:camera-camera2:1.4.1")
    implementation("androidx.camera:camera-lifecycle:1.4.1")
    implementation("androidx.camera:camera-view:1.4.1")
    implementation("com.google.zxing:core:3.5.3")
    // Making videos for posts smaller on the phone (720p, one minute): AndroidX Media3, Apache-2.0,
    // the same version the video player plugin uses. Uses the phone's own hardware encoder.
    implementation("androidx.media3:media3-transformer:1.9.2")
    implementation("androidx.media3:media3-effect:1.9.2")
    implementation("androidx.media3:media3-common:1.9.2")
    // Checking for news (cheers, comments, messages) while the app is closed, about every 15
    // minutes or when a push wakes the phone: AndroidX WorkManager, Apache-2.0.
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    // Instant wake-ups without Google, through a UnifiedPush app the person chooses (ntfy and
    // others): the UnifiedPush connector, Apache-2.0. Waypoint's server sends only "something changed".
    implementation("org.unifiedpush.android:connector:3.3.5")
    // Instant wake-ups through Google's push service for phones without a UnifiedPush app, only
    // when the build has Firebase settings (above): Firebase Cloud Messaging, Apache-2.0. Started
    // by hand for push alone (WaypointFcm.kt); no analytics.
    "playImplementation"("com.google.firebase:firebase-messaging:26.0.2")
    // Routes that follow real paths, worked out on the phone: BRouter's routing core (MIT), copied
    // into android/brouter (docs/adr/0010-routing-engine.md).
    implementation(project(":brouter"))
    // Unit tests of plain Kotlin on the computer (src/test). Test only, not in the app: JUnit 4,
    // Eclipse Public License 1.0.
    testImplementation("junit:junit:4.13.2")
    // Health Connect (HealthConnectBridge.kt): reading workouts other apps wrote there. AndroidX,
    // Apache-2.0; the coroutines it runs on are Apache-2.0 too. docs/dependencies.md.
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    // Passkeys (ADR 0012): Credential Manager, with Google Play services for Android 13 and older
    // in the Play build only (the F-Droid build uses passkey providers on Android 14 and newer).
    implementation("androidx.credentials:credentials:1.6.0")
    "playImplementation"("androidx.credentials:credentials-play-services-auth:1.6.0")
    // Home-screen widgets (ADR 0015): Jetpack Glance, AndroidX, Apache-2.0. Resizable layouts,
    // real text and Material 3 buttons; draws nothing it is not given (widget_snapshot.dart).
    implementation("androidx.glance:glance-appwidget:1.2.0")
}

// ---- Rust core (waypoint-ffi) -------------------------------------------------------------
// Builds libwaypoint_ffi.so for each ABI with the NDK toolchain and packages it as a JNI lib.
// Cargo is incremental, so this is quick when nothing changed.
val repoRoot = file("../../..")
val cargoHome: String = System.getenv("CARGO_HOME")
    ?: File(System.getProperty("user.home"), ".cargo").canonicalPath
val isWindows = System.getProperty("os.name").lowercase().contains("windows")

data class RustAbi(val abi: String, val triple: String, val clang: String)

val rustAbis = listOf(
    RustAbi("arm64-v8a", "aarch64-linux-android", "aarch64-linux-android24-clang"),
    RustAbi("armeabi-v7a", "armv7-linux-androideabi", "armv7a-linux-androideabi24-clang"),
)

afterEvaluate {
    val ndkDir = android.sdkDirectory.resolve("ndk/${android.ndkVersion}")
    val hostTag = when {
        isWindows -> "windows-x86_64"
        System.getProperty("os.name").lowercase().contains("mac") -> "darwin-x86_64"
        else -> "linux-x86_64"
    }
    val llvmBin = ndkDir.resolve("toolchains/llvm/prebuilt/$hostTag/bin")
    val ext = if (isWindows) ".cmd" else ""
    val exe = if (isWindows) ".exe" else ""

    val tasksPerAbi = rustAbis.map { a ->
        val envTriple = a.triple.replace('-', '_')
        val envUpper = envTriple.uppercase()
        val clang = llvmBin.resolve("${a.clang}$ext").absolutePath
        tasks.register<Exec>("cargoBuild_${a.abi}") {
            workingDir = repoRoot
            environment("CARGO_TARGET_${envUpper}_LINKER", clang)
            environment("CC_$envTriple", clang)
            environment("AR_$envTriple", llvmBin.resolve("llvm-ar$exe").absolutePath)
            // Paths of this computer (the user's home, the checkout) are rewritten in what the
            // library keeps for panic messages, so no build carries the builder's name or
            // folders, and builds on different machines match (reproducible builds).
            environment("CARGO_ENCODED_RUSTFLAGS", listOf(
                "--remap-path-prefix=$cargoHome=/cargo",
                "--remap-path-prefix=${repoRoot.canonicalPath}=/waypoint",
            ).joinToString("\u001F"))
            commandLine("cargo", "build", "-p", "waypoint-ffi", "--target", a.triple, "--release")
        }.also { build ->
            tasks.register<Copy>("copyRust_${a.abi}") {
                dependsOn(build)
                from(repoRoot.resolve("target/${a.triple}/release/libwaypoint_ffi.so"))
                into(layout.buildDirectory.dir("rustJniLibs/${a.abi}"))
            }
        }
    }
    tasks.named("preBuild") {
        dependsOn(rustAbis.map { "copyRust_${it.abi}" })
    }
}

// ---- every ABI a release package ships holds the Rust core ---------------------------------
// Checked after each release APK and app bundle is made: a lib/<abi> folder without
// libwaypoint_ffi.so fails the build (x86_64 was shipped so in the builds of 2026-11-27).
fun checkRustCore(packageFile: File) {
    val abis = mutableSetOf<String>()
    val withCore = mutableSetOf<String>()
    ZipFile(packageFile).use { zip ->
        val entries = zip.entries()
        while (entries.hasMoreElements()) {
            // lib/<abi>/<name>.so in an APK, base/lib/<abi>/<name>.so in an app bundle.
            val parts = entries.nextElement().name.removePrefix("base/").split("/")
            if (parts.size == 3 && parts[0] == "lib" && parts[2].endsWith(".so")) {
                abis.add(parts[1])
                if (parts[2] == "libwaypoint_ffi.so") withCore.add(parts[1])
            }
        }
    }
    if (abis.isEmpty()) throw GradleException("${packageFile.name} holds no native libraries.")
    val missing = abis - withCore
    if (missing.isNotEmpty()) {
        throw GradleException(
            "${packageFile.name} has no libwaypoint_ffi.so for ${missing.joinToString()}.",
        )
    }
}

tasks.configureEach {
    val release = Regex("^(assemble|bundle)(Play|Fdroid)Release$").find(name) ?: return@configureEach
    val bundle = release.groupValues[1] == "bundle"
    val flavor = release.groupValues[2].lowercase()
    val ending = if (bundle) ".aab" else ".apk"
    val folder = layout.buildDirectory.dir(
        if (bundle) "outputs/bundle/${flavor}Release" else "outputs/apk/$flavor/release",
    )
    doLast {
        val made = folder.get().asFile.listFiles()?.filter { it.name.endsWith(ending) }.orEmpty()
        if (made.isEmpty()) throw GradleException("No $ending to check in ${folder.get().asFile}.")
        made.forEach { checkRustCore(it) }
    }
}

// A release build with no release key and no test-build flag stops here, before any work.
gradle.taskGraph.whenReady {
    val wantsRelease = allTasks.any {
        it.project == project &&
            (it.name.startsWith("assemble") || it.name.startsWith("bundle")) &&
            it.name.endsWith("Release")
    }
    val asked = System.getenv("WAYPOINT_TEST_SIGNED") == "1" || System.getenv("WAYPOINT_UNSIGNED") == "1"
    if (wantsRelease && releaseKey.isEmpty() && !asked) {
        throw GradleException(
            "No release key (app/android/key.properties, docs/adr/0011-release-signing.md). " +
                "For a build for the test phones only, set WAYPOINT_TEST_SIGNED=1: it is signed " +
                "with this computer's debug key and must never be published. F-Droid, which signs " +
                "itself: WAYPOINT_UNSIGNED=1.",
        )
    }
}

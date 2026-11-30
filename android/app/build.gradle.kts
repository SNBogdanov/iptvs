import java.util.Properties

plugins {
    id("com.android.application")
    // Kotlin support is now supplied by Flutter's built-in Kotlin (AGP 9+); the
    // legacy org.jetbrains.kotlin.android (KGP) plugin is intentionally not applied.
    // The Compose compiler plugin still has to be applied for the native player's
    // Jetpack Compose controls (it hooks into AGP's built-in Kotlin compilation).
    id("org.jetbrains.kotlin.plugin.compose")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

/**
 * Android `versionCode` derived from the version **name** (`1.0.1` → 1_000_001).
 *
 * One number for every build of a version — debug, release, split or not, from
 * any machine — so the upgrade rules stay trivial: a newer version is always a
 * higher code, an iteration build of the same version replaces the installed
 * one, and Android never sees a downgrade. Flutter's own `versionCode`
 * (`--build-number`/`+N`) is deliberately ignored, because two build paths
 * producing different codes for the same version is exactly what broke in-place
 * updates (`--split-per-abi` adds an ABI offset — the release pipeline disables
 * it with `-Pforce-version-code-ignoring-abi=true`; CI's `run_number` is
 * unrelated to the version). Patch and minor are capped at 999 so the fields
 * cannot collide; a version that does not fit fails the build instead of reusing
 * a code.
 */
fun versionCodeFromName(name: String): Int {
    val parts = name.split('.', '-', '+')
    val major = parts.getOrNull(0)?.toIntOrNull() ?: 0
    val minor = parts.getOrNull(1)?.toIntOrNull() ?: 0
    val patch = parts.getOrNull(2)?.toIntOrNull() ?: 0
    require(major in 0..2100 && minor in 0..999 && patch in 0..999) {
        "Version '$name' does not fit the versionCode scheme " +
            "(major 0..2100, minor 0..999, patch 0..999)."
    }
    return major * 1_000_000 + minor * 1_000 + patch
}

val releaseSigningEnvironment = mapOf(
    "IPTVS_ANDROID_KEYSTORE_PATH" to System.getenv("IPTVS_ANDROID_KEYSTORE_PATH"),
    "IPTVS_ANDROID_KEYSTORE_PASSWORD" to System.getenv("IPTVS_ANDROID_KEYSTORE_PASSWORD"),
    "IPTVS_ANDROID_KEY_ALIAS" to System.getenv("IPTVS_ANDROID_KEY_ALIAS"),
    "IPTVS_ANDROID_KEY_PASSWORD" to System.getenv("IPTVS_ANDROID_KEY_PASSWORD"),
)
val releaseTaskRequested = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
val missingReleaseSigningValues = releaseSigningEnvironment
    .filterValues { it.isNullOrBlank() }
    .keys
val releaseSigningConfigured = missingReleaseSigningValues.isEmpty()

/**
 * Optional local key for local test installs, in the shape Tremotesf uses
 * (`android/keystore.properties` + a gitignored keystore). It is only consulted
 * when the CI environment variables are absent; CI keeps the env-only rule, and
 * a key from this file must never be used for a published build.
 */
val localKeystoreProperties = rootProject.file("keystore.properties")
    .takeIf { it.isFile }
    ?.let { file ->
        Properties().apply {
            file.inputStream().use { load(it) }
        }
    }
    ?.takeIf { properties ->
        listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
            .all { !properties.getProperty(it).isNullOrBlank() }
    }
val localSigningConfigured = localKeystoreProperties != null

if (releaseTaskRequested && !releaseSigningConfigured && !localSigningConfigured) {
    throw GradleException(
        "Release signing is not configured. Missing environment variables: " +
            missingReleaseSigningValues.sorted().joinToString(", "),
    )
}

android {
    namespace = "com.gchofficial.iptvs"
    // Deliberately ahead of `flutter.compileSdkVersion` (36 on Flutter 3.44.5).
    // androidx.core 1.19.0+ requires consumers to compile against 37, and raising
    // compileSdk is the intended response to `checkAarMetadata` rather than a
    // workaround: it only selects which android.jar we compile against. Runtime
    // behaviour is `targetSdk` (still Flutter's) and device reach is `minSdk` —
    // neither moves here. Flutter lists API 37 as supported for deployment
    // (CI-tested only to 36), so this is supported-but-less-travelled, not
    // unsupported. Drop the override once flutter.compileSdkVersion reaches 37.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // The application ID is the app's stable public identity (and what the
        // system reports as the package name, e.g. in an HDMI-info overlay).
        //
        // This is **this fork's** identity. The upstream app publishes as
        // `com.gchofficial.iptvs.player` (Google Play) and `...player.direct`
        // (outside-Play), so this build is a *different* app to Android: it does
        // not update those installs, and they do not update it. The Kotlin
        // `namespace` below stays upstream's package name on purpose — renaming
        // the code package is a separate, much larger change that buys nothing at
        // runtime.
        applicationId = "io.github.snbogdanov.iptvs"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // libmpv (dev.jdtech.mpv:libmpv) requires API 26+; this also matches the
        // HDR window color-mode API used by the native player.
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        // Derived from the name, not from Flutter's counter — see
        // `versionCodeFromName`: one code per version, for every build path.
        versionCode = versionCodeFromName(flutter.versionName)
        versionName = flutter.versionName
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("development") {
            dimension = "distribution"
            applicationIdSuffix = ".dev"
        }
        create("githubDirect") {
            dimension = "distribution"
            applicationIdSuffix = ".direct"
        }
    }

    signingConfigs {
        // This fixed public key is for explicitly non-distributable debug builds.
        // Release builds never fall back to it.
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        if (releaseSigningConfigured) {
            create("release") {
                storeFile = file(releaseSigningEnvironment.getValue("IPTVS_ANDROID_KEYSTORE_PATH")!!)
                storePassword = releaseSigningEnvironment.getValue("IPTVS_ANDROID_KEYSTORE_PASSWORD")
                keyAlias = releaseSigningEnvironment.getValue("IPTVS_ANDROID_KEY_ALIAS")
                keyPassword = releaseSigningEnvironment.getValue("IPTVS_ANDROID_KEY_PASSWORD")
            }
        } else if (localSigningConfigured) {
            create("release") {
                val local = localKeystoreProperties!!
                storeFile = rootProject.file(local.getProperty("storeFile"))
                storePassword = local.getProperty("storePassword")
                keyAlias = local.getProperty("keyAlias")
                keyPassword = local.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // A release task fails during configuration when any required value
            // is absent, so no distributable APK can silently use the debug key.
            signingConfig = signingConfigs.findByName("release")
        }
        debug {
            // **Debug builds carry the release signature** when it is available.
            // The point is one installation per phone: an iteration build then
            // replaces the released app in place (same package, same signer)
            // instead of appearing beside it as a second copy. Without the key —
            // PR CI, or a machine with no `keystore.properties` — Gradle's
            // committed public debug keystore keeps working as before.
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
        }
    }

    buildFeatures {
        // Jetpack Compose powers the native HDR player's control overlay.
        compose = true
        // Generates BuildConfig.DEBUG, used to no-op the native player's debug-only
        // lifecycle counters (player/DebugCounters.kt) and integration-test soak
        // auto-close in release builds.
        buildConfig = true
    }

    packaging {
        jniLibs {
            // Both media_kit and dev.jdtech.mpv ship libmpv.so. We need the
            // dev.jdtech build (libplacebo / gpu-next) for Dolby Vision; as a direct
            // dependency it precedes the transitive media_kit one in the merge, so
            // pickFirst keeps ours. (libc++_shared can likewise appear twice.)
            pickFirsts += setOf("**/libmpv.so", "**/libc++_shared.so")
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
    // Declared explicitly because this module imports it directly — FileProvider
    // (`MainActivity`) and the WindowCompat/WindowInsetsControllerCompat edge-to-edge
    // APIs (`HdrPlayerActivity`). It also arrives transitively via media3/activity/
    // compose, and Gradle resolves to the highest request, so pinning here sets a
    // floor rather than overriding those; it just stops a direct source dependency
    // from resting on someone else's transitive graph.
    //
    // 1.19.0+ requires consumers to compile against API 37, which is why
    // `compileSdk` above is pinned to 37 rather than inherited. If that override
    // is ever reverted, this must go back to 1.18.0 or the build fails
    // `checkAarMetadata`. `androidx.core:core-ktx` is version-aligned with this
    // and follows automatically — it appears in that failure alongside `core`.
    implementation("androidx.core:core:1.19.1")

    // ExoPlayer/Media3 is the DEFAULT native-player engine: MediaCodec hardware
    // decode feeding a SurfaceView gives true HDR (HDR10/HDR10+/HLG/DV-P8) with the
    // compositor switching the panel into HDR — something mpv's GL render path can't
    // do on Android.
    implementation("androidx.media3:media3-exoplayer:1.11.1")
    implementation("androidx.media3:media3-exoplayer-hls:1.11.1")
    implementation("androidx.media3:media3-ui:1.11.1")
    // An OkHttp data source, for the one thing the stock HttpURLConnection one
    // cannot do: fetch a **stream** through the user's proxy (Settings -> Proxy,
    // per content kind). Media/API traffic from Dart has its own override.
    implementation("androidx.media3:media3-datasource-okhttp:1.11.1")

    // libmpv (gpu-next / libplacebo) is the FALLBACK engine, used only when ExoPlayer
    // can't decode the video track — chiefly Dolby Vision Profile 5 (single-layer, no
    // HDR10 base) on non-DV hardware (e.g. Samsung Galaxy), which mpv software-reshapes
    // and tone-maps. Bundles the JNI wrapper (package `dev.jdtech.mpv`) + prebuilt
    // native libs; no NDK build.
    //
    // Vendored, libdovi-enabled build (libplacebo with Dolby Vision RPU reshaping) —
    // the stock `dev.jdtech.mpv:libmpv:1.0.0` is built WITHOUT libdovi, so DV P5
    // renders green/magenta. Built from a fork of libmpv-android; see
    // `libs/README.md` + `libs/fork/` for the recipe. The .aar is git-ignored (large).
    implementation(files("libs/libmpv-dovi.aar"))

    // Jetpack Compose for the native HDR player's control overlay. The BOM keeps
    // the androidx.compose.* artifacts on a single, mutually-compatible version.
    val composeBom = platform("androidx.compose:compose-bom:2026.09.00")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.0")

    testImplementation("junit:junit:4.13.2")
}

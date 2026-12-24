plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Phase 2.2 local tracking test: PHASE22_NO_FIREBASE=1 on a DEBUG-only build gives the separate .phase22 package and skips the
// Google Services plugin (its google-services.json has no client for that package; push is then unavailable, which the app
// already tolerates). Any non-debug task with the flag set is refused, so release / normal builds can never be affected.
val phase22TestBuild: Boolean = run {
    if (System.getenv("PHASE22_NO_FIREBASE") != "1") return@run false
    val tasks = gradle.startParameter.taskNames
    if (tasks.isEmpty() || tasks.any { !it.contains("Debug") }) {
        throw GradleException("PHASE22_NO_FIREBASE=1 is allowed only for debug builds (requested: $tasks)")
    }
    true
}

android {
    namespace = "com.example.signage_recce"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.signage_recce"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        debug {
            // Phase 2.2 local test build only (PHASE22_NO_FIREBASE=1): installs next to the normal app as
            // com.example.signage_recce.phase22. Without the flag the debug build is unchanged.
            if (phase22TestBuild) applicationIdSuffix = ".phase22"
        }
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

// Firebase (push) is configured only when the project's google-services.json is present. Without it the app builds and runs
// normally; push is simply unavailable (the app guards Firebase.initializeApp).
if (file("google-services.json").exists() && !phase22TestBuild) {
    apply(plugin = "com.google.gms.google-services")
}

dependencies {
    // ARCore SDK for Camera AR (AR Optional: devices without ARCore still run
    // the app; availability is checked at runtime). 1.54.0: minSdk 23,
    // targetSdk 36 – matches the installed Android platform (≤ 36.1).
    implementation("com.google.ar:core:1.54.0")

    // Test-only: JVM unit tests for the Phase 2 GPS proof-of-concept state machine (no effect on the shipped app).
    testImplementation("junit:junit:4.13.2")
    // Test-only: a real org.json for JVM unit tests of the tracking queue files (the Android stub throws). Already in the local Gradle
    // cache; not part of the shipped app (Android provides org.json itself).
    testImplementation("org.json:json:20180813")
}

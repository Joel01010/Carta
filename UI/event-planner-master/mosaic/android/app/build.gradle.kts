import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: read the upload key from android/key.properties (never committed;
// see key.properties.example). https://docs.flutter.dev/deployment/android#sign-the-app
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
fun keystoreProperty(name: String): String =
    keystoreProperties.getProperty(name)?.takeIf { it.isNotBlank() }
        ?: throw GradleException("android/key.properties is missing '$name'.")

// Google Play requires targetSdk 36 (Android 16) for new apps and updates from 31 Aug 2026.
// maxOf() keeps this correct even on Flutter versions whose defaults are lower.
val playMinTargetSdk = 36

android {
    namespace = "com.joel01010.carta"
    compileSdk = maxOf(flutter.compileSdkVersion, playMinTargetSdk)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.joel01010.carta"
        // Flutter's default minSdk (24 on current Flutter) satisfies supabase_flutter and
        // powersync. If a plugin later reports a higher minimum, raise it here.
        minSdk = flutter.minSdkVersion
        targetSdk = maxOf(flutter.targetSdkVersion, playMinTargetSdk)
        // Both come from `version:` in pubspec.yaml (name+code).
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperty("keyAlias")
                keyPassword = keystoreProperty("keyPassword")
                storeFile = file(keystoreProperty("storeFile"))
                storePassword = keystoreProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                // Local-only fallback so `flutter run --release` / `flutter build apk` still
                // work without the upload key. `bundleRelease` (the Play upload) is blocked
                // below, so a debug-signed bundle can never be produced.
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

// Without the upload key: refuse to build the Play bundle (`flutter build appbundle`), and
// warn loudly when a release APK is built with the debug-key fallback.
gradle.taskGraph.whenReady {
    if (!hasReleaseKeystore) {
        if (hasTask("${project.path}:bundleRelease")) {
            throw GradleException(
                "Cannot build a release app bundle: android/key.properties is missing. " +
                    "Create an upload keystore and key.properties (see android/key.properties.example)."
            )
        }
        if (hasTask("${project.path}:assembleRelease")) {
            logger.warn(
                "WARNING: android/key.properties not found. This release APK is signed with " +
                    "the DEBUG key: fine for local testing, NOT publishable."
            )
        }
    }
}

flutter {
    source = "../.."
}

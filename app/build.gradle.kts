plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// CI passes -PversionName=<datetime> -PversionCode=<int> for release builds; local/dev
// builds fall back to fixed placeholder values.
val appVersionName = (project.findProperty("versionName") as String?) ?: "0.0.0-dev"
val appVersionCode = (project.findProperty("versionCode") as String?)?.toIntOrNull() ?: 1
// -PappIdSuffix=.dev -PappLabel="Oath Strong Dev": the dev build installs alongside the real app.
val appIdSuffix = (project.findProperty("appIdSuffix") as String?) ?: ""
val appLabel = (project.findProperty("appLabel") as String?) ?: "@string/app_name"

android {
    namespace = "com.ewaldmire.osmride"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.ewaldmire.osmride"
        minSdk = 26
        targetSdk = 35
        versionCode = appVersionCode
        versionName = appVersionName
        manifestPlaceholders["appLabel"] = appLabel
        // The Godot engine library ships native code for 4 ABIs (~75 MB each); phones are arm64,
        // x86_64 is for the emulator.
        // -Pabis=arm64-v8a for phone-only builds (CI); the default also runs on the emulator.
        val abis = (project.findProperty("abis") as String?) ?: "arm64-v8a,x86_64"
        ndk { abiFilters += abis.split(",").map { it.trim() } }
    }

    signingConfigs {
        // Committed (not secret — standard debug credentials) so every CI run signs release
        // builds with the same key. Without this, AGP's implicit "debug" signingConfig falls
        // back to auto-generating ~/.android/debug.keystore, which on GitHub Actions' ephemeral
        // runners means a fresh random key every run — Android then refuses to install a build
        // as an "update" over one signed with a different key (Obtainium: failureConflict).
        create("ciRelease") {
            storeFile = rootProject.file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("ciRelease")
            applicationIdSuffix = appIdSuffix
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        debug {
            applicationIdSuffix = ".debug"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
        jniLibs {
            // MapLibre and Godot both bundle libc++_shared.so
            pickFirsts += "**/libc++_shared.so"
        }
    }

    androidResources {
        noCompress += "pck"   // Godot reads the pack directly from the APK
    }

    lint {
        // Personal test build, not a Play Store release: don't let lint (e.g. permission-check
        // data-flow warnings around BLE/notification calls that are gated earlier at runtime)
        // fail the CI build.
        checkReleaseBuilds = false
        abortOnError = false
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.4")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.4")
    implementation("androidx.lifecycle:lifecycle-service:2.8.4")
    implementation("androidx.activity:activity-compose:1.9.1")

    val composeBom = platform("androidx.compose:compose-bom:2024.09.00")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.navigation:navigation-compose:2.7.7")

    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")

    // osmdroid was considered but is archived (last release Aug 2024, no further updates);
    // MapLibre Native is the actively maintained fork of Mapbox GL Native.
    implementation("org.maplibre.gl:android-sdk:13.4.1")

    // 3D ride view: the Godot engine as a library, same version as the ride3d/ project.
    implementation("org.godotengine:godot:4.7.2.stable")
    implementation("androidx.fragment:fragment-ktx:1.8.6")

    debugImplementation("androidx.compose.ui:ui-tooling")
}

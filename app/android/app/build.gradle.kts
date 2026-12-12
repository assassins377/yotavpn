plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val coreAar = file("libs/yotacore.aar")

android {
    namespace = "io.yotavpn.yotavpn"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "io.yotavpn.yotavpn"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The real core bridge is compiled only when the gomobile AAR exists
    // (make -C core android). Otherwise a stub keeps the APK buildable.
    sourceSets {
        getByName("main") {
            java.srcDir(if (coreAar.exists()) "src/withCore/kotlin" else "src/noCore/kotlin")
        }
    }

    packaging {
        // Compress native libs inside the APK (libgojni.so is ~45 MB): much smaller download.
        jniLibs { useLegacyPackaging = true }
    }

    buildTypes {
        release {
            // Debug signing is fine for test builds; use a real keystore for publishing.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    if (coreAar.exists()) implementation(files(coreAar))
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}

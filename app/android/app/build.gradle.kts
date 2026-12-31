import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Optional owner keystore. Never commit key.properties or the keystore.
// A stable release fails without it. A preview build may use the debug key
// only when YOTAVPN_PREVIEW=true or -Pyotavpn.preview=true is set explicitly.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.isFile
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

fun keystoreProperty(name: String): String {
    val value = keystoreProperties.getProperty(name)?.trim().orEmpty()
    if (value.isEmpty()) error("key.properties is missing $name")
    return value
}

val coreAar = file("libs/yotacore.aar")
val previewRequested = providers.gradleProperty("yotavpn.preview").orNull == "true" ||
    System.getenv("YOTAVPN_PREVIEW") == "true"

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

    if (hasReleaseKeystore) {
        signingConfigs {
            create("release") {
                keyAlias = keystoreProperty("keyAlias")
                keyPassword = keystoreProperty("keyPassword")
                storePassword = keystoreProperty("storePassword")
                // Path is relative to this module (android/app), or absolute.
                storeFile = file(keystoreProperty("storeFile"))
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else if (previewRequested) {
                signingConfigs.getByName("debug")
            } else {
                null
            }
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
    implementation("androidx.core:core:1.16.0")
    if (coreAar.exists()) implementation(files(coreAar))
    testImplementation("junit:junit:4.13.2")
}

tasks.configureEach {
    if (name == "assembleRelease" || name == "bundleRelease") {
        doFirst {
            if (!hasReleaseKeystore && !previewRequested) {
                throw GradleException(
                    "Stable release is not signed with the debug key. Add key.properties, or set YOTAVPN_PREVIEW=true for an explicitly marked preview.",
                )
            }
        }
    }
}

flutter {
    source = "../.."
}

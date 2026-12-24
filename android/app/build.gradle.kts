import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.tabou.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    val keyFile = rootProject.file("key.properties")
    if (keyFile.exists()) {
        val key = Properties().apply { keyFile.inputStream().use { load(it) } }
        signingConfigs.create("release") {
            storeFile = rootProject.file(key.getProperty("storeFile"))
            storePassword = key.getProperty("storePassword")
            keyAlias = key.getProperty("keyAlias")
            keyPassword = key.getProperty("keyPassword")
        }
    }

    defaultConfig {
        applicationId = "dev.tabou.app"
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

    buildTypes {
        release {
            // Unsigned unless android/key.properties exists; see README.
            signingConfig = signingConfigs.findByName("release")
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

// The environment is an app of its own, installed from Tabou's settings, so
// its APK travels inside. Only a signed one: Android refuses any other.
val sandboxApk = layout.buildDirectory.dir("sandboxApk")
val bundleSandbox = tasks.register<Sync>("bundleSandbox") {
    dependsOn(":sandbox:assembleRelease")
    from(project(":sandbox").layout.buildDirectory.dir("outputs/apk/release")) {
        include("sandbox-release.apk")
        rename { "sandbox.apk" }
    }
    into(sandboxApk)
}
android.sourceSets["main"].assets.srcDir(sandboxApk.get().asFile)
tasks.matching { (it.name.startsWith("merge") && it.name.endsWith("Assets")) || "Lint" in it.name || it.name.startsWith("lint") }
    .configureEach { dependsOn(bundleSandbox) }

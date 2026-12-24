import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// The phone needs arm64-v8a only; add x86_64 to try it in an emulator:
// ORG_GRADLE_PROJECT_sandboxAbis=arm64-v8a,x86_64
val abis = (findProperty("sandboxAbis") as String? ?: "arm64-v8a").split(",")
val targets = mapOf("arm64-v8a" to "aarch64-linux-android26", "x86_64" to "x86_64-linux-android26")

android {
    namespace = "dev.tabou.sandbox"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "dev.tabou.sandbox"
        minSdk = 26
        targetSdk = 36
        // Raise together with SandboxPlugin.VERSION in the app.
        versionCode = 1
        versionName = "1.0.0"
        ndk { abiFilters += abis }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    packaging {
        jniLibs {
            // proot is a program: it must lie on disk as a file, unchanged.
            useLegacyPackaging = true
            keepDebugSymbols += "**/*.so"
        }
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
    buildTypes {
        release {
            // Must be the key of Tabou itself, or the two refuse each other.
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

val prootDir = layout.buildDirectory.dir("proot")
val ndk = extensions.getByType<com.android.build.api.variant.ApplicationAndroidComponentsExtension>()
    .sdkComponents.ndkDirectory

val buildProot = tasks.register("buildProot") {
    inputs.dir("src/main/cpp")
    inputs.file("build-proot.sh")
    inputs.property("abis", abis)
    outputs.dir(prootDir)
    val script = file("build-proot.sh")
    doLast {
        val tools = ndk.get().asFile.resolve("toolchains/llvm/prebuilt").listFiles()!!.single().resolve("bin")
        for (abi in abis) {
            val process = ProcessBuilder("sh", script.path, prootDir.get().asFile.resolve(abi).path)
                .redirectErrorStream(true)
                .apply {
                    environment()["CC"] = "$tools/${targets.getValue(abi)}-clang"
                    environment()["AR"] = "$tools/llvm-ar"
                    environment()["STRIP"] = "$tools/llvm-strip"
                    environment()["READELF"] = "$tools/llvm-readelf"
                }
                .start()
            val log = process.inputStream.bufferedReader().readText()
            check(process.waitFor() == 0) { "proot for $abi:\n$log" }
        }
    }
}

android.sourceSets["main"].jniLibs.srcDir(prootDir.get().asFile)
tasks.matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }
    .configureEach { dependsOn(buildProot) }

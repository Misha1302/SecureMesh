import java.nio.file.Files
import java.nio.file.StandardCopyOption

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseStore = providers.environmentVariable("SECUREMESH_SIGNING_STORE")
val debugNativeDir = layout.buildDirectory.dir("generated/securemesh/debug/jniLibs")
val releaseNativeDir = layout.buildDirectory.dir("generated/securemesh/release/jniLibs")

// Set only for a distribution whose signing certificate is associated with this RP.
val passkeyRp = providers.environmentVariable("SECUREMESH_PASSKEY_RP_ID").orElse("").get()
require(passkeyRp.isEmpty() || (passkeyRp.length <= 253 && passkeyRp.split('.').size >= 2 &&
    passkeyRp.split('.').all { it.matches(Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")) })) {
    "SECUREMESH_PASSKEY_RP_ID requires a lower-case DNS domain"
}
dependencies {
    implementation("androidx.credentials:credentials:1.6.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.6.0")
}

android {
    buildFeatures { resValues = true }
    testBuildType = "release"
    sourceSets.getByName("debug").jniLibs.srcDir(debugNativeDir.get().asFile)
    sourceSets.getByName("release").jniLibs.srcDir(releaseNativeDir.get().asFile)

    signingConfigs {
        if (releaseStore.isPresent) {
            create("distribution") {
                storeFile = file(releaseStore.get())
                storePassword = providers.environmentVariable("SECUREMESH_STORE_PASSWORD").get()
                keyAlias = providers.environmentVariable("SECUREMESH_KEY_ALIAS").get()
                keyPassword = providers.environmentVariable("SECUREMESH_KEY_PASSWORD").get()
            }
        }
    }

    namespace = "com.example.securemesh_client"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        resValue("string", "passkey_rp_id", passkeyRp)
        val statements = if (passkeyRp.isEmpty()) "[]" else
            """[{"include":"https://$passkeyRp/.well-known/assetlinks.json"}]"""
        resValue("string", "asset_statements", statements.replace("\"", "\\\""))
        testInstrumentationRunner = "com.example.securemesh_client.BiometricFallbackInstrumentation"
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.securemesh_client"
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
            signingConfig = signingConfigs.findByName("distribution")
            testProguardFile("instrumentation-rules.pro")
            proguardFile("biometric-bridge.pro")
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


// Build against the same Android NDK and minimum API level as Flutter.
// Keep generated binaries in Gradle's build directory, outside source control.
val supportedAbis = mapOf(
    "android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x64" to "x86_64"
)
val requestedAbis = providers.gradleProperty("target-platform").orNull
    ?.split(",")?.map(supportedAbis::getValue) ?: supportedAbis.values.toList()

fun registerCryptoTask(name: String, output: File, abis: List<String>) = tasks.register<Exec>(name) {
    val crate = rootProject.file("../../../src/key_directory")
    val core = rootProject.file("../../../src/crypto_core")
    val staging = File(output.parentFile, "${output.name}-cargo")
    inputs.dir(crate.resolve("src"))
    inputs.dir(crate.resolve("vendor"))
    inputs.dir(core.resolve("src"))
    inputs.files(crate.resolve("Cargo.toml"), crate.resolve("Cargo.lock"),
        core.resolve("Cargo.toml"), core.resolve("Cargo.lock"))
    outputs.dir(output)
    // Re-run cargo-ndk for NDK/toolchain changes. Never accept a stale core-only
    // library, or package two cores with distinct in-process unlock registries.
    outputs.upToDateWhen { false }
    workingDir(crate)
    setEnvironment(environment.filterKeys { !it.startsWith("SECUREMESH_") })
    environment("ANDROID_NDK_HOME", androidComponents.sdkComponents.ndkDirectory.get().asFile)
    // The dependency graph differs from standalone crypto_core. Its Cargo
    // outputs must never share a target directory with that graph.
    environment("CARGO_TARGET_DIR", layout.buildDirectory.dir("cargo-key-directory").get().asFile)
    commandLine(listOf("cargo", "ndk") + abis.flatMap { listOf("-t", it) } + listOf(
        "--platform", android.defaultConfig.minSdk.toString(), "-o", staging.absolutePath,
        "build", "--locked", "--release", "--lib"))
    doFirst {
        project.delete(staging, output)
    }
    doLast {
        // Validate every requested ABI before publishing any jniLibs directory.
        val packaged = File(output.parentFile, "${output.name}-complete")
        project.delete(packaged)
        for (abi in abis) {
            val source = File(staging, "$abi/libsecuremesh_key_directory.so")
            require(source.isFile && source.length() > 4) { "Missing combined native library: $abi" }
            source.inputStream().use { input ->
                require(input.readNBytes(4).contentEquals(byteArrayOf(0x7f, 0x45, 0x4c, 0x46))) {
                    "Invalid combined native ELF: $abi"
                }
            }
            val destination = File(packaged, "$abi/libsecuremesh_crypto.so")
            destination.parentFile.mkdirs()
            source.copyTo(destination, overwrite = false)
        }
        Files.move(packaged.toPath(), output.toPath(), StandardCopyOption.ATOMIC_MOVE)
    }
}
val buildReleaseCrypto = registerCryptoTask("buildReleaseCrypto", releaseNativeDir.get().asFile, supportedAbis.values.toList())
val buildDebugCrypto = registerCryptoTask("buildDebugCrypto", debugNativeDir.get().asFile, requestedAbis)
tasks.matching { it.name == "preDebugBuild" }.configureEach { dependsOn(buildDebugCrypto) }
tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(buildReleaseCrypto) }

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// The Rust library and its Kotlin bindings come from scripts/build-android-lib.sh (out/android).
// The fixture is the backend's public strk20-transfer.pie.zip (path in pins.json); copy it to
// app/src/main/assets/ by hand or point SNIP36_FIXTURE at it. Neither is committed.
val outDir: File = rootDir.resolve("../../out/android")
// The executor library, from scripts/build-android-executor.sh.
val executorDir: File = rootDir.resolve("../../out/android-executor")
val fixtureSource: String? = System.getenv("SNIP36_FIXTURE")
val fixtureDir = layout.buildDirectory.dir("generated/fixture")
// The stock proof hash of the bundled fixture comes from pins.json, the single source of it.
val stockTransferSha256: String = Regex("\"strk20-transfer\":\\s*\"([0-9a-f]{64})\"")
    .find(rootDir.resolve("../../pins.json").readText())?.groupValues?.get(1)
    ?: error("pins.json has no strk20-transfer proof hash")

val copyFixture by tasks.registering(Copy::class) {
    onlyIf("SNIP36_FIXTURE is set") { fixtureSource != null }
    from(fixtureSource ?: "")
    into(fixtureDir)
    rename { "strk20-transfer.pie.zip" }
}

android {
    namespace = "org.snip36.proverspike"
    compileSdk = 37

    defaultConfig {
        applicationId = "org.snip36.proverspike"
        minSdk = 28
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
        ndk { abiFilters += listOf("arm64-v8a") }
        buildConfigField("String", "EXPECTED_TRANSFER_SHA256", "\"$stockTransferSha256\"")
    }

    buildTypes {
        release {
            // The spike is a measurement tool; no shrinking so the stack traces stay readable.
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    sourceSets["main"].kotlin.directories += outDir.resolve("kotlin").path
    sourceSets["main"].jniLibs.directories += outDir.resolve("jniLibs").path
    sourceSets["main"].kotlin.directories += executorDir.resolve("kotlin").path
    sourceSets["main"].jniLibs.directories += executorDir.resolve("jniLibs").path
    sourceSets["main"].assets.directories += fixtureDir.get().asFile.path

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
}

tasks.named("preBuild") { dependsOn(copyFixture) }

dependencies {
    // UniFFI's Kotlin runtime calls the Rust library through JNA.
    implementation("net.java.dev.jna:jna:5.19.1@aar")
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
}

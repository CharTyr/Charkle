import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
    alias(libs.plugins.kotlin.serialization)
}

val supportedNativeAbis = rootProject.file("gradle/native-abis.txt").readLines()
    .filter(String::isNotBlank)
val nativeAbis = providers.environmentVariable("CHARKLE_ANDROID_ABIS").orNull
    ?.trim()?.takeIf(String::isNotEmpty)?.split(Regex("\\s+")) ?: supportedNativeAbis
require(nativeAbis.all(supportedNativeAbis::contains)) { "Unsupported Android ABI: $nativeAbis" }

val nativeLibraries = nativeAbis.map { layout.projectDirectory.file("src/main/jniLibs/$it/libcharkle_android_ffi.so") }
val verifyCharkleNativeLibraries = tasks.register("verifyCharkleNativeLibraries") {
    val libraries = nativeLibraries.map { it.asFile }
    inputs.files(libraries)
    doLast {
        val missing = libraries.filter { !it.isFile || it.length() == 0L }
        check(missing.isEmpty()) {
            "Missing Charkle native libraries: ${missing.map { it.parentFile.name }}. Run android/scripts/build-rust-android.sh with the same CHARKLE_ANDROID_ABIS."
        }
    }
}

tasks.named("preBuild") { dependsOn(verifyCharkleNativeLibraries) }

android {
    namespace = "com.charkle.android"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.charkle.android"
        minSdk = 26
        targetSdk = 36
        versionCode = 2
        versionName = "1.6.0"

        ndk {
            abiFilters += nativeAbis
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    val composeBom = platform(libs.androidx.compose.bom)
    implementation(composeBom)

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.browser)
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.exoplayer.dash)
    implementation(libs.androidx.media3.exoplayer.hls)
    implementation(libs.androidx.media3.ui)
    implementation(libs.androidx.media3.ui.compose)
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.androidx.glance.appwidget)
    implementation(libs.androidx.glance.material3)

    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.animation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.adaptive.nav)
    implementation(libs.androidx.compose.material.icons.extended)

    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)

    implementation(libs.coil.compose)
    implementation(libs.coil.svg)
    implementation(libs.coil.gif)

    implementation("net.java.dev.jna:jna:${libs.versions.jna.get()}@aar")

    debugImplementation(libs.androidx.compose.ui.tooling)
    testImplementation(libs.junit)
}

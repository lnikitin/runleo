// Walks through the finished app on an emulator like a user. It is an app of its own, so what it tests is exactly what
// people get.
plugins {
    id("com.android.application")
}

android {
    namespace = "io.github.lnikitin.asterleo.uitest"
    compileSdk { version = release(37) { minorApiLevel = 1 } }

    defaultConfig {
        applicationId = "io.github.lnikitin.asterleo.uitest"
        minSdk = 26
        targetSdk = 37
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The other device of the user has the same data and sync as the app.
    sourceSets["main"].kotlin.directories.add("../app/src/main/kotlin/io/github/lnikitin/asterleo/core")
}

kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    implementation("com.google.zxing:core:3.5.3")
    implementation("androidx.test:runner:1.7.0")
    implementation("androidx.test.ext:junit:1.3.0")
    implementation("androidx.test.uiautomator:uiautomator:2.4.1")
}

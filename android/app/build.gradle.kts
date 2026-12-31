import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// The file with the signing key is made by .github/workflows/android.yml or by hand.
val key = Properties().apply {
    rootProject.file("key.properties").takeIf { it.exists() }?.inputStream()?.use(::load)
}

android {
    namespace = "io.github.lnikitin.asterleo"
    compileSdk { version = release(37) { minorApiLevel = 1 } }

    defaultConfig {
        applicationId = "io.github.lnikitin.asterleo"
        minSdk = 26
        targetSdk = 37
        versionCode = (findProperty("buildNumber") as String?)?.toInt() ?: 1
        versionName = "2.0.0"
        // Address of the public service. Empty in builds for self-hosting: the app then asks for the address.
        buildConfigField("String", "SERVER", "\"${findProperty("server") ?: ""}\"")
        // How the app finds a server that has moved, and the page with new versions
        val service = providers.fileContents(rootProject.layout.projectDirectory.file("../design/service.json")).asText.get()
        buildConfigField("String", "SERVICE", "\"" + service.replace("\\", "\\\\").replace("\"", "\\\"").replace(Regex("\\s*\\n\\s*"), "") + "\"")
    }

    androidResources {
        localeFilters += listOf("en", "ru", "uz")
    }

    signingConfigs {
        if (key.isNotEmpty()) create("release") {
            storeFile = rootProject.file(key.getProperty("storeFile"))
            storePassword = key.getProperty("storePassword")
            keyAlias = key.getProperty("keyAlias")
            keyPassword = key.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }
    testBuildType = "release"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // The pictures of the themes are shared with the app for Windows.
    sourceSets["main"].assets.directories.add("../../design/assets")

    lint {
        disable += "MissingTranslation"
        warningsAsErrors = false
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
        optIn.addAll(
            "androidx.compose.foundation.ExperimentalFoundationApi",
            "androidx.compose.foundation.layout.ExperimentalLayoutApi",
            "androidx.compose.material3.ExperimentalMaterial3Api",
            "androidx.compose.material3.ExperimentalMaterial3ExpressiveApi",
        )
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.navigation3:navigation3-ui:1.2.2")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.1")
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("androidx.core:core-remoteviews:1.1.0")
    implementation("androidx.profileinstaller:profileinstaller:1.4.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    implementation("com.google.zxing:core:3.6.0") // draws and reads QR codes
    implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
    implementation("com.google.firebase:firebase-messaging") // see Push.kt

    testImplementation("junit:junit:4.13.2")
}

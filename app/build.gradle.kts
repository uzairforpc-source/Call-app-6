import java.util.Base64

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "com.trrn.relay"
    compileSdk = 35
    buildToolsVersion = "35.0.0"

    defaultConfig {
        applicationId = "com.trrn.relay"
        minSdk = 26
        targetSdk = 34
        versionCode = 38
        versionName = "3.0.7"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    val envKeystorePath = System.getenv("TRRN_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }
    val primaryKeystoreFile = file(envKeystorePath ?: "signing/trrn-debug.p12")
    val b64KeystoreFile = file("signing/trrn-debug.p12.b64")
    val sharedKeystoreFile = if (primaryKeystoreFile.exists()) {
        primaryKeystoreFile
    } else if (b64KeystoreFile.exists()) {
        val decodedFile = layout.buildDirectory.file("signing/trrn-debug.p12").get().asFile
        decodedFile.parentFile?.mkdirs()
        val cleanB64 = b64KeystoreFile.readText(Charsets.UTF_8).replace(Regex("\\s+"), "")
        decodedFile.writeBytes(Base64.getDecoder().decode(cleanB64))
        decodedFile
    } else {
        primaryKeystoreFile
    }
    val sharedStorePassword = System.getenv("TRRN_KEYSTORE_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: "android"
    val sharedKeyAlias = System.getenv("TRRN_KEY_ALIAS")
        ?.takeIf { it.isNotBlank() }
        ?: "androiddebugkey"
    val sharedKeyPassword = System.getenv("TRRN_KEY_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: "android"

    signingConfigs {
        getByName("debug") {
            if (sharedKeystoreFile.exists()) {
                storeFile = sharedKeystoreFile
                storeType = "PKCS12"
                storePassword = sharedStorePassword
                keyAlias = sharedKeyAlias
                keyPassword = sharedKeyPassword
            }
            enableV1Signing = true
            enableV2Signing = true
        }
        create("shared") {
            if (sharedKeystoreFile.exists()) {
                storeFile = sharedKeystoreFile
                storeType = "PKCS12"
                storePassword = sharedStorePassword
                keyAlias = sharedKeyAlias
                keyPassword = sharedKeyPassword
            }
            enableV1Signing = true
            enableV2Signing = true
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("shared")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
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
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.java.websocket)
    implementation(libs.zxing.core)
    implementation(libs.concentus)
    testImplementation(libs.junit)
}

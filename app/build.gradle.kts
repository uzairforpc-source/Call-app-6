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
        versionCode = 31
        versionName = "3.0.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    val signingProps = java.util.Properties().apply {
        val propsFile = file("signing/signing.properties")
        if (propsFile.exists()) {
            propsFile.inputStream().use { load(it) }
        }
    }
    val sharedKeystoreFile = System.getenv("TRRN_KEYSTORE_PATH")
        ?.takeIf { it.isNotBlank() }
        ?.let { file(it) }
        ?.takeIf { it.exists() }
        ?: signingProps.getProperty("storeFile")
            ?.takeIf { it.isNotBlank() }
            ?.let { file("signing/$it") }
            ?.takeIf { it.exists() }
        ?: file("signing/trrn-debug.p12").takeIf { it.exists() }
    val sharedStorePassword = System.getenv("TRRN_KEYSTORE_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: signingProps.getProperty("storePassword")?.takeIf { it.isNotBlank() }
    val sharedKeyAlias = System.getenv("TRRN_KEY_ALIAS")
        ?.takeIf { it.isNotBlank() }
        ?: signingProps.getProperty("keyAlias")?.takeIf { it.isNotBlank() }
    val sharedKeyPassword = System.getenv("TRRN_KEY_PASSWORD")
        ?.takeIf { it.isNotBlank() }
        ?: signingProps.getProperty("keyPassword")?.takeIf { it.isNotBlank() }
    val hasSharedSigning = sharedKeystoreFile != null &&
        sharedStorePassword != null &&
        sharedKeyAlias != null &&
        sharedKeyPassword != null

    signingConfigs {
        getByName("debug") {
            if (hasSharedSigning) {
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
            if (hasSharedSigning) {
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
            if (hasSharedSigning) {
                signingConfig = signingConfigs.getByName("shared")
            }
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

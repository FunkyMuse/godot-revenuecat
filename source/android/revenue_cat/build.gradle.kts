plugins {
    id("com.android.library") version "9.2.1"
}

android {
    namespace = "com.godotx.revenuecat"
    compileSdk = 36

    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
    }

    buildTypes {
        getByName("release") {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
        }
    }
}

dependencies {
    compileOnly("org.godotengine:godot:4.7.0.stable")

    // RevenueCat
    implementation("com.revenuecat.purchases:purchases:10.13.0")
    implementation("com.revenuecat.purchases:purchases-ui:10.13.0")
    implementation("androidx.appcompat:appcompat:1.7.1")
}

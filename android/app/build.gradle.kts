plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "br.com.miauapps.miau_couple"
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // The MVP is an isolated installation with its own vault and Keystore UID.
        applicationId = "br.com.miauapps.miau_couple.teste"
        minSdk = 30
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    implementation("net.lingala.zip4j:zip4j:2.11.5")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}

flutter {
    source = "../.."
}

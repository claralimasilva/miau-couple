plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseMode = providers.environmentVariable("MIAU_COUPLE_OFFICIAL").orElse("false").get()
require(releaseMode == "true" || releaseMode == "false") {
    "Invalid MIAU_COUPLE_OFFICIAL; expected true or false"
}
val officialRelease = releaseMode == "true"

if (officialRelease) {
    require(providers.environmentVariable("GITHUB_ACTIONS").orNull == "true" &&
        providers.environmentVariable("GITHUB_REF").orNull == "refs/heads/main" &&
        providers.environmentVariable("GITHUB_REPOSITORY").orNull == "claralimasilva/miau-couple") {
        "Official Android releases must use the protected main workflow"
    }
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
        // The test APK always has its own vault and Android Keystore UID.
        applicationId = if (officialRelease) "br.com.miauapps.miau_couple"
            else "br.com.miauapps.miau_couple.teste"
        manifestPlaceholders["appLabel"] = if (officialRelease) "Miau Couple"
            else "Miau Couple (Teste)"
        minSdk = 30
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Build the official package unsigned; its permanent key is never
            // available to Gradle. The separate .teste package stays debug-signed.
            signingConfig = if (officialRelease) null else signingConfigs.getByName("debug")
        }
    }
}

// Never permit an official application ID with a debug or profile signature.
androidComponents {
    beforeVariants(selector().all()) { variant ->
        if (officialRelease && variant.buildType != "release") {
            variant.enable = false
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

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseMode = providers.environmentVariable("MIAU_COUPLE_OFFICIAL").orElse("false").get()
require(releaseMode == "true" || releaseMode == "false") {
    "Invalid MIAU_COUPLE_OFFICIAL; expected true or false"
}
val officialRelease = releaseMode == "true"
val sharedTestMode = providers.environmentVariable("MIAU_COUPLE_SHARED_TEST").orElse("false").get()
require(sharedTestMode == "true" || sharedTestMode == "false") {
    "Invalid MIAU_COUPLE_SHARED_TEST; expected true or false"
}
val sharedTest = sharedTestMode == "true"
if (sharedTest) {
    require(!officialRelease &&
        providers.environmentVariable("GITHUB_ACTIONS").orNull == "true" &&
        providers.environmentVariable("GITHUB_REPOSITORY").orNull == "claralimasilva/miau-couple" &&
        providers.environmentVariable("GITHUB_REF").orNull == "refs/heads/retomada/android-mvp" &&
        providers.environmentVariable("GITHUB_WORKFLOW").orNull == "Android MVP QA and isolated APK") {
        "Shared V2 is enabled only for the isolated test APK workflow"
    }
}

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

    if (officialRelease) {
        sourceSets.getByName("release").java.srcDir("src/fcm/java")
        sourceSets.getByName("release").manifest.srcFile("src/fcm/AndroidManifest.xml")
    } else if (sharedTest) {
        sourceSets.getByName("release").manifest.srcFile("src/sharedTest/AndroidManifest.xml")
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // A separate shared-test package never overwrites the previously
        // delivered .teste APK, whose ephemeral debug signer is unproven.
        // Each application ID has its own encrypted vault and Keystore UID.
        applicationId = when {
            officialRelease -> "br.com.miauapps.miau_couple"
            sharedTest -> "br.com.miauapps.miau_couple.teste.shared"
            else -> "br.com.miauapps.miau_couple.teste"
        }
        manifestPlaceholders["appLabel"] = when {
            officialRelease -> "Miau Duo"
            sharedTest -> "Miau Couple (Teste compartilhado)"
            else -> "Miau Couple (Teste)"
        }
        buildConfigField("boolean", "MIAU_COUPLE_OFFICIAL", officialRelease.toString())
        buildConfigField("boolean", "MIAU_COUPLE_SYNC", (sharedTest || officialRelease).toString())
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
        if ((officialRelease || sharedTest) && variant.buildType != "release") {
            variant.enable = false
        }
    }
}

dependencies {
    implementation("net.lingala.zip4j:zip4j:2.11.5")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    if (officialRelease) {
        implementation("com.google.firebase:firebase-messaging:24.1.0")
    }
}

if (officialRelease) {
    apply(plugin = "com.google.gms.google-services")
}

flutter {
    source = "../.."
}

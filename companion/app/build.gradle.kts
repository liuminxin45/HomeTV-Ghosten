plugins {
    id("com.android.application") version "8.8.2"
    id("org.jetbrains.kotlin.android") version "2.1.0"
}

android {
    namespace = "local.hometv"
    compileSdk = 35
    sourceSets["main"].java.srcDir(rootProject.file("../android/trial"))
    defaultConfig {
        applicationId = "local.hometv"
        minSdk = 31
        targetSdk = 35
        versionCode = providers.gradleProperty("assistantCode").orNull?.toInt() ?: 20412
        versionName = providers.gradleProperty("assistantVersion").orNull ?: "1.2.0"
    }
    if (providers.gradleProperty("embedLiving").orNull == "true") {
        sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("generated/livingAssets"))
        androidResources.noCompress += "apk"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        release {
            // This household's existing update channel uses its local debug certificate.
            signingConfig = signingConfigs.getByName("debug")
            isDebuggable = false
        }
    }
}

dependencies { testImplementation("junit:junit:4.13.2") }

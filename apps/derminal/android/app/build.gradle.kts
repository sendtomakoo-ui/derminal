import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val signingFile = System.getenv("DERMINAL_KEY_PROPERTIES")?.takeIf { it.isNotBlank() }?.let { file(it) }?.takeIf { it.isFile }
val signing = Properties().apply {
    signingFile?.inputStream()?.use { load(it) }
}
val hasReleaseSigning = signing.getProperty("keyAlias") == "derminal" &&
    listOf("storeFile", "storePassword", "keyPassword").all { !signing.getProperty(it).isNullOrBlank() } &&
    file(signing.getProperty("storeFile")).isFile

// Guard the release variant, including aggregate assemble/bundle tasks, without blocking debug builds.
if (!hasReleaseSigning) {
    tasks.matching { it.name == "preReleaseBuild" }.configureEach {
        doFirst {
            throw GradleException("Set DERMINAL_KEY_PROPERTIES to the original release signing configuration.")
        }
    }
}

android {
    namespace = "com.derminal.derminal"
    compileSdk = 37 // Required by flutter_local_notifications.
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.derminal.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(signing.getProperty("storeFile"))
                storePassword = signing.getProperty("storePassword")
                keyAlias = signing.getProperty("keyAlias")
                keyPassword = signing.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

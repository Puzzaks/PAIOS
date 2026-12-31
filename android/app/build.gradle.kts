import java.io.FileInputStream
import java.util.Base64
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // Migrated to AGP Built-in Kotlin (no legacy kotlin-android KGP).
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

val dartDefinesNoFirebase = project.findProperty("dart-defines")?.toString()
    ?.split(",")
    ?.any { encoded ->
        runCatching {
            String(Base64.getDecoder().decode(encoded.trim()))
        }.getOrNull()?.equals("PAIOS_NO_FIREBASE=true", ignoreCase = true) == true
    } == true
val noFirebase = dartDefinesNoFirebase ||
    project.findProperty("noFirebase")?.toString()?.equals("true", ignoreCase = true) == true ||
    (project.hasProperty("noFirebase") && project.findProperty("noFirebase")?.toString().isNullOrEmpty())
val hasGoogleServicesJson = file("google-services.json").exists()
val enableFirebasePlugins = hasGoogleServicesJson && !noFirebase

if (enableFirebasePlugins) {
    apply(plugin = "com.google.gms.google-services")
    apply(plugin = "com.google.firebase.crashlytics")
} else {
    logger.lifecycle(
        "PAIOS: Skipping Google Services & Firebase Crashlytics Gradle plugins " +
            "(google-services.json present=$hasGoogleServicesJson, noFirebase=$noFirebase)."
    )
}

configurations.all {
    resolutionStrategy {
        force("androidx.datastore:datastore-core-android:1.1.7")
        force("androidx.datastore:datastore-preferences-android:1.1.7")
        force("androidx.datastore:datastore-core:1.1.7")
        force("androidx.datastore:datastore-preferences:1.1.7")
    }
}

dependencies {
    implementation("androidx.datastore:datastore-core:1.1.7")
    implementation("androidx.datastore:datastore-preferences:1.1.7")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("com.google.mlkit:genai-prompt:1.0.0")
    implementation("com.google.android.gms:play-services-tasks:18.4.1")
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    if (enableFirebasePlugins) {
        implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
        implementation("com.google.firebase:firebase-crashlytics")
        implementation("com.google.firebase:firebase-analytics")
    }
    testImplementation("junit:junit:4.13.2")
}
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}
val hasReleaseKeystore = keystorePropertiesFile.exists() &&
    keystoreProperties.getProperty("keyAlias") != null &&
    keystoreProperties.getProperty("keyPassword") != null &&
    keystoreProperties.getProperty("storeFile") != null &&
    keystoreProperties.getProperty("storePassword") != null
val requireReleaseSigning =
    project.findProperty("requireReleaseSigning")?.toString()?.equals("true", ignoreCase = true) == true
val allowDebugSigning =
    project.findProperty("allowDebugSigning")?.toString()?.equals("true", ignoreCase = true) == true
val isReleaseTask = gradle.startParameter.taskNames.any {
    it.contains("Release", ignoreCase = true) || it.contains("bundle", ignoreCase = true)
}

android {
    namespace = "page.puzzak.geminilocal"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        aidl = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "page.puzzak.paios"
        minSdk = 33
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }
    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                if (requireReleaseSigning) {
                    throw GradleException(
                        "Release signing required (-PrequireReleaseSigning=true), " +
                            "but android/key.properties is missing or incomplete."
                    )
                }
                if (isReleaseTask && !allowDebugSigning) {
                    logger.warn(
                        "WARNING: android/key.properties is missing or incomplete. " +
                            "Falling back to debug signing for release build! Do NOT publish this artifact. " +
                            "Pass -PrequireReleaseSigning=true to fail fast or -PallowDebugSigning=true to acknowledge local dev signing."
                    )
                }
                signingConfigs.getByName("debug")
            }
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        debug {
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    packaging {
        jniLibs {
            // Extract native libraries into applicationInfo.nativeLibraryDir with
            // executable permissions so libg4_helper.so (Tensor G4 NPU helper) and
            // libpaios_llama.so can be execve()'d cleanly on Android APK & AAB.
            useLegacyPackaging = true
        }
    }
}

flutter {
    source = "../.."
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

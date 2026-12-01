import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.kevin.minimal_bible"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.kevin.minimal_bible"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // audio_service (lectura en segundo plano) requiere minSdk 23.
        minSdk = maxOf(23, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val signingProperties = System.getenv("BIBLE_SIGNING_PROPERTIES")?.let { relative ->
        val config = file(relative)
        Properties().apply {
            config.inputStream().use { load(it) }
            setProperty("storeFile", config.parentFile.resolve(getProperty("storeFile")).path)
        }
    }
    if (signingProperties != null) {
        signingConfigs.create("published") {
            storeFile = file(signingProperties.getProperty("storeFile"))
            storePassword = signingProperties.getProperty("storePassword")
            keyAlias = signingProperties.getProperty("keyAlias")
            keyPassword = signingProperties.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (signingProperties == null) "debug" else "published")
        }
    }

    // Nombra el APK de forma legible. Incluye el ABI cuando se usa
    // --split-per-abi para que no choquen los nombres.
    applicationVariants.all {
        val variant = this
        variant.outputs.all {
            val output = this as com.android.build.gradle.internal.api.BaseVariantOutputImpl
            val abi = output.getFilter(com.android.build.OutputFile.ABI)
            val suffix = if (abi != null) "-$abi" else ""
            output.outputFileName = "LaBiblia-${variant.versionName}$suffix.apk"
        }
    }
}

flutter {
    source = "../.."
}

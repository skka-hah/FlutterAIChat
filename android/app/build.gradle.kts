plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val dshAndroidBundle = providers.environmentVariable("DSH_ANDROID_BUNDLE_DIR").orNull?.let { file(it) }

android {
    namespace = "com.example.ai_chat"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.ai_chat"
        manifestPlaceholders["appLabel"] = "ai_chat"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters.add("arm64-v8a")
            abiFilters.add("armeabi-v7a")
        }
    }

    buildTypes {
        release {
            proguardFile("proguard-rules.pro")
            // CI previews have their own app data. Tagged APKs are signed outside Gradle.
            val delivery = providers.gradleProperty("androidDelivery").orNull
            if (delivery == "preview") {
                applicationIdSuffix = ".ci"
                manifestPlaceholders["appLabel"] = "Flutter AI Chat (CI)"
            }
            if (delivery != "unsigned") {
                signingConfig = signingConfigs.getByName("debug")
            }
        }
    }

    if (dshAndroidBundle != null) {
        require(dshAndroidBundle.resolve("assets/dsh-android.zip").isFile &&
            dshAndroidBundle.resolve("jniLibs/arm64-v8a/libdsh_node.so").isFile) {
            "DSH_ANDROID_BUNDLE_DIR must contain a staged Android DSH bundle"
        }
        sourceSets.getByName("debug") {
            assets.srcDir(dshAndroidBundle.resolve("assets"))
            jniLibs.srcDir(dshAndroidBundle.resolve("jniLibs"))
        }
        packaging.jniLibs.useLegacyPackaging = true
        packaging.jniLibs.keepDebugSymbols.add("**/libdsh_node.so")
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    // Bundle both models so recognition also works offline on first use.
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
}

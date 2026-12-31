import com.flutter.gradle.tasks.FlutterTask
import groovy.json.JsonSlurper
import java.io.InputStream
import java.security.MessageDigest
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val repository = rootProject.projectDir.parentFile
val delivery = providers.gradleProperty("androidDelivery").orNull
val targets = JsonSlurper().parse(repository.resolve("scripts/android_targets.json")) as Map<*, *>
require(delivery == null || delivery in setOf("preview", "unsigned")) { "Unknown androidDelivery" }

val requestedAbis = providers.gradleProperty("target-platform").orNull
    ?.split(",")
    ?.mapNotNull {
        when (it.trim()) {
            "android-arm64" -> "arm64-v8a"
            "android-arm" -> "armeabi-v7a"
            "android-x64" -> "x86_64"
            else -> null
        }
    }
    .orEmpty()

android {
    namespace = "com.skka.ai_chat"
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
        applicationId = "com.skka.ai_chat"
        manifestPlaceholders["appLabel"] = "AI Chat"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            if (requestedAbis.isNotEmpty()) {
                abiFilters.addAll(requestedAbis)
            } else {
                abiFilters.add("arm64-v8a")
                abiFilters.add("armeabi-v7a")
            }
        }
    }

    flavorDimensions += "product"
    productFlavors {
        create("standard") {
            dimension = "product"
            // Existing local and CI previews use a debug signer. Tag signing is external.
            if (delivery != "unsigned") signingConfig = signingConfigs.getByName("debug")
        }
        create("labs") {
            dimension = "product"
            applicationIdSuffix = ".labs"
            manifestPlaceholders["appLabel"] = "AI Chat Labs"
        }
    }

    buildTypes {
        release {
            proguardFile("proguard-rules.pro")
            // No shared release signing, in particular no debug signer for Labs Release.
            signingConfig = null
            if (requestedAbis.isNotEmpty()) {
                // Override FlutterPlugin's default buildType ABI list for single-ABI builds.
                ndk.abiFilters.clear()
                ndk.abiFilters.addAll(requestedAbis)
            }
            if (delivery == "preview") {
                applicationIdSuffix = ".ci"
                manifestPlaceholders["appLabel"] = "Flutter AI Chat (CI)"
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    add("standardImplementation", "androidx.work:work-runtime:2.10.1")
    // Bundle both models so recognition also works offline on first use.
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
    testImplementation("junit:junit:4.13.2")
}

// Flutter 3.35 configures sibling flavors for a build type. Limit compilation
// to the selected product so no sibling Dart or asset task can be pulled in.
val requestedProducts = gradle.startParameter.taskNames.flatMap { task ->
    listOf("standard", "labs").filter { product ->
        task.substringAfterLast(':').contains(product, ignoreCase = true)
    }
}.toSet()
androidComponents.beforeVariants { variant ->
    if (requestedProducts.size == 1 && variant.productFlavors.single().second !in requestedProducts) {
        variant.enable = false
    }
}

// Only validate selected tasks. IDE sync and dependency reports do not compile Dart.
androidComponents.onVariants { variant ->
    val product = variant.productFlavors.single().second
    val buildType = variant.buildType
    val suffix = variant.name.replaceFirstChar { it.uppercase() }
    val entry = targets[product] as Map<*, *>
    val allowed = mutableSetOf(entry["target"] as String)
    if (buildType == "debug") allowed.addAll((entry["tests"] as List<*>).map { it as String })
    gradle.taskGraph.whenReady {
        val task = allTasks.find { it.path == ":app:compileFlutterBuild$suffix" } as FlutterTask?
        if (task != null) {
            require(delivery == null || variant.name == "standardRelease") {
                "androidDelivery is restricted to standardRelease"
            }
            val target = repository.resolve(requireNotNull(task.targetPath)).canonicalFile
            require(allowed.any { repository.resolve(it).canonicalFile == target }) {
                "Dart entry point does not match ${variant.name}"
            }
        }
    }

    if (buildType == "debug") {
        val resources = tasks.register<DebugAssets>("prepare${suffix}DebugAssets") {
            cases.set(repository.resolve("assets/debug/test_cases.json"))
            val config = repository.resolve("config/local_defaults.json")
            if (!providers.environmentVariable("CI").isPresent && config.isFile) {
                localDefaults.set(config)
            }
        }
        variant.sources.assets!!.addGeneratedSourceDirectory(resources, DebugAssets::output)
    }
    // Only Labs Debug accepts an embedded runtime, even on a developer host.
    if (product == "labs" && buildType == "debug") {
        val bundle = providers.environmentVariable("DSH_ANDROID_BUNDLE_DIR")
        val payload = tasks.register<LabsPayload>("prepare${suffix}Payload") {
            sourcePath.set(bundle)
            directory.set(layout.dir(bundle.map {
                require(it.isNotBlank()) { "DSH_ANDROID_BUNDLE_DIR cannot be empty" }
                repository.resolve(it)
            }))
            hashes.set(repository.resolve("scripts/dsh_android/node.sha256"))
        }
        variant.sources.assets!!.addGeneratedSourceDirectory(payload, LabsPayload::assets)
        variant.sources.jniLibs!!.addGeneratedSourceDirectory(payload, LabsPayload::jni)
        // The host executes Node from nativeLibraryDir, only for a bundled Labs build.
        variant.packaging.jniLibs.useLegacyPackaging.set(bundle.map { true }.orElse(false))
        variant.packaging.jniLibs.keepDebugSymbols.add("**/libdsh_node.so")
    }
}

/** Match Flutter rootBundle paths without adding development assets to pubspec. */
abstract class DebugAssets : DefaultTask() {
    @get:InputFile abstract val cases: RegularFileProperty
    @get:Optional @get:InputFile abstract val localDefaults: RegularFileProperty
    @get:OutputDirectory abstract val output: DirectoryProperty

    @TaskAction fun generate() {
        val root = output.get().asFile.resolve("flutter_assets")
        check(root.deleteRecursively())
        cases.get().asFile.copyTo(root.resolve("assets/debug/test_cases.json"))
        localDefaults.orNull?.asFile?.copyTo(root.resolve("config/local_defaults.json"))
    }
}

/** Copy only checked payload files. A remote-only rebuild must drop earlier local files. */
abstract class LabsPayload : DefaultTask() {
    @get:Optional @get:Input abstract val sourcePath: Property<String>
    @get:InputFile abstract val hashes: RegularFileProperty
    @get:Optional @get:InputDirectory abstract val directory: DirectoryProperty
    @get:OutputDirectory abstract val assets: DirectoryProperty
    @get:OutputDirectory abstract val jni: DirectoryProperty

    private fun sha256(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        input.use {
            val buffer = ByteArray(65536)
            while (true) {
                val length = it.read(buffer)
                if (length < 0) break
                digest.update(buffer, 0, length)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    @TaskAction fun generate() {
        val assetsDir = assets.get().asFile
        val jniDir = jni.get().asFile
        for (output in listOf(assetsDir, jniDir)) {
            check(output.deleteRecursively() && output.mkdirs())
        }
        val source = directory.orNull?.asFile ?: return
        val archive = source.resolve("assets/dsh-android.zip")
        val checksum = source.resolve("assets/dsh-android.sha256")
        val node = source.resolve("jniLibs/arm64-v8a/libdsh_node.so")
        require(archive.isFile && checksum.isFile && node.isFile) {
            "DSH_ANDROID_BUNDLE_DIR must contain a staged arm64 Android DSH bundle"
        }
        require(sha256(archive.inputStream()) == checksum.readText().trim()) {
            "DSH archive checksum mismatch"
        }
        ZipFile(archive).use { zip ->
            for (name in listOf(
                "node_modules/@deepseek-ai/dsh/lib/bin.js",
                "node_modules/@deepseek-ai/node-addon-system/lib/system-android-arm64.node",
                "node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/publish-android.node"
            )) {
                require((zip.getEntry(name)?.size ?: 0) > 0) { "Missing DSH component: $name" }
            }
            hashes.get().asFile.forEachLine { line ->
                val (digest, name) = line.split("  ")
                val input = if (name == "lib/arm64-v8a/libnode.so") {
                    node.inputStream()
                } else {
                    val entry = requireNotNull(zip.getEntry(name.removePrefix("assets/"))) {
                        "Missing Node dependency: $name"
                    }
                    zip.getInputStream(entry)
                }
                require(sha256(input) == digest) { "Node checksum mismatch: $name" }
            }
        }
        archive.copyTo(assetsDir.resolve(archive.name))
        checksum.copyTo(assetsDir.resolve(checksum.name))
        node.copyTo(jniDir.resolve("arm64-v8a/libdsh_node.so"))
    }
}

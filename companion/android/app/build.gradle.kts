import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val ffmpegRuntimeAssets = layout.buildDirectory.dir("generated/ffmpegRuntimeAssets")

android {
    namespace = "com.blissid.blissid_companion"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            assets.srcDir(ffmpegRuntimeAssets.get().asFile)
        }
    }

    defaultConfig {
        applicationId = "com.blissid.companion"
        ndk {
            // The bundled Python/FFmpeg from youtubedl-android ships per ABI.
            // This project currently builds the 64-bit ARM APK used by modern
            // phones; add more filters if you need other ABIs.
            abiFilters += listOf("arm64-v8a")
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs {
            // The large Python/FFmpeg payloads are optional downloads now;
            // only their tiny native launchers stay in the APK. Keep the APK
            // arm64-only as well (the AAR ships all ABIs).
            useLegacyPackaging = true
            excludes += setOf(
                "lib/armeabi-v7a/**",
                "lib/x86_64/**",
                "**/libpython.zip.so",
                "**/libffmpeg.zip.so",
            )
        }
    }

    buildTypes {
        release {
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // youtubedl-android (bundled Python/FFmpeg) uses reflection that
            // breaks under R8 obfuscation. The APK is already dominated by the
            // native payload, so keep release unobfuscated until proper keep
            // rules are contributed upstream.
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}


dependencies {
    implementation("androidx.documentfile:documentfile:1.0.1")
}

// FFmpeg needs a few shared libraries that youtubedl-android only ships inside
// the Python payload. Copy just those libs into the APK assets so the optional
// FFmpeg download works without the yt-dlp engine.
val prepareFfmpegRuntimeAssets = tasks.register("prepareFfmpegRuntimeAssets") {
    outputs.dir(ffmpegRuntimeAssets)
    doLast {
        val out = File(ffmpegRuntimeAssets.get().asFile, "ffmpeg_runtime")
        out.deleteRecursively()
        out.mkdirs()
        val aar = configurations.detachedConfiguration(
            dependencies.create("io.github.junkfood02.youtubedl-android:library:0.18.1@aar"),
        ).resolve().first()
        // Map source entry name to the library name the linker expects.
        // libexpat.so.1 is a symlink in the zip; extract the real file under
        // the symlink's name.
        val wanted = mapOf(
            "usr/lib/libandroid-posix-semaphore.so" to "libandroid-posix-semaphore.so",
            "usr/lib/libandroid-support.so" to "libandroid-support.so",
            "usr/lib/libc++_shared.so" to "libc++_shared.so",
            "usr/lib/libcrypto.so.3" to "libcrypto.so.3",
            "usr/lib/libexpat.so.1.11.1" to "libexpat.so.1",
        )
        ZipFile(aar).use { outer ->
            val payload = outer.getEntry("jni/arm64-v8a/libpython.zip.so")
                ?: error("library AAR is missing the arm64 Python payload")
            outer.getInputStream(payload).use { input ->
                ZipInputStream(input.buffered()).use { zip ->
                    while (true) {
                        val entry = zip.nextEntry ?: break
                        val name = wanted[entry.name] ?: continue
                        val target = File(out, name)
                        target.outputStream().use { zip.copyTo(it) }
                    }
                }
            }
        }
        val missing = wanted.values.filter { !File(out, it).isFile || File(out, it).length() == 0L }
        check(missing.isEmpty()) { "Missing FFmpeg runtime libs: $missing" }
    }
}

tasks.named("preBuild") {
    dependsOn(prepareFfmpegRuntimeAssets)
}

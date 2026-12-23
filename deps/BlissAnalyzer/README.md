# BlissAnalyzer

JNI bridge exposing [`bliss-audio`](https://github.com/Polochon-street/bliss-rs) to the Android app for offline "similar songs" recommendations.

The decoding/resampling/feature code now lives in the published
[`blissid-engine`](https://github.com/novvux/blissid-engine) Rust library
(`blissid-core`, feature `analysis`); this crate only translates Java arrays and
strings. The Flutter companion consumes the same library, so Android and
desktop produce the same bliss vectors from the same audio.

## Rebuilding the native library

The four `libbliss_jni.so` files in `app/src/main/jniLibs/` are checked in so a plain Gradle build doesn't need Rust. To rebuild them:

1. Install the Rust toolchain, [`cargo-ndk`](https://github.com/bbqsrc/cargo-ndk) and the Android targets:
   ```sh
   rustup target add aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android
   ```
2. Make sure an Android NDK is reachable via `ANDROID_HOME` (or `ANDROID_SDK_ROOT`).
3. Run:
   ```sh
   ./build.sh
   ```

Optionally, build through Gradle with the `withRust` property:

```sh
./gradlew -PwithRust :app:assembleDebug
```

## API

The JNI bridge exposes:

- `org.sunsetware.phocid.data.BlissNative.analyzeAudioFileWindows(path, isOpus, startMs, durationMs)`: decodes only the requested `(startMs, durationMs)` windows of the audio file (seeking when the container supports it) and returns its 23-feature `float[]` analysis, or `null` if the file can't be decoded.
- `org.sunsetware.phocid.data.BlissNative.analyzeAudioFile(path, isOpus)`: legacy single-window helper that analyzes the opening 30 seconds.
- `org.sunsetware.phocid.data.BlissNative.analyzeSamples(samples, sampleRate)`: analyzes already-decoded mono samples.

## License

GPL-3.0, see `LICENSE` in the bliss-rs upstream repository. Credited in the app's third-party license screen.
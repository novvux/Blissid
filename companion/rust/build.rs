// SPDX-License-Identifier: GPL-3.0-or-later
// blissid-core's Android analysis path links against a vendored libopus.
// Android has no system libopus, so provide the per-ABI static library used
// by the player. The directory can be overridden for standalone checkouts.
use std::path::PathBuf;

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=BLISSID_OPUS_LIB_DIR");
    let target = std::env::var("TARGET").unwrap_or_default();
    if !target.contains("android") {
        return;
    }
    let abi = match target.as_str() {
        "aarch64-linux-android" => "arm64-v8a",
        "armv7-linux-androideabi" | "arm-linux-androideabi" => "armeabi-v7a",
        "i686-linux-android" => "x86",
        "x86_64-linux-android" => "x86_64",
        _ => return,
    };
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap());
    let candidates = [
        std::env::var("BLISSID_OPUS_LIB_DIR")
            .ok()
            .map(PathBuf::from),
        Some(manifest.join("native").join(abi)),
        Some(manifest.join("../../deps/BlissAnalyzer/native").join(abi)),
    ];
    for candidate in candidates.into_iter().flatten() {
        if candidate.join("libopus.a").is_file() {
            println!("cargo:rustc-link-search=native={}", candidate.display());
            println!("cargo:rustc-link-lib=static=opus");
            return;
        }
    }
    println!(
        "cargo:warning=libopus.a not found for {abi}; set BLISSID_OPUS_LIB_DIR for Android analysis"
    );
}

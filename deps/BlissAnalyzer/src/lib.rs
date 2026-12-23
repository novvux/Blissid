// SPDX-License-Identifier: GPL-3.0-or-later
//! JNI bridge over [`blissid_core::analysis`].
//!
//! The decoding, resampling and bliss feature extraction live in
//! `core/blissid-core` so the Android app and the Flutter companion share one
//! implementation. This crate only translates Java arrays and strings.

use jni::errors::Error;
use jni::objects::{JClass, JLongArray, JPrimitiveArray, JString};
use jni::sys::{jboolean, jfloat, jfloatArray, jint};
use jni::{EnvUnowned, Outcome};

pub use blissid_core::analysis::{
    analyze_audio_file, analyze_audio_file_windows, analyze_samples, decode_opus,
    decode_opus_windows, decode_symphonia, decode_symphonia_windows,
};

/// JNI entry point. Analyzes mono f32 samples and returns the bliss feature
/// vector as a `float[]`, or `null` if the analysis failed.
#[unsafe(no_mangle)]
pub extern "system" fn Java_org_sunsetware_phocid_data_BlissNative_analyzeSamples<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    samples: JPrimitiveArray<'local, jfloat>,
    sample_rate: jint,
) -> jfloatArray {
    let result = env
        .with_env(|env| -> std::result::Result<jfloatArray, Error> {
            let len = samples.len(env)?;
            let mut buffer = vec![0f32; len];
            samples.get_region(env, 0, &mut buffer)?;
            let features =
                analyze_samples(sample_rate as u32, &buffer).map_err(|_| Error::JavaException)?;
            let array = JPrimitiveArray::new(env, features.len())?;
            array.set_region(env, 0, features.as_slice())?;
            Ok(array.into_raw() as jfloatArray)
        })
        .into_outcome();
    match result {
        Outcome::Ok(array) => array,
        _ => std::ptr::null_mut(),
    }
}

/// JNI entry point. Decodes the audio file at `path` in-process and returns its
/// bliss feature vector, or `null` on failure. `is_opus` selects the vendored
/// libopus decoder; anything else goes through Symphonia.
#[unsafe(no_mangle)]
pub extern "system" fn Java_org_sunsetware_phocid_data_BlissNative_analyzeAudioFile<'local>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    path: JString<'local>,
    is_opus: jboolean,
) -> jfloatArray {
    let result = env
        .with_env(|env| -> std::result::Result<jfloatArray, Error> {
            let path: String = path.to_string();
            let features = analyze_audio_file(&path, is_opus).map_err(|_| Error::JavaException)?;
            let array = JPrimitiveArray::new(env, features.len())?;
            array.set_region(env, 0, features.as_slice())?;
            Ok(array.into_raw() as jfloatArray)
        })
        .into_outcome();
    match result {
        Outcome::Ok(array) => array,
        _ => std::ptr::null_mut(),
    }
}

/// JNI entry point. Decodes only the given `(startMs, durationMs)` windows of
/// the audio file and returns the combined bliss feature vector, or `null`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_org_sunsetware_phocid_data_BlissNative_analyzeAudioFileWindows<
    'local,
>(
    mut env: EnvUnowned<'local>,
    _class: JClass<'local>,
    path: JString<'local>,
    is_opus: jboolean,
    start_ms: JLongArray<'local>,
    duration_ms: JLongArray<'local>,
) -> jfloatArray {
    let result = env
        .with_env(|env| -> std::result::Result<jfloatArray, Error> {
            let path: String = path.to_string();
            let count = start_ms.len(env)?;
            if count != duration_ms.len(env)? {
                return Err(Error::JavaException);
            }
            let mut starts = vec![0i64; count];
            let mut durations = vec![0i64; count];
            if count > 0 {
                start_ms.get_region(env, 0, &mut starts)?;
                duration_ms.get_region(env, 0, &mut durations)?;
            }
            let windows: Vec<(u64, u64)> = starts
                .iter()
                .zip(durations.iter())
                .filter_map(|(&start, &duration)| {
                    if start < 0 || duration <= 0 {
                        None
                    } else {
                        Some((start as u64, duration as u64))
                    }
                })
                .collect();
            let features = analyze_audio_file_windows(&path, is_opus, &windows)
                .map_err(|_| Error::JavaException)?;
            let array = JPrimitiveArray::new(env, features.len())?;
            array.set_region(env, 0, features.as_slice())?;
            Ok(array.into_raw() as jfloatArray)
        })
        .into_outcome();
    match result {
        Outcome::Ok(array) => array,
        _ => std::ptr::null_mut(),
    }
}

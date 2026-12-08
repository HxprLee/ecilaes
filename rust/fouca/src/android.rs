// Ecilaes - Cross-platform music player
// Copyright (C) 2024  hxprlee
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

//! Android setup for the audio engine.
//!
//! `cpal`'s oboe backend needs `ndk_context` to be initialized: it asks the
//! context for the Android `Context` object and the `JavaVM` so it can call
//! into the Java audio API. `ndk_context::android_context()` *panics* when
//! the context was never set.
//!
//! `ndk-glue` normally does this, but it only works in a native-activity
//! app. Flutter is not one, so the crate has to initialize the context
//! itself:
//!
//! 1. `JNI_OnLoad` captures the `JavaVM` pointer. The system calls it when
//!    the shared library is loaded.
//! 2. [`init_android_context`] attaches the current thread, asks
//!    `android.app.ActivityThread.currentApplication()` for the application
//!    object, takes a global reference to it, and hands both to
//!    `ndk_context`.
//!
//! The application object is kept alive by the global reference, so it
//! cannot be garbage collected while the engine holds it.

use std::ffi::c_void;
use std::sync::OnceLock;

use jni::objects::JObject;
use jni::signature::ReturnType;
use jni::{JNIEnv, JavaVM};

/// The `JavaVM` captured in `JNI_OnLoad`.
///
/// The pointer is valid for as long as the process lives, so it is never
/// freed.
static JAVA_VM: OnceLock<JavaVM> = OnceLock::new();

/// The result of the one-time context initialization.
static CONTEXT_RESULT: OnceLock<Result<(), String>> = OnceLock::new();

/// Called by the Android runtime when the library is loaded.
///
/// # Safety
///
/// This is called by the JNI loader with a valid `JavaVM` pointer.
#[no_mangle]
pub extern "system" fn JNI_OnLoad(vm: *mut jni::sys::JavaVM, _reserved: *mut c_void) -> jni::sys::jint {
    let Ok(vm) = (unsafe { JavaVM::from_raw(vm) }) else {
        return jni::sys::JNI_ERR;
    };
    // The `JavaVM` handle is a plain pointer wrapper, so dropping it does
    // not destroy the VM — the runtime owns that.
    let _ = JAVA_VM.set(vm);
    jni::sys::JNI_VERSION_1_6
}

/// Initializes the Android context so `cpal` can open an output device.
///
/// Safe to call more than once; only the first call does the work.
///
/// Returns an error message when the context could not be initialized, so
/// the caller can report it instead of letting `cpal` panic on a thread
/// that has no audio at all.
pub fn init_android_context() -> Result<(), String> {
    CONTEXT_RESULT
        .get_or_init(initialize)
        .clone()
}

/// Performs the one-time initialization.
fn initialize() -> Result<(), String> {
    let vm = JAVA_VM
        .get()
        .ok_or("JNI_OnLoad did not run, so the JavaVM is unknown")?;

    let mut env = vm
        .attach_current_thread()
        .map_err(|e| format!("could not attach the current thread to the JavaVM: {e}"))?;

    let app = current_application(&mut env)?;

    // A global reference keeps the application alive for as long as the
    // engine holds the context.
    let app = env
        .new_global_ref(app)
        .map_err(|e| format!("could not take a global reference to the application: {e}"))?;

    // `ndk_context` wants the raw jobject of the global reference.
    let app = app.as_obj().as_raw() as *mut c_void;
    let vm_ptr = vm.get_java_vm_pointer() as *mut c_void;

    // # Safety: the pointers are valid for the life of the process and
    // this is called at most once.
    unsafe { ndk_context::initialize_android_context(vm_ptr, app) };

    Ok(())
}

/// Asks `android.app.ActivityThread` for the current application object.
///
/// The method is not part of the public API, so it is looked up by name.
fn current_application<'local>(env: &mut JNIEnv<'local>) -> Result<JObject<'local>, String> {
    let activity_thread = env
        .find_class("android/app/ActivityThread")
        .map_err(|e| format!("could not find android.app.ActivityThread: {e}"))?;

    // `currentApplication` is a static method on ActivityThread.
    let method = env
        .get_static_method_id(
            &activity_thread,
            "currentApplication",
            "()Landroid/app/Application;",
        )
        .map_err(|e| format!("could not find ActivityThread.currentApplication: {e}"))?;

    let app = unsafe {
        env.call_static_method_unchecked(
            &activity_thread,
            &method,
            ReturnType::Object,
            &[],
        )
    }
    .map_err(|e| format!("could not call ActivityThread.currentApplication: {e}"))?;

    app.l()
        .map_err(|e| format!("ActivityThread.currentApplication returned no object: {e}"))
}

/// The `JavaVM` captured in `JNI_OnLoad`.
///
/// Returns `None` when the library was not loaded through the JNI loader
/// (which cannot happen on Android).
pub fn java_vm() -> Option<&'static JavaVM> {
    JAVA_VM.get()
}

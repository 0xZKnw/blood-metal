//! Locate the `blood-metal` C ABI shared library (`libbloodmetal.dylib`) and wire
//! the link search path plus an rpath so examples/binaries run without
//! `DYLD_FALLBACK_LIBRARY_PATH`.
//!
//! Directory resolution order:
//!   1. `BLOOD_METAL_LIB_DIR` (directory containing `libbloodmetal.dylib`)
//!   2. `BLOOD_METAL_LIB` (path to the dylib; its parent directory is used)
//!   3. `../../capi` relative to this crate
//!
//! Override at build time, for example:
//!   BLOOD_METAL_LIB_DIR=/abs/path/to/capi cargo run --example smoke

use std::env;
use std::path::PathBuf;

fn main() {
    println!("cargo:rerun-if-env-changed=BLOOD_METAL_LIB_DIR");
    println!("cargo:rerun-if-env-changed=BLOOD_METAL_LIB");

    let dir = if let Ok(d) = env::var("BLOOD_METAL_LIB_DIR") {
        PathBuf::from(d)
    } else if let Ok(f) = env::var("BLOOD_METAL_LIB") {
        let p = PathBuf::from(f);
        match p.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => parent.to_path_buf(),
            _ => PathBuf::from("."),
        }
    } else {
        let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
        manifest.join("../../capi")
    };

    // An absolute canonical path keeps the rpath valid from any working directory.
    let dir = dir.canonicalize().unwrap_or(dir);
    println!("cargo:rerun-if-changed={}", dir.display());

    if !dir.join("libbloodmetal.dylib").exists() {
        println!(
            "cargo:warning=libbloodmetal.dylib not found in {}; build it with `blood build metal_capi --release --emit cdylib -o capi/libbloodmetal.dylib` or set BLOOD_METAL_LIB_DIR",
            dir.display()
        );
    }

    println!("cargo:rustc-link-search=native={}", dir.display());
    println!("cargo:rustc-link-arg=-Wl,-rpath,{}", dir.display());
}

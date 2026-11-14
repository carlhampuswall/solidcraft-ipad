#![forbid(unsafe_code)]

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let icon = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../assets/icons/app/windows/exports/solidcraft-executable.ico");
    println!("cargo:rerun-if-changed={}", icon.display());
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=CARGO_PKG_VERSION");
    let target_os = std::env::var("CARGO_CFG_TARGET_OS")?;
    if target_os == "macos" {
        build_sync_helper()?;
    }
    if target_os != "windows" {
        return Ok(());
    }
    // Design changes run on the window thread, and Windows gives a main thread 1 MiB of stack unless
    // the binary asks for more: the kernel asks for 8 MiB (`KERNEL_STACK`), and fillet certification
    // overflows 1 MiB (#15438).
    if std::env::var("CARGO_CFG_TARGET_ENV")? == "msvc" {
        println!("cargo:rustc-link-arg-bins=/STACK:8388608");
    }
    let out = std::path::PathBuf::from(std::env::var_os("OUT_DIR").ok_or("missing OUT_DIR")?);
    let copy = out.join("solidcraft.ico");
    std::fs::copy(icon, &copy)?;
    let rc = out.join("solidcraft.rc");
    let icon_line = format!("1 ICON \"{}\"\n", copy.display().to_string().replace('\\', "/"));
    std::fs::write(&rc, format!("{icon_line}{}", version_resource(&std::env::var("CARGO_PKG_VERSION")?)))?;
    embed_resource::compile_for(&rc, ["solidcraft"], embed_resource::NONE).manifest_required()?;
    Ok(())
}

/// The Windows version resource (what Explorer's Details tab shows and what a launcher reads).
/// `FileVersion` and `ProductVersion` are the package version verbatim (`0.25.1`, `0.26.0-rc.1`):
/// ArtCraft's launcher parses the `ProductVersion` string as semver, so a fourth `.0` would not
/// read. The binary `FILEVERSION` fields need four numbers and take the leading `major.minor.patch`.
fn version_resource(version: &str) -> String {
    let mut numbers = version.split(['-', '+']).next().unwrap_or("").split('.').map(|p| p.parse::<u16>().unwrap_or(0));
    let mut next = || numbers.next().unwrap_or(0);
    let (major, minor, patch) = (next(), next(), next());
    format!(
        "1 VERSIONINFO\nFILEVERSION {major},{minor},{patch},0\nPRODUCTVERSION {major},{minor},{patch},0\nFILEOS 0x40004\nFILETYPE 0x1\n{{\nBLOCK \"StringFileInfo\"\n{{\nBLOCK \"040904B0\"\n{{\nVALUE \"CompanyName\", \"SolidCraft contributors\"\nVALUE \"FileDescription\", \"SolidCraft, parametric 3D CAD\"\nVALUE \"FileVersion\", \"{version}\"\nVALUE \"InternalName\", \"solidcraft\"\nVALUE \"OriginalFilename\", \"solidcraft.exe\"\nVALUE \"ProductName\", \"SolidCraft\"\nVALUE \"ProductVersion\", \"{version}\"\n}}\n}}\nBLOCK \"VarFileInfo\"\n{{\nVALUE \"Translation\", 0x0409, 1200\n}}\n}}\n"
    )
}

/// Keep Apple-only SDK code outside the cross-platform Rust application.
fn build_sync_helper() -> Result<(), Box<dyn std::error::Error>> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../solidcraft-ipados");
    for source in [
        "ProjectSyncCloudPairing.swift",
        "ProjectSyncIdentity.swift",
        "ProjectSyncStore.swift",
        "ProjectSyncNetwork.swift",
        "ProjectSyncCoordinator.swift",
        "MacSyncHelper.swift",
        "MacSyncHelper-Info.plist",
    ] {
        println!("cargo:rerun-if-changed={}", root.join("AppleSync").join(source).display());
    }
    println!("cargo:rerun-if-changed={}", root.join("scripts/build-sync-helper.sh").display());
    let output = std::path::PathBuf::from(std::env::var_os("OUT_DIR").ok_or("missing OUT_DIR")?).join("solidcraft-sync-helper");
    let status = std::process::Command::new("/bin/sh")
        .arg(root.join("scripts/build-sync-helper.sh"))
        .arg(&output)
        .arg(std::env::var("CARGO_CFG_TARGET_ARCH")?)
        .status()?;
    if !status.success() {
        return Err("Apple project sync helper did not compile".into());
    }
    println!("cargo:rustc-env=SOLIDCRAFT_SYNC_HELPER={}", output.display());
    Ok(())
}

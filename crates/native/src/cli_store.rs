//! HeyJobs: CLIs for Craft apps whose macOS bundle carries none (EffectCraft, FilmCraft, ...).
//!
//! Agents reach an app only through its `<app>-cli mcp`. Some apps ship that CLI as its own
//! release asset, `<id>-cli-<version>-macos-universal.zip`, instead of inside the `.app`. This
//! module fetches the one that matches the installed version, checks it against the release's
//! `SHA256SUMS.txt`, and keeps it in [`crate::agents::cli_store`]`/<id>/`, where
//! [`crate::agents`] finds it. A version marker beside it lets an app update pull the matching
//! CLI the next time the list is refreshed.

use std::collections::HashSet;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use artcraft_launcher_core::CraftApp;

use crate::http::{Http, Stop};

/// The file beside a downloaded CLI that names the app version it belongs to.
const VERSION_FILE: &str = "version";
/// Largest CLI binary unpacked from a release ZIP.
const MAX_CLI_BYTES: u64 = 1 << 30;

/// Apps whose CLI is being fetched right now, so a refresh doesn't start a second download.
static IN_FLIGHT: Mutex<Option<HashSet<String>>> = Mutex::new(None);

/// The release asset holding `app`'s macOS CLI for `version` (`effectcraft-cli-0.26.0-macos-universal.zip`).
pub fn asset_name(stem: &str, version: &str) -> String {
    format!("{stem}-cli-{version}-macos-universal.zip")
}

/// Whether the CLI in `dir` was fetched for `version`.
pub fn is_current(dir: &Path, version: &str) -> bool {
    std::fs::read_to_string(dir.join(VERSION_FILE)).is_ok_and(|v| v.trim() == version)
}

/// Start fetching `app`'s CLI for `version` in the background, unless it is already there or on
/// its way. The next refresh of the app list picks it up.
pub fn ensure_in_background(app: &'static CraftApp, version: String) {
    let Some(store) = crate::agents::cli_store() else { return };
    let dir = store.join(app.id);
    if is_current(&dir, &version) {
        return;
    }
    {
        let mut guard = IN_FLIGHT.lock().unwrap_or_else(PoisonError::into_inner);
        if !guard.get_or_insert_with(HashSet::new).insert(app.id.to_string()) {
            return;
        }
    }
    std::thread::spawn(move || {
        match Http::new().and_then(|http| fetch(&http, app, &version, &dir)) {
            Ok(Some(path)) => log::info!("{}: agent CLI {version} ready at {}", app.name, path.display()),
            Ok(None) => log::info!("{}: release {version} publishes no macOS CLI", app.name),
            Err(e) => log::warn!("{}: couldn't fetch the agent CLI ({e})", app.name),
        }
        let mut guard = IN_FLIGHT.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(set) = guard.as_mut() {
            set.remove(app.id);
        }
    });
}

/// Fetch, check and unpack `app`'s CLI for `version` into `dir`. `Ok(None)` when the release has
/// no such asset (the app has no agent CLI on macOS).
pub fn fetch(http: &Http, app: &CraftApp, version: &str, dir: &Path) -> Result<Option<PathBuf>, String> {
    let base = format!("https://github.com/{}/releases/download/v{version}", app.repo);
    let sums = http.get_text(&format!("{base}/SHA256SUMS.txt"))?.ok_or("the release publishes no SHA256SUMS.txt, so the CLI can't be verified")?;
    let listed = artcraft_launcher_core::release::parse_sha256sums(&sums);
    let Some((stem, name, sha)) = app.stems().find_map(|stem| {
        let name = asset_name(stem, version);
        listed.iter().find(|(_, n)| *n == name).map(|(h, _)| (stem, name, h.clone()))
    }) else {
        return Ok(None);
    };
    std::fs::create_dir_all(dir).map_err(|e| format!("couldn't create {} ({e})", dir.display()))?;
    let zip = dir.join(format!(".{name}.part"));
    http.download(&format!("{base}/{name}"), &zip, 0, &sha, &Stop::default(), &mut |_| {})?;
    let result = unpack(&zip, &format!("{stem}-cli"), dir);
    let _ = std::fs::remove_file(&zip);
    let cli = result?;
    crate::paths::write_atomic(&dir.join(VERSION_FILE), version.as_bytes())?;
    Ok(Some(cli))
}

/// Copy the entry named `binary` (in any folder of the ZIP) to `dir/binary`, executable, replacing
/// an older one in one step.
fn unpack(zip: &Path, binary: &str, dir: &Path) -> Result<PathBuf, String> {
    let file = std::fs::File::open(zip).map_err(|e| e.to_string())?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| format!("not a ZIP ({e})"))?;
    let index = (0..archive.len())
        .find(|&i| archive.by_index(i).is_ok_and(|e| e.is_file() && e.name().is_ok_and(|name| Path::new(name.as_ref()).file_name().is_some_and(|n| n == binary))))
        .ok_or_else(|| format!("the ZIP has no {binary}"))?;
    let mut entry = archive.by_index(index).map_err(|e| e.to_string())?;
    if entry.size() > MAX_CLI_BYTES {
        return Err(format!("{binary} is larger than expected"));
    }
    let mut bytes = Vec::with_capacity(usize::try_from(entry.size()).unwrap_or(0));
    entry.by_ref().take(MAX_CLI_BYTES).read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    let dest = dir.join(binary);
    let tmp = dir.join(format!(".{binary}.new"));
    std::fs::write(&tmp, &bytes).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755)).map_err(|e| e.to_string())?;
    }
    std::fs::rename(&tmp, &dest).map_err(|e| e.to_string())?;
    Ok(dest)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn the_asset_name_matches_the_published_cli_zip() {
        assert_eq!(asset_name("effectcraft", "0.26.0"), "effectcraft-cli-0.26.0-macos-universal.zip");
    }

    #[test]
    fn unpacks_the_cli_from_its_folder_and_marks_it_executable() {
        let dir = tempfile::tempdir().unwrap();
        let zip_path = dir.path().join("a.zip");
        let mut w = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
        let opts = zip::write::SimpleFileOptions::default();
        w.add_directory("effectcraft-cli-0.26.0-macos-universal/", opts).unwrap();
        w.start_file("effectcraft-cli-0.26.0-macos-universal/README.md", opts).unwrap();
        w.write_all(b"readme").unwrap();
        w.start_file("effectcraft-cli-0.26.0-macos-universal/effectcraft-cli", opts).unwrap();
        w.write_all(b"binary").unwrap();
        w.finish().unwrap();
        let out = dir.path().join("store").join("effectcraft");
        std::fs::create_dir_all(&out).unwrap();
        let cli = unpack(&zip_path, "effectcraft-cli", &out).unwrap();
        assert_eq!(std::fs::read(&cli).unwrap(), b"binary");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&cli).unwrap().permissions().mode() & 0o111, 0o111);
        }
        assert!(!is_current(&out, "0.26.0"));
        std::fs::write(out.join(VERSION_FILE), "0.26.0").unwrap();
        assert!(is_current(&out, "0.26.0"));
        assert!(!is_current(&out, "0.27.0"));
    }
}

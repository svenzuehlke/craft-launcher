//! HeyJobs build: the KI-Bar (a small Swift menu-bar app with AI actions for PhotoCraft) ships
//! inside the launcher bundle, in `Contents/Helpers`, and starts with the launcher.

use std::path::PathBuf;

const HELPER: &str = "HeyJobs KI-Bar.app";

/// `<launcher>.app/Contents/Helpers/HeyJobs KI-Bar.app`, when this launcher carries it.
fn helper_path() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let contents = exe.parent()?.parent()?;
    let app = contents.join("Helpers").join(HELPER);
    app.is_dir().then_some(app)
}

/// Start the KI-Bar in the background. `open -g` leaves it alone when it already runs.
pub fn start() {
    let Some(app) = helper_path() else { return };
    match std::process::Command::new("/usr/bin/open").arg("-g").arg(&app).spawn() {
        Ok(mut child) => {
            // Reap `open` so it doesn't linger as a zombie; it exits as soon as the app is asked to start.
            std::thread::spawn(move || {
                let _ = child.wait();
            });
        }
        Err(e) => log::warn!("couldn't start the KI-Bar ({e})"),
    }
}

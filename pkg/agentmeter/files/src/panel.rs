//! The desktop panel: a small Quickshell program (folder `panel/`) that runs only while it is open.

use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};

/// Where the panel's files are: $AGENTMETER_PANEL, the user's own install, or the package.
fn find() -> Option<PathBuf> {
    let data = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")));
    std::env::var_os("AGENTMETER_PANEL")
        .map(PathBuf::from)
        .into_iter()
        .chain(data.map(|d| d.join("agentmeter/panel")))
        .chain([PathBuf::from("/usr/share/agentmeter/panel")])
        .find(|d| d.join("shell.qml").is_file())
}

/// Name of the screen in a `niri msg --json focused-output` answer.
fn output_name(json: &[u8]) -> Option<String> {
    let v: serde_json::Value = serde_json::from_slice(json).ok()?;
    v["name"].as_str().map(String::from)
}

/// The screen in use, so the panel opens where the click was. Empty: the compositor decides.
fn focused_output() -> String {
    Command::new("niri")
        .args(["msg", "--json", "focused-output"])
        .stderr(Stdio::null())
        .output()
        .ok()
        .and_then(|o| output_name(&o.stdout))
        .unwrap_or_default()
}

/// Open the panel, or close it when it is open. Only returns when that is not possible.
pub fn toggle() -> String {
    let Some(dir) = find() else {
        return "the panel is not installed (no agentmeter/panel folder found)".into();
    };
    let output = focused_output();
    let running = Command::new("qs")
        .arg("-p")
        .arg(&dir)
        .args(["ipc", "call", "agentmeter", "toggle", &output])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    match running {
        Ok(s) if s.success() => std::process::exit(0),
        Ok(_) => {}
        Err(e) => return format!("cannot start Quickshell (qs): {e}"),
    }
    let mut qs = Command::new("qs");
    qs.arg("--no-duplicate").arg("-p").arg(&dir);
    if let Ok(me) = std::env::current_exe() {
        qs.env("AGENTMETER_BIN", me);
    }
    let e = qs.env("AGENTMETER_OUTPUT", output).exec();
    format!("cannot start Quickshell (qs): {e}")
}

#[cfg(test)]
mod tests {
    use super::output_name;

    #[test]
    fn reads_the_screen_name() {
        assert_eq!(
            output_name(br#"{"name":"HDMI-A-1","make":"x"}"#).as_deref(),
            Some("HDMI-A-1")
        );
        assert_eq!(output_name(b"null"), None);
        assert_eq!(output_name(b""), None);
    }
}

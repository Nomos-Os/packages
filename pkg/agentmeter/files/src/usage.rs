//! Where the numbers come from: `hermes usage --provider <id> --json`. Hermes holds the sign-ins,
//! agentmeter never reads a token or credential file. Results are cached in
//! $XDG_CACHE_HOME/agentmeter/usage.json so the bar does not ask Hermes every few seconds.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::time;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Window {
    pub label: String,
    pub used: f64,
    pub resets_at: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Provider {
    pub id: String,
    pub name: String,
    pub plan: Option<String>,
    pub windows: Vec<Window>,
    pub details: Vec<String>,
    /// Set when Hermes has no sign-in for it or the request failed.
    pub error: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Snapshot {
    pub fetched: i64,
    pub providers: Vec<Provider>,
}

pub fn display_name(id: &str) -> String {
    match id {
        "anthropic" => "Claude",
        "openai-codex" => "Codex",
        "openrouter" => "OpenRouter",
        "nous" => "Nous",
        "copilot" => "Copilot",
        "gemini" => "Gemini",
        other => other,
    }
    .to_string()
}

/// "Current session" → "Session", "Current week"/"Weekly" → "Week".
fn short_label(label: &str) -> String {
    let l = label.to_lowercase();
    if l.contains("session") {
        "Session".into()
    } else if l.contains("week") {
        "Week".into()
    } else {
        label.trim().to_string()
    }
}

/// Turn the JSON document of `hermes usage --json` into a Provider.
pub fn parse(id: &str, json: &str) -> Provider {
    let mut p = Provider {
        id: id.to_string(),
        name: display_name(id),
        plan: None,
        windows: Vec::new(),
        details: Vec::new(),
        error: None,
    };
    let start = json.find('{').unwrap_or(0);
    let doc: Value = match serde_json::from_str(&json[start..]) {
        Ok(v) => v,
        Err(_) => {
            p.error = Some("Hermes sent no usable answer".into());
            return p;
        }
    };
    p.plan = doc["plan"]
        .as_str()
        .filter(|s| !s.is_empty())
        .map(String::from);
    if let Some(reason) = doc["unavailable_reason"].as_str().filter(|s| !s.is_empty()) {
        p.error = Some(reason.to_string());
    }
    for w in doc["windows"].as_array().into_iter().flatten() {
        let Some(used) = w["used_percent"].as_f64() else {
            continue;
        };
        p.windows.push(Window {
            label: short_label(w["label"].as_str().unwrap_or("Limit")),
            used: used.clamp(0.0, 100.0),
            resets_at: w["resets_at"].as_str().and_then(time::parse_rfc3339),
        });
    }
    for d in doc["details"].as_array().into_iter().flatten() {
        if let Some(s) = d.as_str() {
            p.details.push(s.to_string());
        }
    }
    if p.windows.is_empty() && p.error.is_none() {
        p.error = Some("no limits reported".into());
    }
    p
}

/// The hermes program: from the config, else $PATH, else ~/.local/bin (the bar's PATH is short).
pub fn find_hermes(configured: Option<&Path>) -> Option<PathBuf> {
    if let Some(p) = configured {
        return p.is_file().then(|| p.to_path_buf());
    }
    let from_path = std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths)
            .map(|d| d.join("hermes"))
            .find(|p| p.is_file())
    });
    from_path.or_else(|| {
        let p = PathBuf::from(std::env::var_os("HOME")?).join(".local/bin/hermes");
        p.is_file().then_some(p)
    })
}

/// Ask Hermes about one provider. Gives up after `timeout`.
pub fn fetch(hermes: &Path, id: &str, timeout: Duration) -> Provider {
    let failed = |msg: String| Provider {
        error: Some(msg),
        ..parse(id, "{\"windows\":[]}")
    };
    let mut child = match Command::new(hermes)
        .args(["usage", "--provider", id, "--json"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(e) => return failed(format!("could not start Hermes: {e}")),
    };
    let mut stdout = child.stdout.take().expect("piped");
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = stdout.read_to_string(&mut s);
        s
    });
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(st)) => break Some(st),
            Ok(None) if start.elapsed() < timeout => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };
    let out = reader.join().unwrap_or_default();
    match status {
        None => failed("Hermes did not answer in time".into()),
        Some(st) if !st.success() && !out.contains('{') => {
            failed("not signed in with Hermes".into())
        }
        Some(_) => parse(id, &out),
    }
}

pub fn fetch_all(hermes: &Path, ids: &[String]) -> Snapshot {
    // In parallel: each call takes about two seconds
    let handles: Vec<_> = ids
        .iter()
        .map(|id| {
            let (h, id) = (hermes.to_path_buf(), id.clone());
            std::thread::spawn(move || fetch(&h, &id, Duration::from_secs(30)))
        })
        .collect();
    Snapshot {
        fetched: time::now(),
        providers: handles.into_iter().filter_map(|h| h.join().ok()).collect(),
    }
}

pub fn cache_dir() -> PathBuf {
    std::env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")))
        .unwrap_or_else(|| PathBuf::from("/tmp"))
        .join("agentmeter")
}

pub fn load_cache() -> Option<Snapshot> {
    let s = std::fs::read_to_string(cache_dir().join("usage.json")).ok()?;
    serde_json::from_str(&s).ok()
}

pub fn save_cache(snap: &Snapshot) {
    let dir = cache_dir();
    if std::fs::create_dir_all(&dir).is_err() {
        return;
    }
    let tmp = dir.join("usage.json.tmp");
    if let Ok(s) = serde_json::to_string_pretty(snap)
        && std::fs::write(&tmp, s).is_ok()
    {
        let _ = std::fs::rename(tmp, dir.join("usage.json"));
    }
}

/// Should we ask Hermes again? After `refresh` seconds, sooner (`near_refresh`) when a limit is
/// getting close, and right away when a window has reset since or the provider list changed.
pub fn is_stale(
    snap: &Snapshot,
    ids: &[String],
    now: i64,
    refresh: i64,
    near_refresh: i64,
    near: f64,
) -> bool {
    let cached: Vec<&str> = snap.providers.iter().map(|p| p.id.as_str()).collect();
    if cached != ids.iter().map(String::as_str).collect::<Vec<_>>() {
        return true;
    }
    let age = now - snap.fetched;
    let windows = || snap.providers.iter().flat_map(|p| &p.windows);
    if windows().any(|w| w.resets_at.is_some_and(|r| r <= now)) {
        return true;
    }
    let close = windows().any(|w| w.used >= near);
    age >= if close { near_refresh } else { refresh }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CODEX: &str = r#"{
      "provider": "openai-codex", "source": "usage_api", "title": "Account limits", "plan": "Plus",
      "fetched_at": "2026-12-20T18:01:52.009137+00:00",
      "windows": [
        {"label": "Session", "used_percent": 100.0, "resets_at": "2026-12-20T20:06:15+00:00", "detail": null},
        {"label": "Weekly", "used_percent": 16.0, "resets_at": "2026-12-27T15:06:15+00:00", "detail": null}
      ],
      "details": ["You have 1 reset banked - use /usage reset to activate"],
      "unavailable_reason": null
    }"#;

    #[test]
    fn parses_codex() {
        let p = parse("openai-codex", CODEX);
        assert_eq!(p.name, "Codex");
        assert_eq!(p.plan.as_deref(), Some("Plus"));
        assert_eq!(p.error, None);
        assert_eq!(p.windows.len(), 2);
        assert_eq!(p.windows[0].label, "Session");
        assert_eq!(p.windows[0].used, 100.0);
        assert_eq!(p.windows[1].label, "Week");
        assert_eq!(
            p.windows[1].resets_at,
            time::parse_rfc3339("2026-12-27T15:06:15Z")
        );
        assert_eq!(p.details.len(), 1);
    }

    #[test]
    fn parses_claude_labels_and_missing_plan() {
        let p = parse(
            "anthropic",
            r#"{"plan": null, "windows": [{"label": "Current session", "used_percent": 30.0, "resets_at": "2026-12-20T20:40:00+00:00"},
                {"label": "Current week", "used_percent": 146.0, "resets_at": null}], "details": []}"#,
        );
        assert_eq!(p.name, "Claude");
        assert_eq!(p.plan, None);
        assert_eq!(p.windows[0].label, "Session");
        assert_eq!(p.windows[1].label, "Week");
        assert_eq!(p.windows[1].used, 100.0, "clamped");
        assert_eq!(p.windows[1].resets_at, None);
    }

    #[test]
    fn errors_are_kept() {
        let p = parse(
            "x",
            r#"{"windows": [], "unavailable_reason": "no credential"}"#,
        );
        assert_eq!(p.error.as_deref(), Some("no credential"));
        assert_eq!(parse("x", "garbage").error.is_some(), true);
        assert_eq!(
            parse("x", r#"{"windows": []}"#).error.as_deref(),
            Some("no limits reported")
        );
        // noise before the JSON document is skipped
        assert_eq!(
            parse("openai-codex", &format!("warning\n{CODEX}")).error,
            None
        );
    }

    #[test]
    fn staleness() {
        let ids = vec!["openai-codex".to_string()];
        let mut snap = Snapshot {
            fetched: 1000,
            providers: vec![parse("openai-codex", CODEX)],
        };
        snap.providers[0].windows[0].used = 10.0;
        snap.providers[0].windows[0].resets_at = Some(1_000_000);
        snap.providers[0].windows[1].resets_at = Some(1_000_000);
        assert!(!is_stale(&snap, &ids, 1000 + 600, 900, 180, 75.0));
        assert!(is_stale(&snap, &ids, 1000 + 900, 900, 180, 75.0));
        snap.providers[0].windows[0].used = 80.0; // close to the limit: every 3 minutes
        assert!(is_stale(&snap, &ids, 1000 + 180, 900, 180, 75.0));
        snap.providers[0].windows[0].used = 10.0;
        snap.providers[0].windows[0].resets_at = Some(1100); // the window has reset since
        assert!(is_stale(&snap, &ids, 1200, 900, 180, 75.0));
        assert!(is_stale(
            &snap,
            &["anthropic".to_string()],
            1001,
            900,
            180,
            75.0
        ));
    }
}

//! agentmeter: how much of your AI coding agents' session and weekly limits is left.
//! The numbers come from Hermes (`hermes usage`); agentmeter itself never touches a token.

mod panel;
mod render;
mod time;
mod usage;

use std::collections::HashSet;
use std::io::{IsTerminal, Write};
use std::path::PathBuf;
use std::time::Duration;

use usage::Snapshot;

const USAGE: &str = "\
agentmeter: session and weekly limits of your AI coding agents

Usage: agentmeter            show the limits (cached for a few minutes)
       agentmeter --refresh  ask Hermes right now
       agentmeter --json     the same as JSON
       agentmeter panel      open or close the desktop panel: limits, tokens per day and model
       agentmeter watch      keep showing them, updated every 30 seconds
       agentmeter bar        a yami bar module: one JSON line every 30 seconds, plus a
                             notification when a limit passes the warning mark
       agentmeter --version

Settings in ~/.config/agentmeter/config (all optional):
  providers = anthropic, openai-codex   what Hermes should ask for, in this order
  warn = 90                             warn from this percentage on
  refresh = 15                          minutes between two questions to Hermes
  hermes = /path/to/hermes              if it is not on $PATH or in ~/.local/bin";

struct Config {
    providers: Vec<String>,
    warn: f64,
    refresh: i64,
    hermes: Option<PathBuf>,
}

impl Config {
    fn load() -> Config {
        let mut c = Config {
            providers: vec!["anthropic".into(), "openai-codex".into()],
            warn: 90.0,
            refresh: 15 * 60,
            hermes: None,
        };
        let path = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))
            .map(|d| d.join("agentmeter/config"));
        let Some(text) = path.and_then(|p| std::fs::read_to_string(p).ok()) else {
            return c;
        };
        for line in text.lines() {
            let line = line.split('#').next().unwrap_or("").trim();
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            let value = value.trim().trim_matches('"');
            match key.trim() {
                "providers" => {
                    c.providers = value
                        .split([',', ' '])
                        .filter(|s| !s.is_empty())
                        .map(String::from)
                        .collect()
                }
                "warn" => c.warn = value.parse::<f64>().map_or(c.warn, |v| v.clamp(1.0, 100.0)),
                "refresh" => c.refresh = value.parse::<i64>().map_or(c.refresh, |m| m.max(1) * 60),
                "hermes" if !value.is_empty() => c.hermes = Some(PathBuf::from(value)),
                _ => eprintln!("agentmeter: unknown setting {line:?}"),
            }
        }
        c
    }

    /// Cached numbers, or fresh ones from Hermes when they are too old.
    fn snapshot(&self, force: bool) -> Result<Snapshot, String> {
        let now = time::now();
        let near = self.warn - 15.0;
        if !force
            && let Some(s) = usage::load_cache()
            && !usage::is_stale(&s, &self.providers, now, self.refresh, 3 * 60, near)
        {
            return Ok(s);
        }
        let hermes = usage::find_hermes(self.hermes.as_deref())
            .ok_or("Hermes not found (set hermes = /path in ~/.config/agentmeter/config)")?;
        let fresh = usage::fetch_all(&hermes, &self.providers);
        // A failed request should not wipe numbers we already had: keep the old provider then
        let old = usage::load_cache();
        let merged = Snapshot {
            fetched: fresh.fetched,
            providers: fresh
                .providers
                .into_iter()
                .map(|p| match (&p.error, &old) {
                    (Some(_), Some(old)) => old
                        .providers
                        .iter()
                        .find(|o| o.id == p.id && o.error.is_none())
                        .cloned()
                        .unwrap_or(p),
                    _ => p,
                })
                .collect(),
        };
        usage::save_cache(&merged);
        Ok(merged)
    }
}

/// Command for a click on the bar module: the panel, or `watch` in a terminal without Quickshell.
fn click_command() -> String {
    let me = std::env::current_exe()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| "agentmeter".into());
    format!("'{me}' panel || xdg-terminal-exec --title=agentmeter '{me}' watch")
}

/// Tell the user once per window and reset when a limit passes the warning mark.
fn notify(snap: &Snapshot, warn: f64, seen: &mut HashSet<String>) {
    let now = time::now();
    for p in &snap.providers {
        for w in &p.windows {
            if w.used < warn {
                continue;
            }
            let key = format!("{}/{}/{}", p.id, w.label, w.resets_at.unwrap_or(0));
            if !seen.insert(key) {
                continue;
            }
            let when = match w.resets_at {
                Some(t) if t > now => format!(
                    "Back in {} ({}).",
                    time::human(t - now),
                    time::local_clock(t, now)
                ),
                _ => String::new(),
            };
            let title = format!(
                "{}: {:.0}% of the {} limit used",
                p.name,
                w.used,
                w.label.to_lowercase()
            );
            let urgency = if w.used >= 100.0 {
                "critical"
            } else {
                "normal"
            };
            let _ = std::process::Command::new("notify-send")
                .args(["-a", "agentmeter", "-u", urgency, &title, &when])
                .status();
        }
    }
    // remember across restarts of the bar, so a restart does not repeat the same warning
    let file = usage::cache_dir().join("notified");
    let keep: Vec<&String> = seen
        .iter()
        .filter(|k| {
            k.rsplit('/')
                .next()
                .and_then(|t| t.parse::<i64>().ok())
                .is_some_and(|t| t > now || t == 0)
        })
        .collect();
    let _ = std::fs::write(
        file,
        keep.iter().map(|k| format!("{k}\n")).collect::<String>(),
    );
}

fn bar(cfg: &Config) -> ! {
    let click = click_command();
    let mut seen: HashSet<String> = std::fs::read_to_string(usage::cache_dir().join("notified"))
        .unwrap_or_default()
        .lines()
        .map(String::from)
        .collect();
    let mut out = std::io::stdout();
    loop {
        let line = match cfg.snapshot(false) {
            Ok(s) => {
                notify(&s, cfg.warn, &mut seen);
                render::bar_json(&s, time::now(), cfg.warn, &click)
            }
            Err(_) => r#"{"text":"agents ?","icon":"gauge","color":"dim"}"#.to_string(),
        };
        // yami closed the pipe: we are no longer wanted
        if writeln!(out, "{line}").and_then(|_| out.flush()).is_err() {
            std::process::exit(0);
        }
        std::thread::sleep(Duration::from_secs(30));
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let has = |a: &str| args.iter().any(|x| x == a);
    if has("-h") || has("--help") {
        println!("{USAGE}");
        return;
    }
    if has("-V") || has("--version") {
        println!("agentmeter {}", env!("CARGO_PKG_VERSION"));
        return;
    }
    if let Some(bad) = args.iter().find(|a| {
        !matches!(
            a.as_str(),
            "panel" | "watch" | "bar" | "--refresh" | "--json"
        )
    }) {
        eprintln!("agentmeter: unknown option {bad}\n\n{USAGE}");
        std::process::exit(2);
    }
    if has("panel") {
        eprintln!("agentmeter: {}", panel::toggle());
        std::process::exit(1);
    }
    let cfg = Config::load();
    if has("bar") {
        bar(&cfg);
    }
    let color = std::io::stdout().is_terminal() && std::env::var_os("NO_COLOR").is_none();
    if has("watch") {
        let mut force = has("--refresh");
        loop {
            let body = match cfg.snapshot(force) {
                Ok(s) => render::table(&s, time::now(), cfg.warn, color),
                Err(e) => format!("agentmeter: {e}\n"),
            };
            print!("\x1b[H\x1b[2J{body}\nupdates every 30 seconds · close with Ctrl+C\n");
            let _ = std::io::stdout().flush();
            force = false;
            std::thread::sleep(Duration::from_secs(30));
        }
    }
    match cfg.snapshot(has("--refresh")) {
        Ok(s) if has("--json") => {
            println!("{}", serde_json::to_string_pretty(&s).unwrap_or_default())
        }
        Ok(s) => print!("{}", render::table(&s, time::now(), cfg.warn, color)),
        Err(e) => {
            eprintln!("agentmeter: {e}");
            std::process::exit(1);
        }
    }
}

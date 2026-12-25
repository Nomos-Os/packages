//! What the numbers look like: a table for the terminal and one JSON line for the yami bar.

use serde_json::json;

use crate::time;
use crate::usage::{Provider, Snapshot};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Ok,
    Near,
    Over,
}

pub fn level(used: f64, warn: f64) -> Level {
    if used >= warn {
        Level::Over
    } else if used >= warn - 15.0 {
        Level::Near
    } else {
        Level::Ok
    }
}

pub fn meter(used: f64, width: usize) -> String {
    let full = ((used / 100.0) * width as f64)
        .round()
        .clamp(0.0, width as f64) as usize;
    "█".repeat(full) + &"░".repeat(width - full)
}

fn resets(at: Option<i64>, now: i64) -> String {
    match at {
        Some(t) if t > now => format!(
            "resets in {} ({})",
            time::human(t - now),
            time::local_clock(t, now)
        ),
        Some(_) => "resetting now".into(),
        None => String::new(),
    }
}

pub fn table(snap: &Snapshot, now: i64, warn: f64, color: bool) -> String {
    let paint = |l: Level, s: &str| -> String {
        if !color {
            return s.to_string();
        }
        let code = match l {
            Level::Ok => "32",
            Level::Near => "33",
            Level::Over => "31",
        };
        format!("\x1b[{code}m{s}\x1b[0m")
    };
    let bold = |s: &str| {
        if color {
            format!("\x1b[1m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    };
    let dim = |s: &str| {
        if color {
            format!("\x1b[2m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    };

    let mut out = String::new();
    for p in &snap.providers {
        let head = match &p.plan {
            Some(plan) => format!("{} · {plan}", p.name),
            None => p.name.clone(),
        };
        out += &bold(&head);
        out.push('\n');
        if let Some(err) = &p.error
            && p.windows.is_empty()
        {
            out += &format!("  {}\n", dim(err));
            continue;
        }
        for w in &p.windows {
            let l = level(w.used, warn);
            out += &format!(
                "  {:<8} {} {:>4}  {}\n",
                w.label,
                paint(l, &meter(w.used, 20)),
                paint(l, &format!("{:.0}%", w.used)),
                dim(&resets(w.resets_at, now)),
            );
        }
        for d in &p.details {
            out += &format!("  {}\n", dim(d));
        }
    }
    if snap.providers.is_empty() {
        out += "No agents configured.\n";
    }
    let age = now - snap.fetched;
    out += &dim(&format!(
        "updated {} via Hermes",
        if age < 60 {
            "just now".to_string()
        } else {
            format!("{} ago", time::human(age))
        }
    ));
    out.push('\n');
    out
}

/// The part of the bar text for one agent: its fullest window, or when it is used up, when it
/// comes back.
fn bar_part(p: &Provider, now: i64) -> Option<String> {
    let top = p.windows.iter().max_by(|a, b| a.used.total_cmp(&b.used))?;
    Some(if top.used >= 100.0 {
        match top.resets_at {
            Some(t) if t > now => format!("{} full till {}", p.name, time::local_clock(t, now)),
            _ => format!("{} full", p.name),
        }
    } else {
        format!("{} {:.0}%", p.name, top.used)
    })
}

/// One line for a yami bar module (`~/.config/yami/scripts/agents`).
pub fn bar_json(snap: &Snapshot, now: i64, warn: f64, click: &str) -> String {
    let parts: Vec<String> = snap
        .providers
        .iter()
        .filter_map(|p| bar_part(p, now))
        .collect();
    let worst = snap
        .providers
        .iter()
        .flat_map(|p| &p.windows)
        .map(|w| level(w.used, warn))
        .max()
        .unwrap_or(Level::Ok);
    let (text, color) = if parts.is_empty() {
        ("agents ?".to_string(), "dim")
    } else {
        (
            parts.join(" · "),
            match worst {
                Level::Over => "warn",
                Level::Near => "bright",
                Level::Ok => "text",
            },
        )
    };
    json!({ "text": text, "icon": "gauge", "color": color, "click": click }).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::usage::Window;

    fn snap() -> Snapshot {
        let w = |label: &str, used: f64, resets_at| Window {
            label: label.into(),
            used,
            resets_at,
        };
        Snapshot {
            fetched: 1_000,
            providers: vec![
                Provider {
                    id: "anthropic".into(),
                    name: "Claude".into(),
                    plan: None,
                    windows: vec![
                        w("Session", 30.0, Some(13_000)),
                        w("Week", 46.0, Some(200_000)),
                    ],
                    details: vec![],
                    error: None,
                },
                Provider {
                    id: "openai-codex".into(),
                    name: "Codex".into(),
                    plan: Some("Plus".into()),
                    windows: vec![w("Session", 100.0, Some(8_000)), w("Week", 16.0, None)],
                    details: vec!["You have 1 reset banked".into()],
                    error: None,
                },
                Provider {
                    id: "openrouter".into(),
                    name: "OpenRouter".into(),
                    plan: None,
                    windows: vec![],
                    details: vec![],
                    error: Some("not signed in with Hermes".into()),
                },
            ],
        }
    }

    #[test]
    fn levels_and_meters() {
        assert_eq!(level(10.0, 90.0), Level::Ok);
        assert_eq!(level(75.0, 90.0), Level::Near);
        assert_eq!(level(90.0, 90.0), Level::Over);
        assert_eq!(meter(0.0, 4), "░░░░");
        assert_eq!(meter(50.0, 4), "██░░");
        assert_eq!(meter(100.0, 4), "████");
    }

    #[test]
    fn table_without_color() {
        let t = table(&snap(), 1_000 + 120, 90.0, false);
        assert!(t.contains("Claude\n"));
        assert!(t.contains("Codex · Plus\n"));
        assert!(t.contains("  Session  ██████░░░░░░░░░░░░░░  30%  resets in 3h 18m"));
        assert!(t.contains(" 100%  resets in 1h 54m"));
        assert!(t.contains("  You have 1 reset banked\n"));
        assert!(t.contains("OpenRouter\n  not signed in with Hermes\n"));
        assert!(t.ends_with("updated 2m ago via Hermes\n"));
        assert!(!t.contains('\x1b'));
    }

    #[test]
    fn bar_line() {
        let v: serde_json::Value =
            serde_json::from_str(&bar_json(&snap(), 1_000, 90.0, "agentmeter watch")).unwrap();
        let text = v["text"].as_str().unwrap();
        assert!(text.starts_with("Claude 46% · Codex full till "), "{text}");
        assert_eq!(v["color"], "warn");
        assert_eq!(v["icon"], "gauge");
        assert_eq!(v["click"], "agentmeter watch");

        let empty = Snapshot {
            fetched: 0,
            providers: vec![],
        };
        let v: serde_json::Value = serde_json::from_str(&bar_json(&empty, 0, 90.0, "")).unwrap();
        assert_eq!(v["text"], "agents ?");
        assert_eq!(v["color"], "dim");
    }
}

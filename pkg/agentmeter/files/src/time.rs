//! The little bit of time handling we need, without a date crate: RFC 3339 → Unix seconds,
//! "3h 22m" durations and local clock times through libc.

pub fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

/// Days since 1970-01-01 for a civil date (Howard Hinnant's algorithm).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// `2026-12-20T20:40:00+00:00`, `…:52.009137+01:00` or `…Z` → Unix seconds.
pub fn parse_rfc3339(s: &str) -> Option<i64> {
    let s = s.trim();
    let num = |a: usize, b: usize| s.get(a..b)?.parse::<i64>().ok();
    let (y, mo, d) = (num(0, 4)?, num(5, 7)?, num(8, 10)?);
    let (h, mi, se) = (num(11, 13)?, num(14, 16)?, num(17, 19)?);
    if s.get(4..5)? != "-" || !matches!(s.get(10..11)?, "T" | "t" | " ") {
        return None;
    }
    let mut rest = &s[19..];
    if let Some(frac) = rest.strip_prefix('.') {
        rest = frac.trim_start_matches(|c: char| c.is_ascii_digit());
    }
    let offset = match rest {
        "" | "Z" | "z" => 0,
        _ => {
            let sign = match rest.get(..1)? {
                "+" => 1,
                "-" => -1,
                _ => return None,
            };
            let oh = rest.get(1..3)?.parse::<i64>().ok()?;
            let om = rest.get(4..6)?.parse::<i64>().ok()?;
            sign * (oh * 3600 + om * 60)
        }
    };
    Some(days_from_civil(y, mo, d) * 86_400 + h * 3600 + mi * 60 + se - offset)
}

/// "2d 15h", "3h 22m", "12m", "<1m".
pub fn human(secs: i64) -> String {
    let m = secs.max(0) / 60;
    let (d, h, m) = (m / 1440, m / 60 % 24, m % 60);
    match (d, h) {
        (0, 0) if m == 0 => "<1m".into(),
        (0, 0) => format!("{m}m"),
        (0, _) => format!("{h}h {m}m"),
        _ => format!("{d}d {h}h"),
    }
}

/// Local clock time: "21:06" today, "Wed 10:00" further away.
pub fn local_clock(epoch: i64, now: i64) -> String {
    let t = epoch as libc::time_t;
    // SAFETY: localtime_r only writes into the struct we hand it.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&t, &mut tm) }.is_null() {
        return String::new();
    }
    let hm = format!("{:02}:{:02}", tm.tm_hour, tm.tm_min);
    if epoch - now < 20 * 3600 {
        hm
    } else {
        const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
        format!("{} {hm}", DAYS[tm.tm_wday.rem_euclid(7) as usize])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_hermes_timestamps() {
        assert_eq!(parse_rfc3339("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(
            parse_rfc3339("2026-12-20T20:40:00+00:00"),
            Some(1_797_799_200)
        );
        assert_eq!(
            parse_rfc3339("2026-12-20T21:40:00+01:00"),
            parse_rfc3339("2026-12-20T20:40:00Z")
        );
        assert_eq!(
            parse_rfc3339("2026-12-20T18:01:52.009137+00:00"),
            Some(1_797_789_712)
        );
        assert_eq!(
            parse_rfc3339("2024-02-29T12:00:00-05:30"),
            Some(1_709_227_800)
        );
        assert_eq!(parse_rfc3339("yesterday"), None);
        assert_eq!(parse_rfc3339(""), None);
    }

    #[test]
    fn human_durations() {
        assert_eq!(human(-5), "<1m");
        assert_eq!(human(59), "<1m");
        assert_eq!(human(12 * 60), "12m");
        assert_eq!(human(3 * 3600 + 22 * 60 + 5), "3h 22m");
        assert_eq!(human(2 * 86_400 + 15 * 3600 + 59), "2d 15h");
    }
}

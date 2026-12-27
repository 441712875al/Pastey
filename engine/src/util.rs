//! Small pure helpers shared by the UI and the store.

/// Replace control whitespace with visible symbols when requested, otherwise
/// collapse everything to a single line. Mirrors Maccy's "Show special symbols".
pub fn one_line(input: &str, special: bool) -> String {
    let mut out = String::with_capacity(input.len().min(512));
    let mut chars = input.chars().peekable();
    let mut prev_space = false;
    while let Some(ch) = chars.next() {
        match ch {
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next();
                }
                out.push(if special { '⏎' } else { ' ' });
                prev_space = false;
            }
            '\n' | '\u{2028}' | '\u{2029}' => {
                out.push(if special { '⏎' } else { ' ' });
                prev_space = false;
            }
            '\t' => {
                out.push(if special { '⇥' } else { ' ' });
                prev_space = false;
            }
            ' ' => {
                if special || !prev_space {
                    out.push(' ');
                }
                prev_space = true;
            }
            c if c.is_control() => {}
            c => {
                out.push(c);
                prev_space = false;
            }
        }
    }
    if special {
        // Make leading/trailing whitespace visible, as Maccy does.
        let leading = out.chars().take_while(|c| *c == ' ').count();
        let trailing = out.chars().rev().take_while(|c| *c == ' ').count();
        if leading > 0 || trailing > 0 {
            let mut marked = String::with_capacity(out.len() + 4);
            for _ in 0..leading {
                marked.push('␣');
            }
            let trimmed_len = out.chars().count().saturating_sub(leading + trailing);
            marked.extend(out.chars().skip(leading).take(trimmed_len));
            for _ in 0..trailing {
                marked.push('␣');
            }
            return marked;
        }
    }
    out.trim().to_string()
}

pub fn truncate_chars(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        return s.to_string();
    }
    if max_chars == 0 {
        return String::new();
    }
    let mut out: String = s.chars().take(max_chars.saturating_sub(1)).collect();
    out.push('…');
    out
}

#[allow(dead_code)]
pub fn human_size(bytes: u64) -> String {
    const UNITS: [&str; 4] = ["B", "KB", "MB", "GB"];
    let mut value = bytes as f64;
    let mut unit = 0;
    while value >= 1024.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    if unit == 0 {
        format!("{} {}", bytes, UNITS[0])
    } else {
        format!("{:.1} {}", value, UNITS[unit])
    }
}

#[allow(dead_code)]
pub fn relative_time(now_ms: i64, then_ms: i64) -> String {
    let delta = (now_ms - then_ms).max(0) / 1000;
    match delta {
        0..=4 => "just now".into(),
        5..=59 => format!("{delta}s ago"),
        60..=3599 => format!("{}m ago", delta / 60),
        3600..=86399 => format!("{}h ago", delta / 3600),
        86400..=2_591_999 => format!("{}d ago", delta / 86400),
        _ => format!("{}mo ago", delta / 2_592_000),
    }
}

/// Parse `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa` (the `#` is optional) into
/// normalized RGBA components. Used for the hex colour swatch.
#[allow(dead_code)]
pub fn parse_hex_color(input: &str) -> Option<(f64, f64, f64, f64)> {
    let s = input.trim();
    let hex = s.strip_prefix('#').unwrap_or(s);
    if !hex.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let nibble = |i: usize| -> Option<u8> {
        hex.as_bytes()
            .get(i)
            .and_then(|b| (*b as char).to_digit(16))
            .map(|v| v as u8)
    };
    let (r, g, b, a) = match hex.len() {
        3 => (nibble(0)? * 17, nibble(1)? * 17, nibble(2)? * 17, 255),
        4 => (
            nibble(0)? * 17,
            nibble(1)? * 17,
            nibble(2)? * 17,
            nibble(3)? * 17,
        ),
        6 => (
            nibble(0)? * 16 + nibble(1)?,
            nibble(2)? * 16 + nibble(3)?,
            nibble(4)? * 16 + nibble(5)?,
            255,
        ),
        8 => (
            nibble(0)? * 16 + nibble(1)?,
            nibble(2)? * 16 + nibble(3)?,
            nibble(4)? * 16 + nibble(5)?,
            nibble(6)? * 16 + nibble(7)?,
        ),
        _ => return None,
    };
    Some((
        r as f64 / 255.0,
        g as f64 / 255.0,
        b as f64 / 255.0,
        a as f64 / 255.0,
    ))
}

/// FNV-1a, 64-bit. Used for clipboard content de-duplication.
pub fn fnv1a64(parts: &[&[u8]]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for part in parts {
        for byte in *part {
            hash ^= *byte as u64;
            hash = hash.wrapping_mul(0x100000001b3);
        }
        hash ^= 0xff;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_line_collapses_and_marks() {
        assert_eq!(one_line("hello\nworld\t!", false), "hello world !");
        assert_eq!(one_line("a\nb", true), "a⏎b");
        assert_eq!(one_line("  hi  ", true), "␣␣hi␣␣");
    }

    #[test]
    fn hex_colors() {
        assert_eq!(parse_hex_color("#fff"), Some((1.0, 1.0, 1.0, 1.0)));
        assert_eq!(
            parse_hex_color("ff000080"),
            Some((1.0, 0.0, 0.0, 128.0 / 255.0))
        );
        assert!(parse_hex_color("not-a-color").is_none());
        assert!(parse_hex_color("12345").is_none());
    }

    #[test]
    fn sizes_and_times() {
        assert_eq!(human_size(999), "999 B");
        assert_eq!(human_size(2048), "2.0 KB");
        assert_eq!(relative_time(10_000, 10_000), "just now");
        assert_eq!(relative_time(120_000, 0), "2m ago");
        assert_eq!(truncate_chars("abcdef", 4), "abc…");
    }

    #[test]
    fn hash_is_stable() {
        assert_eq!(fnv1a64(&[b"abc"]), fnv1a64(&[b"abc"]));
        assert_ne!(fnv1a64(&[b"a", b"bc"]), fnv1a64(&[b"ab", b"c"]));
        assert_ne!(fnv1a64(&[b"abc"]), fnv1a64(&[b"abd"]));
    }
}

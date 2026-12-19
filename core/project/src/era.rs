//! Non-destructive, single-token edits in a platform block. Return the exact
//! UTF-8 range to the native writer, preserving comments, quotes and newlines.
use std::ops::Range;
fn digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}
pub fn valid(s: &str) -> bool {
    let main = if let Some((head, build)) = s.split_once('(') {
        if !build.strip_suffix(')').is_some_and(digits) {
            return false;
        }
        head
    } else {
        s
    };
    main.split('.').all(digits)
}
pub fn precedes(a: &str, b: &str) -> bool {
    fn parts(s: &str) -> Vec<u64> {
        s.split('(')
            .next()
            .unwrap_or("")
            .split('.')
            .filter_map(|v| v.parse().ok())
            .collect()
    }
    let mut a = parts(a);
    let mut b = parts(b);
    let size = a.len().max(b.len());
    a.resize(size, 0);
    b.resize(size, 0);
    a < b
}
fn section<'a>(src: &'a str, key: &str) -> Option<&'a str> {
    let mut start = None;
    let mut depth = 0;
    let mut offset = 0;
    for line in src.split_inclusive('\n') {
        let s = line.trim_start();
        let indent = line.len() - s.len();
        if !s.is_empty() && !s.starts_with('#') {
            if let Some(i) = start {
                if indent <= depth {
                    return Some(&src[i..offset]);
                }
            } else if s
                .strip_prefix(key)
                .is_some_and(|tail| tail.starts_with(':'))
                && (key != "platforms" || indent == 0)
            {
                start = Some(offset + indent + key.len() + 1);
                depth = indent;
            }
        }
        offset += line.len();
    }
    start.map(|i| &src[i..])
}
pub fn block<'a>(src: &'a str, key: &str) -> Option<(&'a str, bool)> {
    let platforms = section(src, "platforms")?;
    if let Some(body) = section(platforms, key) {
        return Some((body, false));
    }
    if matches!(key, "ios" | "macos") {
        return Some((section(platforms, "apple")?, true));
    }
    None
}
pub fn field(src: &str, key: &str, field: &str) -> Option<Range<usize>> {
    let (body, _) = block(src, key)?;
    let mut offset = body.as_ptr() as usize - src.as_ptr() as usize;
    let mut quote = None;
    let mut comment = false;
    let mut boundary = true;
    for (index, c) in body.char_indices() {
        if c == '\n' {
            comment = false;
            boundary = true;
            continue;
        }
        if comment {
            continue;
        }
        if let Some(q) = quote {
            if c == q {
                quote = None
            }
            continue;
        }
        if c == '#' {
            comment = true;
            continue;
        }
        if matches!(c, '\'' | '"') {
            quote = Some(c);
            continue;
        }
        if boundary {
            if let Some(rest) = body[index..]
                .strip_prefix(field)
                .and_then(|s| s.trim_start_matches([' ', '\t']).strip_prefix(':'))
            {
                let token = rest.trim_start_matches([' ', '\t']);
                let (begin, end) = match token.chars().next()? {
                    q @ ('"' | '\'') => (1, 1 + token[1..].find(q)?),
                    _ => (
                        0,
                        token
                            .find(|c: char| c.is_whitespace() || ",}#".contains(c))
                            .unwrap_or(token.len()),
                    ),
                };
                offset += body.len() - token.len();
                return (end > begin).then_some(offset + begin..offset + end);
            }
        }
        boundary = c.is_whitespace() || matches!(c, '{' | ',');
    }
    None
}
/// Missing runtime evidence and stale citations always require review.
#[no_mangle]
pub extern "C" fn faber_era_attention_v1(
    pinned: bool,
    era: bool,
    floor: bool,
    stale: bool,
) -> bool {
    !pinned || era || floor || stale
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn edits_only_field() {
        let input="platforms:\r\n  apple: # targetOS: 1\r\n    minOS: 26\r\n    targetOS: '26.1'\r\nproject: {}\r\n";
        assert_eq!(&input[field(input, "ios", "targetOS").unwrap()], "26.1");
        assert!(valid("26.1(123)"));
        assert!(!valid("26.\n1"));
        assert!(!precedes("26.0", "26"));
        assert!(precedes("26.9", "26.10"))
    }
}

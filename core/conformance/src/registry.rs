//! Shared detector suppression, HIG pack validation, and surface brief planning.
pub fn token(generated: bool, stem: bool, css: bool, theme: bool, extra: bool) -> bool {
    generated || stem || (!css && theme) || extra
}
pub fn noncolor(hex: bool, ctor: bool, mask: bool, context: bool, bound: bool, prop: bool) -> bool {
    hex && !ctor && (mask || context || (bound && !prop))
}
pub fn detector(hit: bool, allowed: bool, generated: bool, exempt: bool) -> bool {
    hit && !allowed && !generated && !exempt
}
pub fn brief(valid: bool, empty: bool, unknown: bool, fits: bool, more: bool) -> u8 {
    if !valid {
        0
    } else if empty {
        1
    } else if unknown {
        2
    } else if fits {
        3
    } else if more {
        4
    } else {
        5
    }
}
pub fn alias(present: bool, repeat: bool, canonical: bool, reserved: bool) -> u8 {
    if !present {
        return 0;
    }
    u8::from(repeat) | (u8::from(canonical) << 1) | (u8::from(reserved) << 2)
}
pub fn validation(
    complete: bool,
    measured: bool,
    threshold: bool,
    golden: bool,
    rubric: bool,
    advisory: bool,
) -> u8 {
    u8::from(!complete)
        | (u8::from(measured && !(threshold && golden)) << 1)
        | (u8::from(rubric && !advisory) << 2)
}
pub fn mapping(key: bool, alias: bool, occupied: bool) -> bool {
    key && !(alias && occupied)
}
pub fn reference(complete: bool, known: bool) -> u8 {
    if !complete {
        1
    } else if !known {
        2
    } else {
        0
    }
}
pub fn file_test(parent: bool, dir: bool, dotted: bool, pascal: bool) -> bool {
    parent || (!dir && (dotted || pascal))
}

fn target(key: &str) -> Option<&'static str> {
    Some(match key {
        "apple" | "macos" => "macos",
        "win" | "windows" => "windows",
        "harmony" | "harmonyos" => "harmonyos",
        "linux" => "linux",
        "ios" => "ios",
        "android" => "android",
        "web" => "web",
        _ => return None,
    })
}
fn brief_plan(f: &[&str]) -> Option<String> {
    let (&unknown, items) = f.split_first()?;
    if !items.len().is_multiple_of(3) {
        return None;
    }
    let cards = items
        .as_chunks::<3>()
        .0
        .iter()
        .map(|a| {
            Some((
                a[0].parse::<usize>().ok()?,
                a[1].parse::<usize>().ok()?,
                a[2] == "1",
            ))
        })
        .collect::<Option<Vec<_>>>()?;
    let mut keep = cards.len();
    let (mut must, mut ban, mut golden) = (3, 2, true);
    loop {
        let lines = 3
            + usize::from(keep < cards.len())
            + cards
                .iter()
                .take(keep)
                .map(|&(a, b, c)| 1 + a.min(must) + b.min(ban) + usize::from(c && golden))
                .sum::<usize>();
        match brief(
            true,
            cards.is_empty(),
            unknown == "1",
            lines <= 40,
            keep > 1,
        ) {
            1 => return Some("[1,0,0,0,false]".into()),
            2 => return Some("[2,0,0,0,false]".into()),
            3 => return Some(format!("[3,{keep},{must},{ban},{golden}]")),
            4 => {
                keep = (keep - 1).min(36);
                must = 2;
                ban = 1;
            }
            _ => {
                must = 2;
                ban = 1;
                golden = false;
            }
        }
    }
}
pub fn generated(dir: bool, all: bool, token: bool) -> bool {
    dir && (all || token)
}
pub fn hotkey(
    local: bool,
    continuation: bool,
    previous: bool,
    binding: bool,
    owner: bool,
    header: bool,
) -> bool {
    local
        || if continuation {
            previous
        } else {
            !binding && !owner && header
        }
}
pub fn placeholder(hit: bool, before: bool, after: bool, key: bool) -> bool {
    hit && !(before || after || key)
}
pub fn diagnostic(
    hit: bool,
    allow: bool,
    token: bool,
    guard: bool,
    test: bool,
    fallback: bool,
) -> bool {
    hit && !(allow || token || guard || test || fallback)
}
fn generated_source(f: &[&str]) -> Option<bool> {
    let [lang, dir, file] = f else { return None };
    let [dir] = crate::grading::bits(&[dir])?;
    let token = match *lang {
        "swift" => *file == "DS.swift",
        "web" => matches!(*file, "tokens.css" | "gtk-tokens.css"),
        "rust" => *file == "ds_tokens.rs",
        "xaml" => *file == "DSResources.xaml",
        "kotlin" => *file == "DSTokens.kt",
        "arkts" => *file == "DSTokens.ets",
        "csharp" => false,
        _ => return None,
    };
    Some(generated(dir, *lang == "csharp", token))
}
fn cs_rule(f: &[&str]) -> Option<String> {
    let (&kind, flags) = f.split_first()?;
    let [hit, allowed, tokens, guarded, tests, ast] = crate::grading::bits(flags)?;
    let (rule, color, ime, placeholder, fallback) = match kind {
        "framework" => ("SDK-004", false, false, false, false),
        "color" | "hex" => ("TOK-002", true, false, false, false),
        "fallback" => ("TOK-002", true, false, false, true),
        "ime" => ("STA-001", false, true, false, false),
        "placeholder" => ("OPT-003", false, false, true, false),
        _ => return None,
    };
    let report = diagnostic(
        hit,
        allowed,
        tokens && color,
        guarded && ime,
        tests && placeholder,
        ast && fallback,
    );
    Some(format!("{:?}", if report { rule } else { "" }))
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    use crate::grading::bits;
    Some(match op {
        "generated" => generated_source(f)?.to_string(),
        "cs-rule" => return cs_rule(f),
        "hotkey" => {
            let [a, b, c, d, e, g] = bits(f)?;
            hotkey(a, b, c, d, e, g).to_string()
        }
        "placeholder" => {
            let [a, b, c, d] = bits(f)?;
            placeholder(a, b, c, d).to_string()
        }
        "token" => {
            let [a, b, c, d, e] = bits(f)?;
            token(a, b, c, d, e).to_string()
        }
        "noncolor" => {
            let [a, b, c, d, e, g] = bits(f)?;
            noncolor(a, b, c, d, e, g).to_string()
        }
        "detector" => {
            let [a, b, c, d] = bits(f)?;
            detector(a, b, c, d).to_string()
        }
        "test-file" => {
            let [a, b, c, d] = bits(f)?;
            file_test(a, b, c, d).to_string()
        }
        "mapping" => {
            let [a, b, c] = bits(f)?;
            mapping(a, b, c).to_string()
        }
        "alias" => {
            let [a, b, c, d] = bits(f)?;
            alias(a, b, c, d).to_string()
        }
        "rule-meta" => {
            let [a, b, c, d, e, g] = bits(f)?;
            validation(a, b, c, d, e, g).to_string()
        }
        "reference" => {
            let [a, b] = bits(f)?;
            reference(a, b).to_string()
        }
        "brief-platform" if f.len() == 1 => format!("{:?}", target(f[0]).unwrap_or("")),
        "brief" => return brief_plan(f),
        "patterns" if f.len() == 3 => (f[0] == "9" && f[1] == "9" && f[2] == "1").to_string(),
        "stale-filter" => {
            let [first, first_stale, second_stale] = bits(f)?;
            (if first { first_stale } else { second_stale }).to_string()
        }
        _ => return crate::guidelines::decide(op, f),
    })
}

#[test]
fn plans() {
    assert_eq!(brief_plan(&["0"]).as_deref(), Some("[1,0,0,0,false]"));
    let mut cards = vec!["0"];
    for _ in 0..8 {
        cards.extend(["4", "4", "1"]);
    }
    assert_eq!(brief_plan(&cards).as_deref(), Some("[3,7,2,1,true]"));
    assert_eq!(target("apple"), Some("macos"));
    assert_eq!(validation(false, true, false, false, true, false), 7);
}

#[test]
fn diagnostics() {
    assert_eq!(
        generated_source(&["web", "1", "gtk-tokens.css"]),
        Some(true)
    );
    assert_eq!(generated_source(&["web", "1", "app.css"]), Some(false));
    assert_eq!(generated_source(&["swift", "0", "DS.swift"]), Some(false));
    assert_eq!(generated_source(&["csharp", "1", "View.cs"]), Some(true));
    for kind in [
        "framework",
        "ime",
        "placeholder",
        "color",
        "fallback",
        "hex",
    ] {
        let run = |flags: [&str; 5]| {
            cs_rule(&[kind, "1", flags[0], flags[1], flags[2], flags[3], flags[4]]).unwrap()
        };
        assert_ne!(run(["0"; 5]), r#""""#);
        for (i, suppressed) in [
            true,
            matches!(kind, "color" | "fallback" | "hex"),
            kind == "ime",
            kind == "placeholder",
            kind == "fallback",
        ]
        .into_iter()
        .enumerate()
        {
            let mut flags = ["0"; 5];
            flags[i] = "1";
            assert_eq!(run(flags) == r#""""#, suppressed, "{kind} {i}");
        }
    }
}

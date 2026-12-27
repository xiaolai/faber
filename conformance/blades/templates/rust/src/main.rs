#![forbid(unsafe_code)]
//! Standalone Faber Rust Plugin (`stdio-jsonrpc`) implementing all 5 universal hooks.
//! Zero external crates, zero unsafe code, real FIPS 180-4 SHA-256 digests.
//!
//! When embedding inside the Faber microkernel workspace, pair with `faber-blade-abi`
//! (`Fbm2Slot`, `FBC2`, `capability_gate`) for zero-copy frame transport.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, BufRead, Read, Write};
use std::path::{Component, Path, PathBuf};

const BLADE_ID: &str = "template.rust";
const DISPLAY_NAME: &str = "Template Rust Plugin";
const MAGIC_HEADER: &[u8] = b"FABER-PLUGIN-V1";

#[derive(Clone, Debug)]
enum Json {
    Null,
    Bool(bool),
    Num(String),
    Str(String),
    Arr(Vec<Json>),
    Obj(BTreeMap<String, Json>),
}

impl Json {
    fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(s) => Some(s.as_str()),
            _ => None,
        }
    }
    fn as_bool(&self) -> Option<bool> {
        match self {
            Json::Bool(b) => Some(*b),
            _ => None,
        }
    }
    fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(m) => m.get(key),
            _ => None,
        }
    }
    fn to_json(&self) -> String {
        match self {
            Json::Null => "null".to_string(),
            Json::Bool(true) => "true".to_string(),
            Json::Bool(false) => "false".to_string(),
            Json::Num(n) => n.clone(),
            Json::Str(s) => json_escape(s),
            Json::Arr(items) => {
                let parts: Vec<String> = items.iter().map(Json::to_json).collect();
                format!("[{}]", parts.join(","))
            }
            Json::Obj(map) => {
                let parts: Vec<String> = map
                    .iter()
                    .map(|(k, v)| format!("{}:{}", json_escape(k), v.to_json()))
                    .collect();
                format!("{{{}}}", parts.join(","))
            }
        }
    }
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

struct Parser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> Parser<'a> {
    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() && self.bytes[self.pos].is_ascii_whitespace() {
            self.pos += 1;
        }
    }
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }
    fn parse(&mut self) -> Result<Json, String> {
        self.skip_ws();
        match self.peek() {
            Some(b'{') => self.parse_obj(),
            Some(b'[') => self.parse_arr(),
            Some(b'"') => self.parse_str().map(Json::Str),
            Some(b't') => self.expect(b"true").map(|_| Json::Bool(true)),
            Some(b'f') => self.expect(b"false").map(|_| Json::Bool(false)),
            Some(b'n') => self.expect(b"null").map(|_| Json::Null),
            Some(b'-') | Some(b'0'..=b'9') => self.parse_num(),
            _ => Err("invalid JSON token".to_string()),
        }
    }
    fn expect(&mut self, lit: &[u8]) -> Result<(), String> {
        if self.bytes[self.pos..].starts_with(lit) {
            self.pos += lit.len();
            Ok(())
        } else {
            Err("unexpected literal".to_string())
        }
    }
    fn parse_str(&mut self) -> Result<String, String> {
        if self.peek() != Some(b'"') {
            return Err("expected string".to_string());
        }
        self.pos += 1;
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            self.pos += 1;
            if b == b'"' {
                return Ok(out);
            }
            if b == b'\\' {
                let esc = *self.bytes.get(self.pos).ok_or("unterminated escape")?;
                self.pos += 1;
                match esc {
                    b'"' => out.push('"'),
                    b'\\' => out.push('\\'),
                    b'/' => out.push('/'),
                    b'n' => out.push('\n'),
                    b'r' => out.push('\r'),
                    b't' => out.push('\t'),
                    b'b' => out.push('\x08'),
                    b'f' => out.push('\x0c'),
                    b'u' => {
                        let end = self.pos + 4;
                        let hex = std::str::from_utf8(self.bytes.get(self.pos..end).ok_or("short unicode")?)
                            .map_err(|_| "bad unicode")?;
                        let code = u32::from_str_radix(hex, 16).map_err(|_| "bad hex")?;
                        if let Some(ch) = char::from_u32(code) {
                            out.push(ch);
                        }
                        self.pos = end;
                    }
                    _ => return Err("unsupported escape".to_string()),
                }
            } else if b < 0x80 {
                out.push(b as char);
            } else {
                let start = self.pos - 1;
                let rest = &self.bytes[start..];
                let s = std::str::from_utf8(rest).map_err(|e| {
                    let valid = e.valid_up_to();
                    std::str::from_utf8(&rest[..valid]).unwrap_or("")
                });
                let ch = match s {
                    Ok(valid) => valid.chars().next().ok_or("utf8")?,
                    Err(valid) => valid.chars().next().ok_or("utf8")?,
                };
                out.push(ch);
                self.pos = start + ch.len_utf8();
            }
        }
        Err("unterminated string".to_string())
    }
    fn parse_num(&mut self) -> Result<Json, String> {
        let start = self.pos;
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            if b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.' | b'e' | b'E') {
                self.pos += 1;
            } else {
                break;
            }
        }
        Ok(Json::Num(String::from_utf8_lossy(&self.bytes[start..self.pos]).into_owned()))
    }
    fn parse_arr(&mut self) -> Result<Json, String> {
        self.pos += 1;
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(Json::Arr(items));
        }
        loop {
            items.push(self.parse()?);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b']') => {
                    self.pos += 1;
                    return Ok(Json::Arr(items));
                }
                _ => return Err("expected ',' or ']'".to_string()),
            }
        }
    }
    fn parse_obj(&mut self) -> Result<Json, String> {
        self.pos += 1;
        let mut map = BTreeMap::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(Json::Obj(map));
        }
        loop {
            self.skip_ws();
            let key = self.parse_str()?;
            self.skip_ws();
            if self.peek() != Some(b':') {
                return Err("expected ':'".to_string());
            }
            self.pos += 1;
            let val = self.parse()?;
            map.insert(key, val);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(Json::Obj(map));
                }
                _ => return Err("expected ',' or '}'".to_string()),
            }
        }
    }
}

fn parse_json(text: &str) -> Result<Json, String> {
    let mut parser = Parser { bytes: text.as_bytes(), pos: 0 };
    let val = parser.parse()?;
    parser.skip_ws();
    if parser.pos != parser.bytes.len() {
        return Err("trailing characters in JSON".to_string());
    }
    Ok(val)
}

// Compact FIPS 180-4 SHA-256 (zero dependencies, zero unsafe).
fn sha256_hex(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64) * 8;
    let mut msg = data.to_vec();
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([chunk[i * 4], chunk[i * 4 + 1], chunk[i * 4 + 2], chunk[i * 4 + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh.wrapping_add(s1).wrapping_add(ch).wrapping_add(K[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }
    let mut out = String::with_capacity(64);
    for word in h {
        out.push_str(&format!("{:08x}", word));
    }
    out
}

fn safe_file(raw: &str) -> Option<PathBuf> {
    if raw.is_empty() || raw.contains('\0') {
        return None;
    }
    let path = Path::new(raw);
    if path.components().any(|c| matches!(c, Component::ParentDir)) {
        return None;
    }
    let meta = fs::symlink_metadata(path).ok()?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return None;
    }
    fs::canonicalize(path).ok()
}

fn check_magic(path: &Path) -> Result<(), &'static str> {
    let mut f = File::open(path).map_err(|_| "unreadable")?;
    let mut buf = [0u8; 512];
    let n = f.read(&mut buf).map_err(|_| "unreadable")?;
    let head = &buf[..n];
    if head.is_empty() || head.contains(&0) {
        return Err("binaryOrEmpty");
    }
    if !head.starts_with(MAGIC_HEADER) {
        return Err("missingMagicHeader");
    }
    let limit = head.len().min(128);
    if head[..limit].windows(5).any(|w| w == b"%PDF-")
        || head[..limit].windows(8).any(|w| w == b"\x89PNG\r\n\x1a\n")
    {
        return Err("polyglotRejected");
    }
    Ok(())
}

fn receipt(status: &str, findings: Vec<Json>, summary: &str) -> Json {
    let exit_code = match status {
        "PASS" => 0,
        "SKIPPED" => 3,
        _ => 1,
    };
    let blocking = findings
        .iter()
        .filter(|f| f.get("severity").and_then(Json::as_str) == Some("blocking"))
        .count();
    let advisory = findings.len() - blocking;
    let mut m = BTreeMap::new();
    m.insert("schema".to_string(), Json::Str("audit-receipt.v2".to_string()));
    m.insert("source".to_string(), Json::Str(BLADE_ID.to_string()));
    m.insert("status".to_string(), Json::Str(status.to_string()));
    m.insert("exitCode".to_string(), Json::Num(exit_code.to_string()));
    m.insert("blocking".to_string(), Json::Num(blocking.to_string()));
    m.insert("advisory".to_string(), Json::Num(advisory.to_string()));
    m.insert("summary".to_string(), Json::Str(summary.to_string()));
    m.insert("findings".to_string(), Json::Arr(findings));
    let digest = sha256_hex(Json::Obj(m.clone()).to_json().as_bytes());
    m.insert("digest".to_string(), Json::Str(digest));
    Json::Obj(m)
}

fn load_manifest() -> Json {
    let exe_dir = std::env::current_exe().ok().and_then(|p| p.parent().map(Path::to_path_buf));
    let candidates = [
        Some(PathBuf::from("blade.json")),
        exe_dir.as_ref().map(|d| d.join("../../blade.json")),
        exe_dir.as_ref().map(|d| d.join("../blade.json")),
    ];
    for cand in candidates.into_iter().flatten() {
        if let Ok(text) = fs::read_to_string(cand) {
            if let Ok(parsed) = parse_json(&text) {
                return parsed;
            }
        }
    }
    let mut m = BTreeMap::new();
    m.insert("id".to_string(), Json::Str(BLADE_ID.to_string()));
    m.insert("displayName".to_string(), Json::Str(DISPLAY_NAME.to_string()));
    Json::Obj(m)
}

fn handle_match(params: &Json) -> Json {
    let raw = params.get("path").and_then(Json::as_str).unwrap_or("");
    let matched = safe_file(raw).map(|p| check_magic(&p).is_ok()).unwrap_or(false);
    let mut m = BTreeMap::new();
    m.insert("matches".to_string(), Json::Bool(matched));
    m.insert("confidence".to_string(), Json::Num(if matched { "96" } else { "0" }.to_string()));
    m.insert(
        "mediaType".to_string(),
        Json::Str(if matched { "application/x-faber-custom" } else { "" }.to_string()),
    );
    Json::Obj(m)
}

fn handle_inspect(params: &Json) -> Json {
    let raw = params.get("sourcePath").and_then(Json::as_str).unwrap_or("");
    let Some(path) = safe_file(raw) else {
        return receipt("SKIPPED", vec![], "Source artifact missing or unreadable.");
    };
    if let Err(reason) = check_magic(&path) {
        let mut f = BTreeMap::new();
        f.insert("id".to_string(), Json::Str("MAGIC-REJECTED".to_string()));
        f.insert("anchor".to_string(), Json::Str(format!("ext:{BLADE_ID}:header")));
        f.insert("severity".to_string(), Json::Str("blocking".to_string()));
        f.insert("detail".to_string(), Json::Str(reason.to_string()));
        return receipt("FAIL", vec![Json::Obj(f)], "Magic-byte verification failed.");
    }
    let text = fs::read_to_string(&path).unwrap_or_default();
    let mut findings = Vec::new();
    for (idx, line) in text.lines().enumerate() {
        if line.contains("TODO:BLOCK") || line.contains("SCAR_FAIL") {
            let mut f = BTreeMap::new();
            f.insert("id".to_string(), Json::Str("CUSTOM-BLOCKING-MARKER".to_string()));
            f.insert("anchor".to_string(), Json::Str(format!("ext:{BLADE_ID}:line-{}", idx + 1)));
            f.insert("severity".to_string(), Json::Str("blocking".to_string()));
            f.insert("detail".to_string(), Json::Str(format!("Blocking marker on line {}", idx + 1)));
            findings.push(Json::Obj(f));
        }
    }
    let status = if findings.is_empty() { "PASS" } else { "FAIL" };
    receipt(status, findings, &format!("Inspected {} lines.", text.lines().count()))
}

fn handle_render(params: &Json) -> Json {
    let pkt = params.get("packet");
    let pkt_id = pkt.and_then(|p| p.get("packetId")).and_then(Json::as_str).unwrap_or("pkt_local");
    let rev_id = pkt.and_then(|p| p.get("revisionId")).and_then(Json::as_str).unwrap_or("rev_1");
    let raw = params.get("sourcePath").and_then(Json::as_str).unwrap_or("");
    let mut items = Vec::new();
    let mut count = 0usize;
    if let Some(path) = safe_file(raw) {
        if check_magic(&path).is_ok() {
            let text = fs::read_to_string(&path).unwrap_or_default();
            for (idx, line) in text.lines().take(50).enumerate() {
                count += 1;
                let mut item = BTreeMap::new();
                item.insert("id".to_string(), Json::Str(format!("line-{}", idx + 1)));
                item.insert("kind".to_string(), Json::Str("text".to_string()));
                item.insert("anchor".to_string(), Json::Str(format!("ext:{BLADE_ID}:line-{}", idx + 1)));
                item.insert("text".to_string(), Json::Str(line.to_string()));
                items.push(Json::Obj(item));
            }
        }
    }
    let mut metric = BTreeMap::new();
    metric.insert("id".to_string(), Json::Str("lines".to_string()));
    metric.insert("label".to_string(), Json::Str("Lines".to_string()));
    metric.insert("value".to_string(), Json::Str(count.to_string()));
    metric.insert("status".to_string(), Json::Str("info".to_string()));

    let mut m = BTreeMap::new();
    m.insert("schema".to_string(), Json::Str("review-view.v1".to_string()));
    m.insert("bladeId".to_string(), Json::Str(BLADE_ID.to_string()));
    m.insert("packetId".to_string(), Json::Str(pkt_id.to_string()));
    m.insert("revisionId".to_string(), Json::Str(rev_id.to_string()));
    m.insert("surface".to_string(), Json::Str("generic".to_string()));
    m.insert("compareMode".to_string(), Json::Str("structural".to_string()));
    m.insert("title".to_string(), Json::Str(DISPLAY_NAME.to_string()));
    m.insert("subtitle".to_string(), Json::Str(format!("{count} line(s) parsed")));
    m.insert("metrics".to_string(), Json::Arr(vec![Json::Obj(metric)]));
    m.insert("items".to_string(), Json::Arr(items));
    m.insert("overlays".to_string(), Json::Arr(vec![]));
    m.insert(
        "controls".to_string(),
        Json::Arr(vec![Json::Str("pin".to_string()), Json::Str("diff".to_string())]),
    );
    Json::Obj(m)
}

fn handle_edit(params: &Json) -> Result<Json, String> {
    let raw = params.get("sourcePath").and_then(Json::as_str).unwrap_or("");
    let path = safe_file(raw).ok_or_else(|| "notFound: sourcePath missing or unreadable".to_string())?;
    let bytes = fs::read(&path).map_err(|e| format!("io: {e}"))?;
    let actual_digest = sha256_hex(&bytes);
    if let Some(expected) = params.get("baseDigest").and_then(Json::as_str) {
        if !expected.is_empty() && expected != actual_digest {
            return Err(format!("conflict: stale baseDigest ({expected} != {actual_digest})"));
        }
    }
    let dry_run = params.get("dryRun").and_then(Json::as_bool).unwrap_or(true)
        && !params.get("apply").and_then(Json::as_bool).unwrap_or(false);
    if !dry_run {
        return Err("applyRequiresHostCAS: commit edits through host CAS review.patch".to_string());
    }
    let note = params.get("note").and_then(Json::as_str).unwrap_or("Reviewed by Faber");
    let before = String::from_utf8_lossy(&bytes).into_owned();
    let after = format!("{}\n# {note}\n", before.trim_end_matches('\n'));
    let candidate_digest = sha256_hex(after.as_bytes());
    let mut fwd = BTreeMap::new();
    fwd.insert("anchor".to_string(), Json::Str(format!("ext:{BLADE_ID}:eof")));
    fwd.insert("beforeText".to_string(), Json::Str(before.clone()));
    fwd.insert("afterText".to_string(), Json::Str(after.clone()));
    let mut rev = BTreeMap::new();
    rev.insert("anchor".to_string(), Json::Str(format!("ext:{BLADE_ID}:eof")));
    rev.insert("beforeText".to_string(), Json::Str(after));
    rev.insert("afterText".to_string(), Json::Str(before));
    let mut m = BTreeMap::new();
    m.insert("ok".to_string(), Json::Bool(true));
    m.insert("bladeId".to_string(), Json::Str(BLADE_ID.to_string()));
    m.insert("dryRun".to_string(), Json::Bool(true));
    m.insert("mutatedSource".to_string(), Json::Bool(false));
    m.insert("op".to_string(), Json::Str("appendNote".to_string()));
    m.insert("baseDigest".to_string(), Json::Str(actual_digest));
    m.insert("candidateDigest".to_string(), Json::Str(candidate_digest));
    m.insert("forwardPatch".to_string(), Json::Obj(fwd));
    m.insert("reversePatch".to_string(), Json::Obj(rev));
    Ok(Json::Obj(m))
}

fn path_contains_token(path: &Path, token: &str) -> bool {
    if path.is_file() {
        return fs::read_to_string(path).map(|s| s.contains(token)).unwrap_or(false);
    }
    if let Ok(entries) = fs::read_dir(path) {
        for entry in entries.flatten() {
            if path_contains_token(&entry.path(), token) {
                return true;
            }
        }
    }
    false
}

fn handle_scar(params: &Json) -> Json {
    let bundle = params.get("fixtureBundle");
    let mode = bundle.and_then(|b| b.get("mode")).and_then(Json::as_str).unwrap_or("check");
    if mode == "scaffold" {
        let mut rule = BTreeMap::new();
        rule.insert("rule_id".to_string(), Json::Str("SCAR-RUST-NEW".to_string()));
        rule.insert("blade_id".to_string(), Json::Str(BLADE_ID.to_string()));
        rule.insert("tier".to_string(), Json::Str("blade".to_string()));
        rule.insert("rule_tier".to_string(), Json::Str("project_rule".to_string()));
        rule.insert("detect".to_string(), Json::Str("SCAR_FAIL".to_string()));
        let mut m = BTreeMap::new();
        m.insert("ok".to_string(), Json::Bool(true));
        m.insert("mode".to_string(), Json::Str("scaffold".to_string()));
        m.insert("candidateRule".to_string(), Json::Obj(rule));
        return Json::Obj(m);
    }
    let bad = bundle.and_then(|b| b.get("badPath")).and_then(Json::as_str).unwrap_or("");
    let good = bundle.and_then(|b| b.get("goodPath")).and_then(Json::as_str).unwrap_or("");
    let clean = bundle.and_then(|b| b.get("cleanPath")).and_then(Json::as_str).unwrap_or("");
    let detect = bundle
        .and_then(|b| b.get("rule"))
        .and_then(|r| r.get("detect"))
        .and_then(Json::as_str)
        .filter(|s| !s.is_empty())
        .unwrap_or("SCAR_FAIL");

    let reject = |detail: &str| {
        let mut m = BTreeMap::new();
        m.insert("ok".to_string(), Json::Bool(false));
        m.insert("status".to_string(), Json::Str("REJECTED".to_string()));
        m.insert("detail".to_string(), Json::Str(detail.to_string()));
        Json::Obj(m)
    };
    let (bad_p, good_p, clean_p) = (Path::new(bad), Path::new(good), Path::new(clean));
    if bad.is_empty() || good.is_empty() || clean.is_empty() || !bad_p.exists() || !good_p.exists() || !clean_p.exists() {
        return reject("badPath, goodPath, and cleanPath must exist for Stage B.");
    }
    if !path_contains_token(bad_p, detect) {
        return reject("bad fixture did not fail the candidate rule.");
    }
    if path_contains_token(good_p, detect) {
        return reject("good fixture still failed the candidate rule.");
    }
    if path_contains_token(clean_p, detect) {
        return reject("clean corpus false positive detected.");
    }
    let mut m = BTreeMap::new();
    m.insert("ok".to_string(), Json::Bool(true));
    m.insert("status".to_string(), Json::Str("PROMOTABLE".to_string()));
    m.insert("detail".to_string(), Json::Str("Stage B passed (bad failed, good passed, clean 0 FP).".to_string()));
    Json::Obj(m)
}

fn dispatch(method: &str, params: &Json) -> Result<Json, String> {
    match method {
        "manifest" => Ok(load_manifest()),
        "match" => Ok(handle_match(params)),
        "inspect" => Ok(handle_inspect(params)),
        "render" => Ok(handle_render(params)),
        "edit" => handle_edit(params),
        "scar" => Ok(handle_scar(params)),
        _ => Err(format!("methodNotFound: unknown method '{method}'")),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("--manifest") {
        println!("{}", load_manifest().to_json());
        return;
    }
    if args.first().map(String::as_str) == Some("--call") {
        let emit_err = |code: &str, msg: &str, exit_code: i32| -> ! {
            let mut m = BTreeMap::new();
            m.insert("ok".to_string(), Json::Bool(false));
            m.insert("code".to_string(), Json::Str(code.to_string()));
            m.insert("message".to_string(), Json::Str(msg.to_string()));
            println!("{}", Json::Obj(m).to_json());
            std::process::exit(exit_code);
        };
        let Some(method) = args.get(1).map(String::as_str).filter(|m| !m.starts_with("--")) else {
            emit_err("invalidRequest", "Missing method name.", 2);
        };
        let params_raw = if let Some(idx) = args.iter().position(|a| a == "--params") {
            let Some(val) = args.get(idx + 1).map(String::as_str) else {
                emit_err("invalidRequest", "Missing value for --params.", 2);
            };
            val
        } else {
            "{}"
        };
        let params = match parse_json(params_raw) {
            Ok(v @ Json::Obj(_)) => v,
            Ok(_) => emit_err("invalidRequest", "--params must decode to a JSON object.", 2),
            Err(e) => emit_err("invalidRequest", &format!("Invalid --params JSON: {e}"), 2),
        };
        match dispatch(method, &params) {
            Ok(res) => println!("{}", res.to_json()),
            Err(msg) => {
                let code = if msg.starts_with("methodNotFound:") { "methodNotFound" } else { "failed" };
                let exit_code = if code == "methodNotFound" { 2 } else { 1 };
                emit_err(code, &msg, exit_code);
            }
        }
        return;
    }

    let stdin = io::stdin();
    let mut stdout = io::stdout();
    for line in stdin.lock().lines() {
        let Ok(text) = line else { break };
        let trimmed = text.trim();
        if trimmed.is_empty() {
            continue;
        }
        let Ok(req) = parse_json(trimmed) else {
            let _ = writeln!(stdout, r#"{{"jsonrpc":"2.0","id":null,"error":{{"code":-32700,"message":"parseError"}}}}"#);
            let _ = stdout.flush();
            continue;
        };
        let id = req.get("id").cloned().unwrap_or(Json::Null);
        let method = req.get("method").and_then(Json::as_str).unwrap_or("");
        let empty = Json::Obj(BTreeMap::new());
        let params = req.get("params").unwrap_or(&empty);
        if method == "shutdown" {
            let _ = writeln!(stdout, r#"{{"jsonrpc":"2.0","id":{},"result":{{"ok":true}}}}"#, id.to_json());
            let _ = stdout.flush();
            return;
        }
        let mut resp = BTreeMap::new();
        resp.insert("jsonrpc".to_string(), Json::Str("2.0".to_string()));
        resp.insert("id".to_string(), id);
        match dispatch(method, params) {
            Ok(result) => {
                resp.insert("result".to_string(), result);
            }
            Err(message) => {
                let mut err = BTreeMap::new();
                err.insert("code".to_string(), Json::Num("-32000".to_string()));
                err.insert("message".to_string(), Json::Str(message));
                resp.insert("error".to_string(), Json::Obj(err));
            }
        }
        let _ = writeln!(stdout, "{}", Json::Obj(resp).to_json());
        let _ = stdout.flush();
    }
}

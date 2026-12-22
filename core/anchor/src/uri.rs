//! 8-scheme composite content-bound anchor URI codec.
//!
//! Zero floats: spatial coordinates use integer parts-per-million (`0..=1_000_000`),
//! media uses integer ms/sample indices, and video/score use [`RationalTime`].
//! Path traversal (`..`, leading `/`, `\`, NUL, control bytes) fails closed.

use crate::rational::{RationalError, RationalTime};
use core::fmt;

pub const MAX_ANCHOR_URI_BYTES: usize = 512;
pub const PPM_ONE: u32 = 1_000_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum AnchorScheme {
    Ui,
    DocV1,
    Code,
    Asset,
    Score,
    Video,
    Media,
    Ext,
}

impl AnchorScheme {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Ui => "ui",
            Self::DocV1 => "doc.v1",
            Self::Code => "code",
            Self::Asset => "asset",
            Self::Score => "score",
            Self::Video => "video",
            Self::Media => "media",
            Self::Ext => "ext",
        }
    }
}

/// Integer normalized rectangle in parts-per-million (`[0, 1_000_000]`), zero floats.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct NormRectPpm {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
}

impl NormRectPpm {
    pub fn new(x: u32, y: u32, w: u32, h: u32) -> Result<Self, AnchorError> {
        if x > PPM_ONE || y > PPM_ONE {
            return Err(AnchorError::CoordinateOutOfBounds);
        }
        if x.saturating_add(w) > PPM_ONE || y.saturating_add(h) > PPM_ONE {
            return Err(AnchorError::CoordinateOutOfBounds);
        }
        Ok(Self { x, y, w, h })
    }

    /// Zero-allocation hit test.
    #[inline]
    pub const fn contains(self, px: u32, py: u32) -> bool {
        px >= self.x
            && py >= self.y
            && px <= self.x.saturating_add(self.w)
            && py <= self.y.saturating_add(self.h)
    }

    /// Parse decimal `[0, 1]` formatted string (up to 6 fractional digits) into ppm.
    pub fn parse_unit_ppm(s: &str) -> Result<u32, AnchorError> {
        if s.is_empty() || s.starts_with('-') || s.starts_with('+') {
            return Err(AnchorError::InvalidCoordinate);
        }
        if let Some((whole, frac)) = s.split_once('.') {
            if whole.is_empty()
                || frac.is_empty()
                || frac.len() > 6
                || !whole.bytes().all(|b| b.is_ascii_digit())
                || !frac.bytes().all(|b| b.is_ascii_digit())
            {
                return Err(AnchorError::InvalidCoordinate);
            }
            let w: u32 = whole.parse().map_err(|_| AnchorError::InvalidCoordinate)?;
            let mut f: u32 = frac.parse().map_err(|_| AnchorError::InvalidCoordinate)?;
            for _ in frac.len()..6 {
                f *= 10;
            }
            let val = w
                .checked_mul(PPM_ONE)
                .and_then(|v| v.checked_add(f))
                .ok_or(AnchorError::CoordinateOutOfBounds)?;
            if val > PPM_ONE {
                return Err(AnchorError::CoordinateOutOfBounds);
            }
            Ok(val)
        } else {
            if !s.bytes().all(|b| b.is_ascii_digit()) {
                return Err(AnchorError::InvalidCoordinate);
            }
            let w: u32 = s.parse().map_err(|_| AnchorError::InvalidCoordinate)?;
            if w > 1 {
                return Err(AnchorError::CoordinateOutOfBounds);
            }
            Ok(w * PPM_ONE)
        }
    }

    pub fn format_ppm(val: u32, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let whole = val / PPM_ONE;
        let frac = val % PPM_ONE;
        if frac == 0 {
            return write!(f, "{whole}");
        }
        let mut buf = [b'0'; 6];
        let mut rem = frac;
        for i in (0..6).rev() {
            buf[i] = b'0' + (rem % 10) as u8;
            rem /= 10;
        }
        let mut len = 6;
        while len > 1 && buf[len - 1] == b'0' {
            len -= 1;
        }
        // Safe because buf holds ASCII digits only.
        let frac_str = core::str::from_utf8(&buf[..len]).unwrap_or("0");
        write!(f, "{whole}.{frac_str}")
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AnchorLocator {
    Ui {
        target: String,
        route: String,
        x_ppm: u32,
        y_ppm: u32,
        w_ppm: Option<u32>,
        h_ppm: Option<u32>,
        ax_ref: Option<String>,
    },
    DocV1 {
        node_id: String,
        content_hash: String,
        span: Option<(u64, u64)>,
    },
    Code {
        repo_rel_path: String,
        line_start: u64,
        line_end: Option<u64>,
        col_start: Option<u64>,
        col_end: Option<u64>,
        blob_sha: String,
    },
    Asset {
        platform: String,
        variant: String,
        layer_id: Option<String>,
        rect: Option<NormRectPpm>,
    },
    Score {
        part: Option<String>,
        measure_start: u64,
        beat_start: Option<RationalTime>,
        voice: Option<u64>,
        measure_end: Option<u64>,
        beat_end: Option<RationalTime>,
    },
    Video {
        track: String,
        clip_id: String,
        t0: RationalTime,
        t1: RationalTime,
        fps: Option<RationalTime>,
        roi: Option<NormRectPpm>,
    },
    Media {
        stream: String,
        t0_ms: u64,
        t1_ms: u64,
        sample_rate_hz: Option<u32>,
        samples: Option<(u64, u64)>,
    },
    Ext {
        blade_id: String,
        opaque_key: String,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AnchorError {
    TooLong,
    ControlChar,
    UnknownScheme,
    Malformed,
    PathTraversal,
    InvalidCoordinate,
    CoordinateOutOfBounds,
    InvalidRange,
    InvalidHex,
    Rational(RationalError),
}

impl From<RationalError> for AnchorError {
    fn from(value: RationalError) -> Self {
        Self::Rational(value)
    }
}

/// Composite content-bound anchor emitted by `pick_anchor`.
/// Video anchors bind to `(clip_uid, rational_media_pts)` and 3D anchors bind to
/// `(prim_path, mesh_topo_hash, barycentric)` via `structural_path`, `exact_span_or_id`,
/// and `semantic_key`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompositeAnchor {
    pub artifact_sha256: [u8; 32],
    pub domain: AnchorScheme,
    pub structural_path: String,
    pub exact_span_or_id: String,
    pub content_fp: [u8; 32],
    pub prefix_fp: [u8; 32],
    pub suffix_fp: [u8; 32],
    pub semantic_key: String,
}

fn has_forbidden_bytes(s: &str) -> bool {
    s.bytes().any(|b| b < 0x20 || b == 0x7f)
}

fn is_valid_token(s: &str) -> bool {
    !s.is_empty() && !has_forbidden_bytes(s) && !s.contains(char::is_whitespace)
}

fn is_valid_hex(s: &str, min_len: usize, max_len: usize) -> bool {
    s.len() >= min_len && s.len() <= max_len && s.bytes().all(|b| b.is_ascii_hexdigit())
}

fn validate_rel_path(path: &str) -> Result<(), AnchorError> {
    if path.is_empty() || path.starts_with('/') || path.contains('\\') || has_forbidden_bytes(path)
    {
        return Err(AnchorError::PathTraversal);
    }
    for seg in path.split('/') {
        if seg.is_empty() || seg == ".." || seg == "." {
            return Err(AnchorError::PathTraversal);
        }
    }
    Ok(())
}

fn parse_rect_4(s: &str) -> Result<NormRectPpm, AnchorError> {
    let mut parts = s.split(',');
    let x = NormRectPpm::parse_unit_ppm(parts.next().ok_or(AnchorError::InvalidCoordinate)?)?;
    let y = NormRectPpm::parse_unit_ppm(parts.next().ok_or(AnchorError::InvalidCoordinate)?)?;
    let w = NormRectPpm::parse_unit_ppm(parts.next().ok_or(AnchorError::InvalidCoordinate)?)?;
    let h = NormRectPpm::parse_unit_ppm(parts.next().ok_or(AnchorError::InvalidCoordinate)?)?;
    if parts.next().is_some() {
        return Err(AnchorError::InvalidCoordinate);
    }
    NormRectPpm::new(x, y, w, h)
}

fn parse_measure_spec(s: &str) -> Result<(u64, Option<RationalTime>, Option<u64>, Option<String>), AnchorError> {
    let mut measure: Option<u64> = None;
    let mut beat: Option<RationalTime> = None;
    let mut voice: Option<u64> = None;
    let mut part: Option<String> = None;
    for tok in s.split(':') {
        if let Some(p) = tok.strip_prefix("part=") {
            if !is_valid_token(p) || part.is_some() {
                return Err(AnchorError::Malformed);
            }
            part = Some(p.to_string());
        } else if let Some(m) = tok.strip_prefix('m') {
            if m.is_empty() || !m.bytes().all(|b| b.is_ascii_digit()) || measure.is_some() {
                return Err(AnchorError::Malformed);
            }
            let val: u64 = m.parse().map_err(|_| AnchorError::Malformed)?;
            if val == 0 {
                return Err(AnchorError::InvalidRange);
            }
            measure = Some(val);
        } else if let Some(b) = tok.strip_prefix('b') {
            if beat.is_some() {
                return Err(AnchorError::Malformed);
            }
            let rt = RationalTime::parse_strict(b)?;
            if rt.is_negative() {
                return Err(AnchorError::InvalidRange);
            }
            beat = Some(rt);
        } else if let Some(v) = tok.strip_prefix('v') {
            if v.is_empty() || !v.bytes().all(|b| b.is_ascii_digit()) || voice.is_some() {
                return Err(AnchorError::Malformed);
            }
            voice = Some(v.parse().map_err(|_| AnchorError::Malformed)?);
        } else {
            return Err(AnchorError::Malformed);
        }
    }
    Ok((measure.ok_or(AnchorError::Malformed)?, beat, voice, part))
}

impl AnchorLocator {
    pub fn scheme(&self) -> AnchorScheme {
        match self {
            Self::Ui { .. } => AnchorScheme::Ui,
            Self::DocV1 { .. } => AnchorScheme::DocV1,
            Self::Code { .. } => AnchorScheme::Code,
            Self::Asset { .. } => AnchorScheme::Asset,
            Self::Score { .. } => AnchorScheme::Score,
            Self::Video { .. } => AnchorScheme::Video,
            Self::Media { .. } => AnchorScheme::Media,
            Self::Ext { .. } => AnchorScheme::Ext,
        }
    }

    pub fn parse_uri(uri: &str) -> Result<Self, AnchorError> {
        if uri.len() > MAX_ANCHOR_URI_BYTES {
            return Err(AnchorError::TooLong);
        }
        if has_forbidden_bytes(uri) {
            return Err(AnchorError::ControlChar);
        }
        let (scheme, body) = uri.split_once(':').ok_or(AnchorError::Malformed)?;
        if body.is_empty() {
            return Err(AnchorError::Malformed);
        }
        match scheme {
            "ui" => parse_ui(body),
            "doc.v1" => parse_doc_v1(body),
            "code" => parse_code(body),
            "asset" => parse_asset(body),
            "score" => parse_score(body),
            "video" => parse_video(body),
            "media" => parse_media(body),
            "ext" => parse_ext(body),
            _ => Err(AnchorError::UnknownScheme),
        }
    }

    /// Zero-allocation hit-test for spatial `ui` or `asset` anchors.
    #[inline]
    pub fn hit_test_rect_ppm(&self, px: u32, py: u32) -> bool {
        match self {
            Self::Ui {
                x_ppm,
                y_ppm,
                w_ppm,
                h_ppm,
                ..
            } => {
                let w = w_ppm.unwrap_or(0);
                let h = h_ppm.unwrap_or(0);
                px >= *x_ppm
                    && py >= *y_ppm
                    && px <= x_ppm.saturating_add(w)
                    && py <= y_ppm.saturating_add(h)
            }
            Self::Asset {
                rect: Some(rect), ..
            } => rect.contains(px, py),
            Self::Video { roi: Some(rect), .. } => rect.contains(px, py),
            _ => false,
        }
    }

    /// Zero-allocation hit-test for rational time video anchors.
    #[inline]
    pub fn hit_test_video_time(&self, query: RationalTime) -> bool {
        match self {
            Self::Video { t0, t1, .. } => crate::rational::hit_test_time_range(*t0, *t1, query),
            _ => false,
        }
    }
}

fn parse_ui(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (main, ax_ref) = match body.split_once('#') {
        Some((m, r)) => {
            if !is_valid_token(r) {
                return Err(AnchorError::Malformed);
            }
            (m, Some(r.to_string()))
        }
        None => (body, None),
    };
    let (target_route, coords) = main.split_once('@').ok_or(AnchorError::Malformed)?;
    let (target, route) = target_route.split_once(':').ok_or(AnchorError::Malformed)?;
    if !is_valid_token(target) || !is_valid_token(route) {
        return Err(AnchorError::Malformed);
    }
    let parts: Vec<&str> = coords.split(',').collect();
    let (x_ppm, y_ppm, w_ppm, h_ppm) = match parts.as_slice() {
        [xs, ys] => (
            NormRectPpm::parse_unit_ppm(xs)?,
            NormRectPpm::parse_unit_ppm(ys)?,
            None,
            None,
        ),
        [xs, ys, ws, hs] => {
            let r = NormRectPpm::new(
                NormRectPpm::parse_unit_ppm(xs)?,
                NormRectPpm::parse_unit_ppm(ys)?,
                NormRectPpm::parse_unit_ppm(ws)?,
                NormRectPpm::parse_unit_ppm(hs)?,
            )?;
            (r.x, r.y, Some(r.w), Some(r.h))
        }
        _ => return Err(AnchorError::InvalidCoordinate),
    };
    Ok(AnchorLocator::Ui {
        target: target.to_string(),
        route: route.to_string(),
        x_ppm,
        y_ppm,
        w_ppm,
        h_ppm,
        ax_ref,
    })
}

fn parse_doc_v1(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (node_id, rest) = body.split_once('#').ok_or(AnchorError::Malformed)?;
    validate_rel_path(node_id)?;
    let (hash, span) = match rest.split_once('/') {
        Some((h, sp)) => {
            let (a, b) = sp.split_once("..").ok_or(AnchorError::InvalidRange)?;
            if a.is_empty()
                || b.is_empty()
                || !a.bytes().all(|c| c.is_ascii_digit())
                || !b.bytes().all(|c| c.is_ascii_digit())
            {
                return Err(AnchorError::InvalidRange);
            }
            let s0: u64 = a.parse().map_err(|_| AnchorError::InvalidRange)?;
            let s1: u64 = b.parse().map_err(|_| AnchorError::InvalidRange)?;
            if s1 < s0 {
                return Err(AnchorError::InvalidRange);
            }
            (h, Some((s0, s1)))
        }
        None => (rest, None),
    };
    if !is_valid_hex(hash, 4, 64) {
        return Err(AnchorError::InvalidHex);
    }
    Ok(AnchorLocator::DocV1 {
        node_id: node_id.to_string(),
        content_hash: hash.to_ascii_lowercase(),
        span,
    })
}

fn parse_code(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (loc, sha) = body.rsplit_once('@').ok_or(AnchorError::Malformed)?;
    if !is_valid_hex(sha, 7, 64) {
        return Err(AnchorError::InvalidHex);
    }
    let (path, rest) = loc.split_once(':').ok_or(AnchorError::Malformed)?;
    validate_rel_path(path)?;
    let (line_part, col_part) = match rest.split_once(':') {
        Some((l, c)) => (l, Some(c)),
        None => (rest, None),
    };
    let (line_start, line_end) = match line_part.split_once('-') {
        Some((a, b)) => {
            let s: u64 = a.parse().map_err(|_| AnchorError::InvalidRange)?;
            let e: u64 = b.parse().map_err(|_| AnchorError::InvalidRange)?;
            if s == 0 || e < s {
                return Err(AnchorError::InvalidRange);
            }
            (s, Some(e))
        }
        None => {
            let s: u64 = line_part.parse().map_err(|_| AnchorError::InvalidRange)?;
            if s == 0 {
                return Err(AnchorError::InvalidRange);
            }
            (s, None)
        }
    };
    let (col_start, col_end) = match col_part {
        Some(c) => {
            let (a, b) = c.split_once('-').ok_or(AnchorError::InvalidRange)?;
            let cs: u64 = a.parse().map_err(|_| AnchorError::InvalidRange)?;
            let ce: u64 = b.parse().map_err(|_| AnchorError::InvalidRange)?;
            if cs == 0 || ce < cs {
                return Err(AnchorError::InvalidRange);
            }
            (Some(cs), Some(ce))
        }
        None => (None, None),
    };
    Ok(AnchorLocator::Code {
        repo_rel_path: path.to_string(),
        line_start,
        line_end,
        col_start,
        col_end,
        blob_sha: sha.to_ascii_lowercase(),
    })
}

fn parse_asset(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (main, rect) = match body.split_once('@') {
        Some((m, r)) => (m, Some(parse_rect_4(r)?)),
        None => (body, None),
    };
    let mut parts = main.split(':');
    let platform = parts.next().ok_or(AnchorError::Malformed)?;
    let variant = parts.next().ok_or(AnchorError::Malformed)?;
    if !is_valid_token(platform) || !is_valid_token(variant) {
        return Err(AnchorError::Malformed);
    }
    let layer_id = match parts.next() {
        Some(l) => {
            if !is_valid_token(l) {
                return Err(AnchorError::Malformed);
            }
            Some(l.to_string())
        }
        None => None,
    };
    if parts.next().is_some() {
        return Err(AnchorError::Malformed);
    }
    Ok(AnchorLocator::Asset {
        platform: platform.to_string(),
        variant: variant.to_string(),
        layer_id,
        rect,
    })
}

fn parse_score(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (start_s, end_opt) = match body.split_once("..") {
        Some((a, b)) => (a, Some(b)),
        None => (body, None),
    };
    let (m_start, beat_start, voice, part) = parse_measure_spec(start_s)?;
    let (measure_end, beat_end) = match end_opt {
        Some(e) => {
            let (m_end, b_end, v_end, p_end) = parse_measure_spec(e)?;
            if v_end.is_some() || p_end.is_some() || m_end < m_start {
                return Err(AnchorError::InvalidRange);
            }
            (Some(m_end), b_end)
        }
        None => (None, None),
    };
    Ok(AnchorLocator::Score {
        part,
        measure_start: m_start,
        beat_start,
        voice,
        measure_end,
        beat_end,
    })
}

fn parse_video(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (main, roi) = match body.split_once('#') {
        Some((m, r)) => (m, Some(parse_rect_4(r)?)),
        None => (body, None),
    };
    let (main, fps) = match main.split_once('@') {
        Some((m, f)) => {
            let rt = RationalTime::parse_strict(f)?;
            if rt.num() <= 0 {
                return Err(AnchorError::InvalidRange);
            }
            (m, Some(rt))
        }
        None => (main, None),
    };
    let mut parts = main.split(':');
    let track = parts.next().ok_or(AnchorError::Malformed)?;
    let clip_id = parts.next().ok_or(AnchorError::Malformed)?;
    let range = parts.next().ok_or(AnchorError::Malformed)?;
    if parts.next().is_some() || !is_valid_token(track) || !is_valid_token(clip_id) {
        return Err(AnchorError::Malformed);
    }
    let (t0_s, t1_s) = range.split_once("..").ok_or(AnchorError::InvalidRange)?;
    let t0 = RationalTime::parse_strict(t0_s)?;
    let t1 = RationalTime::parse_strict(t1_s)?;
    if t0.is_negative() || t1.is_negative() || t1.cmp_exact(t0) == core::cmp::Ordering::Less {
        return Err(AnchorError::InvalidRange);
    }
    Ok(AnchorLocator::Video {
        track: track.to_string(),
        clip_id: clip_id.to_string(),
        t0,
        t1,
        fps,
        roi,
    })
}

fn parse_media(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (main, samples) = match body.split_once('#') {
        Some((m, s)) => {
            let (a, b) = s.split_once("..").ok_or(AnchorError::InvalidRange)?;
            let a = a.strip_prefix('s').ok_or(AnchorError::Malformed)?;
            let b = b.strip_prefix('s').ok_or(AnchorError::Malformed)?;
            let s0: u64 = a.parse().map_err(|_| AnchorError::InvalidRange)?;
            let s1: u64 = b.parse().map_err(|_| AnchorError::InvalidRange)?;
            if s1 < s0 {
                return Err(AnchorError::InvalidRange);
            }
            (m, Some((s0, s1)))
        }
        None => (body, None),
    };
    let (main, sample_rate_hz) = match main.split_once('@') {
        Some((m, sr_s)) => {
            let sr = sr_s.strip_suffix("Hz").ok_or(AnchorError::Malformed)?;
            let val: u32 = sr.parse().map_err(|_| AnchorError::InvalidRange)?;
            if val == 0 {
                return Err(AnchorError::InvalidRange);
            }
            (m, Some(val))
        }
        None => (main, None),
    };
    let (stream, range) = main.split_once(':').ok_or(AnchorError::Malformed)?;
    if !is_valid_token(stream) {
        return Err(AnchorError::Malformed);
    }
    let (a, b) = range.split_once("..").ok_or(AnchorError::InvalidRange)?;
    let t0_ms: u64 = a.parse().map_err(|_| AnchorError::InvalidRange)?;
    let t1_ms: u64 = b.parse().map_err(|_| AnchorError::InvalidRange)?;
    if t1_ms < t0_ms {
        return Err(AnchorError::InvalidRange);
    }
    Ok(AnchorLocator::Media {
        stream: stream.to_string(),
        t0_ms,
        t1_ms,
        sample_rate_hz,
        samples,
    })
}

fn parse_ext(body: &str) -> Result<AnchorLocator, AnchorError> {
    let (blade_id, key) = body.split_once(':').ok_or(AnchorError::Malformed)?;
    if !is_valid_token(blade_id) || key.is_empty() || has_forbidden_bytes(key) {
        return Err(AnchorError::Malformed);
    }
    Ok(AnchorLocator::Ext {
        blade_id: blade_id.to_string(),
        opaque_key: key.to_string(),
    })
}

impl fmt::Display for AnchorLocator {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Ui {
                target,
                route,
                x_ppm,
                y_ppm,
                w_ppm,
                h_ppm,
                ax_ref,
            } => {
                write!(f, "ui:{target}:{route}@")?;
                NormRectPpm::format_ppm(*x_ppm, f)?;
                write!(f, ",")?;
                NormRectPpm::format_ppm(*y_ppm, f)?;
                if let (Some(w), Some(h)) = (w_ppm, h_ppm) {
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(*w, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(*h, f)?;
                }
                if let Some(r) = ax_ref {
                    write!(f, "#{r}")?;
                }
                Ok(())
            }
            Self::DocV1 {
                node_id,
                content_hash,
                span,
            } => {
                write!(f, "doc.v1:{node_id}#{content_hash}")?;
                if let Some((a, b)) = span {
                    write!(f, "/{a}..{b}")?;
                }
                Ok(())
            }
            Self::Code {
                repo_rel_path,
                line_start,
                line_end,
                col_start,
                col_end,
                blob_sha,
            } => {
                write!(f, "code:{repo_rel_path}:{line_start}")?;
                if let Some(e) = line_end {
                    write!(f, "-{e}")?;
                }
                if let (Some(cs), Some(ce)) = (col_start, col_end) {
                    write!(f, ":{cs}-{ce}")?;
                }
                write!(f, "@{blob_sha}")
            }
            Self::Asset {
                platform,
                variant,
                layer_id,
                rect,
            } => {
                write!(f, "asset:{platform}:{variant}")?;
                if let Some(l) = layer_id {
                    write!(f, ":{l}")?;
                }
                if let Some(r) = rect {
                    write!(f, "@")?;
                    NormRectPpm::format_ppm(r.x, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.y, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.w, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.h, f)?;
                }
                Ok(())
            }
            Self::Score {
                part,
                measure_start,
                beat_start,
                voice,
                measure_end,
                beat_end,
            } => {
                write!(f, "score:")?;
                if let Some(p) = part {
                    write!(f, "part={p}:")?;
                }
                write!(f, "m{measure_start}")?;
                if let Some(b) = beat_start {
                    write!(f, ":b{b}")?;
                }
                if let Some(v) = voice {
                    write!(f, ":v{v}")?;
                }
                if let Some(me) = measure_end {
                    write!(f, "..m{me}")?;
                    if let Some(be) = beat_end {
                        write!(f, ":b{be}")?;
                    }
                }
                Ok(())
            }
            Self::Video {
                track,
                clip_id,
                t0,
                t1,
                fps,
                roi,
            } => {
                write!(f, "video:{track}:{clip_id}:{t0}..{t1}")?;
                if let Some(rate) = fps {
                    write!(f, "@{rate}")?;
                }
                if let Some(r) = roi {
                    write!(f, "#")?;
                    NormRectPpm::format_ppm(r.x, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.y, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.w, f)?;
                    write!(f, ",")?;
                    NormRectPpm::format_ppm(r.h, f)?;
                }
                Ok(())
            }
            Self::Media {
                stream,
                t0_ms,
                t1_ms,
                sample_rate_hz,
                samples,
            } => {
                write!(f, "media:{stream}:{t0_ms}..{t1_ms}")?;
                if let Some(sr) = sample_rate_hz {
                    write!(f, "@{sr}Hz")?;
                }
                if let Some((s0, s1)) = samples {
                    write!(f, "#s{s0}..s{s1}")?;
                }
                Ok(())
            }
            Self::Ext {
                blade_id,
                opaque_key,
            } => write!(f, "ext:{blade_id}:{opaque_key}"),
        }
    }
}

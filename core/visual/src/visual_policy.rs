//! Visual comparison decisions, independent of image decoding and host file APIs.
pub fn descending(a: u64, b: u64) -> bool {
    a > b
}
pub fn accept(pixel: bool, similarity: bool) -> bool {
    pixel && similarity
}
pub fn columns(n: usize, requested: usize) -> usize {
    if requested > 0 {
        requested.min(n)
    } else if n <= 6 {
        n.min(3)
    } else {
        4
    }
}
pub fn pairing(a: bool, b: bool) -> u8 {
    u8::from(a) * 2 + u8::from(b)
}
pub fn eligible(length: usize, forbidden: bool) -> bool {
    length != 0 && !forbidden
}
pub fn within(point: u64, origin: u64, length: u64) -> bool {
    point >= origin && point - origin < length
}
pub fn component(raw: &str) -> Option<String> {
    let s = raw.trim().to_lowercase();
    eligible(
        s.len(),
        s == "."
            || s.contains("..")
            || s.chars()
                .any(|c| !(c.is_alphanumeric() || matches!(c, '-' | '_' | '.'))),
    )
    .then_some(s)
}
pub fn baseline(p: &str, n: &str, t: &str, pos: &str, kind: u8) -> Option<String> {
    let (p, n, t, pos) = (component(p)?, component(n)?, component(t)?, component(pos)?);
    Some(match kind {
        0 => format!("{p}/{n}/{t}/{pos}"),
        1 => format!("{p}/{n}/{t}-{pos}.png"),
        2 => format!("{p}/{n}/{t}-{pos}.json"),
        _ => return None,
    })
}
pub fn platform(text: &str) -> Option<&'static str> {
    let text = text.to_lowercase();
    [
        "macos", "ios", "android", "web", "windows", "linux", "harmony",
    ]
    .into_iter()
    .find(|p| text.contains(p))
}
pub fn png(name: &str, sheet: bool) -> bool {
    let name = name.to_lowercase();
    name.ends_with(".png")
        && !name.contains("contact-sheet")
        && !name.starts_with(if sheet { "heatmap-" } else { "diff-" })
}
pub fn dhash(gray: &[u8; 72]) -> u64 {
    (0..64).fold(0, |h, i| {
        let j = i + i / 8;
        h | ((descending(gray[j].into(), gray[j + 1].into()) as u64) << i)
    })
}
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Region {
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
}
impl Region {
    pub fn valid(self) -> bool {
        self.x >= 0 && self.y >= 0 && self.width > 0 && self.height > 0
    }
    pub fn contains(self, x: i64, y: i64) -> bool {
        self.valid()
            && x >= 0
            && y >= 0
            && within(x as _, self.x as _, self.width as _)
            && within(y as _, self.y as _, self.height as _)
    }
    pub fn paint(self, w: usize, h: usize, mask: &mut [u8]) {
        if !self.valid() || w.checked_mul(h) != Some(mask.len()) {
            return;
        }
        let x = (self.x as usize).min(w);
        let end = x.saturating_add(self.width as usize).min(w);
        let y = (self.y as usize).min(h);
        for row in y..y.saturating_add(self.height as usize).min(h) {
            mask[row * w + x..row * w + end].fill(1);
        }
    }
}
pub fn merge_regions(base: &[Region], extras: &[Region]) -> Vec<Region> {
    let mut merged = base.to_vec();
    for r in extras {
        if !merged.contains(r) {
            merged.push(*r)
        }
    }
    merged
}
pub fn rounded(v: f64) -> f64 {
    (v * 1_000_000.).round() / 1_000_000.
}
#[repr(C)]
pub struct Decision {
    pub ratio: f64,
    pub percent: f64,
    pub ssim: f64,
    pub distance: u32,
    pub passed: bool,
}
pub fn verdict(ratio: f64, ssim: f64, limit: f64, min: Option<f64>, a: u64, b: u64) -> Decision {
    Decision {
        ratio: rounded(ratio),
        percent: (ratio * 10000.).round() / 100.,
        ssim: rounded(ssim),
        distance: (a ^ b).count_ones(),
        passed: accept(ratio <= limit, min.is_none_or(|m| ssim >= m)),
    }
}
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct Summary {
    pub mean_ratio: f64,
    pub mean_ssim: f64,
    pub min_ssim: f64,
    pub max_ratio: f64,
    pub max_distance: u32,
    pub passed: bool,
}
pub fn summarize(items: &[Decision], total: usize) -> Summary {
    if items.is_empty() {
        return Summary {
            mean_ratio: 1.,
            ..Default::default()
        };
    }
    let mut s = Summary {
        min_ssim: 1.,
        passed: items.len() == total,
        ..Default::default()
    };
    for item in items {
        s.mean_ratio += item.ratio;
        s.mean_ssim += item.ssim;
        s.min_ssim = s.min_ssim.min(item.ssim);
        s.max_ratio = s.max_ratio.max(item.ratio);
        s.max_distance = s.max_distance.max(item.distance);
        s.passed &= item.passed;
    }
    s.mean_ratio = rounded(s.mean_ratio / items.len() as f64);
    s.mean_ssim = rounded(s.mean_ssim / items.len() as f64);
    s
}
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct Grid {
    pub cols: usize,
    pub rows: usize,
    pub width: usize,
    pub height: usize,
    pub sheet_width: usize,
    pub sheet_height: usize,
}
pub fn grid(n: usize, requested: usize, w: isize, h: isize, title: bool) -> Option<Grid> {
    let cols = columns(n, requested);
    if cols == 0 {
        return None;
    }
    let rows = n.div_ceil(cols);
    let width = w.max(160) as usize;
    let height = h.max(120) as usize;
    let sheet_width = cols.checked_mul(width + 16)?.checked_add(32)?;
    let sheet_height = rows
        .checked_mul(height + 55)?
        .checked_add(if title { 80 } else { 32 })?;
    if sheet_width.checked_mul(sheet_height)? > isize::MAX as usize / 4 {
        return None;
    }
    Some(Grid {
        cols,
        rows,
        width,
        height,
        sheet_width,
        sheet_height,
    })
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct Movement {
    pub count: usize,
    pub center: f64,
    pub size: f64,
}
pub fn movement(pairs: &[Frame]) -> Movement {
    let mut m = Movement::default();
    for p in pairs.as_chunks::<2>().0 {
        let (a, b) = (p[0], p[1]);
        let dx = (a.x + a.width / 2.) - (b.x + b.width / 2.);
        let dy = (a.y + a.height / 2.) - (b.y + b.height / 2.);
        let center = dx.hypot(dy);
        let size = (a.width - b.width).abs().max((a.height - b.height).abs());
        m.center = m.center.max(center);
        m.size = m.size.max(size);
        m.count += usize::from(center > 1. || size > 1.);
    }
    m.center = (m.center * 100.).round() / 100.;
    m.size = (m.size * 100.).round() / 100.;
    m
}
pub fn align_names(order: std::cmp::Ordering) -> u8 {
    use std::cmp::Ordering::*;
    match order {
        Less => 2,
        Greater => 1,
        Equal => 3,
    }
}
pub fn use_relative(parent: bool, descendant: bool) -> bool {
    parent && descendant
}
pub fn label(path: &str, parent: &str) -> Option<String> {
    let file = std::path::Path::new(path);
    let relative = file
        .strip_prefix(parent)
        .ok()
        .filter(|p| !p.as_os_str().is_empty());
    let selected = if use_relative(!parent.is_empty(), relative.is_some()) {
        relative?
    } else {
        std::path::Path::new(file.file_name()?)
    };
    Some(selected.with_extension("").to_str()?.replace('/', " / "))
}
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Pair {
    pub left: usize,
    pub right: usize,
    pub action: u8,
}

pub fn align(names: &[&[u8]], split: usize) -> Vec<Pair> {
    fn ordered(names: &[&[u8]]) -> Vec<usize> {
        let mut slots: Vec<_> = (0..names.len()).collect();
        slots.sort_by_key(|&i| names[i]);
        slots.dedup_by_key(|i| names[*i]);
        slots
    }
    let (left, right) = names.split_at(split);
    let mut a = ordered(left).into_iter().peekable();
    let mut b = ordered(right).into_iter().peekable();
    let mut pairs = Vec::with_capacity(names.len());
    loop {
        let action = match (a.peek(), b.peek()) {
            (Some(&i), Some(&j)) => align_names(left[i].cmp(right[j])),
            (Some(_), None) => 2,
            (None, Some(_)) => 1,
            (None, None) => break,
        };
        pairs.push(Pair {
            left: if action & 2 != 0 {
                a.next().unwrap()
            } else {
                usize::MAX
            },
            right: if action & 1 != 0 {
                b.next().unwrap()
            } else {
                usize::MAX
            },
            action,
        })
    }
    pairs
}
#[test]
fn aligns_stable_first_occurrences() {
    let pairs = align(&[b"removed", b"same", b"same", b"same", b"added"], 3);
    assert_eq!(
        pairs.iter().map(|p| p.action).collect::<Vec<_>>(),
        [1, 2, 3]
    );
    assert_eq!((pairs[2].left, pairs[2].right), (1, 0));
    assert_eq!(label("/x/a.b/c.png", "/x").as_deref(), Some("a.b / c"));
    assert_eq!(label("/x/a.png", "/x/a").as_deref(), Some("a"));
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn decisions_use_unrounded_values() {
        let d = verdict(0.1000001, 0.9999999, 0.1, Some(1.), 0, u64::MAX);
        assert_eq!(
            (d.ratio, d.ssim, d.distance, d.passed),
            (0.1, 1., 64, false)
        );
        let d = verdict(0., 1., 0., None, 1, 1);
        assert!(!summarize(&[d], 2).passed);
        assert!(!summarize(&[], 0).passed);
    }
    #[test]
    fn clipped_mask_and_hash() {
        let region = Region {
            x: 1,
            y: 1,
            width: i64::MAX,
            height: i64::MAX,
        };
        let mut mask = [0; 6];
        region.paint(3, 2, &mut mask);
        assert_eq!(mask, [0, 0, 0, 0, 1, 1]);
        assert_eq!(merge_regions(&[region], &[region]), [region]);
        let mut gray = [0; 72];
        gray[0] = 1;
        gray[70] = 1;
        assert_eq!(dhash(&gray), 1 | (1u64 << 63));
    }
    #[test]
    fn admission() {
        assert_eq!(component("  ÉDIT "), Some("édit".into()));
        assert!(component("a..b").is_none());
        assert!(baseline("ios", "a/b", "light", "default", 0).is_none());
        assert!(grid(3, 0, isize::MAX, 120, false).is_none());
        assert!(!png("DIFF-test.png", false));
        assert!(!png("heatmap-x.PNG", true));
        assert_eq!(platform("Phone-iOS"), Some("ios"));
    }
}

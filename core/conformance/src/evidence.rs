//! Select evidence and plan advisory output for the release checklist.
use crate::{catalog, grading::bits};

pub fn rubric_rule(canonical: bool, excluded: bool, rubric: bool) -> bool {
    canonical && !excluded && rubric
}
pub fn usable(declared: bool, matches: bool, infra: bool) -> bool {
    (!declared || matches) && !infra
}
pub fn review_source(rules: bool, inspect: bool, image: bool, bundle: bool) -> u8 {
    if !rules {
        0
    } else if inspect || image {
        1
    } else if bundle {
        2
    } else {
        3
    }
}
pub fn visible(show: bool, valid: bool, viewport: bool, inside: bool) -> bool {
    show && valid && (!viewport || inside)
}
pub fn radar_policy(stale: bool, requested: bool) -> u8 {
    u8::from(stale) | (u8::from(requested) << 1)
}
pub fn clean_probe(exists: bool, bad: bool, good: bool) -> bool {
    exists && bad && !good
}

#[derive(Clone, Copy)]
struct Bounds {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
}
impl Bounds {
    fn parse(fields: &[&str]) -> Option<Self> {
        let [x, y, w, h] = fields else { return None };
        let left = x.parse::<f64>().ok()?;
        let top = y.parse::<f64>().ok()?;
        Some(Self {
            left,
            top,
            right: left + w.parse::<f64>().ok()?,
            bottom: top + h.parse::<f64>().ok()?,
        })
    }
    fn valid(self) -> bool {
        self.left < self.right
            && self.top < self.bottom
            && [
                self.left,
                self.top,
                self.right,
                self.bottom,
                self.right - self.left,
                self.bottom - self.top,
            ]
            .iter()
            .all(|x| x.is_finite())
    }
    fn contains(self, node: Self) -> bool {
        node.left >= self.left
            && node.top >= self.top
            && node.right <= self.right
            && node.bottom <= self.bottom
    }
    fn union(self, node: Self) -> Self {
        Self {
            left: self.left.min(node.left),
            top: self.top.min(node.top),
            right: self.right.max(node.right),
            bottom: self.bottom.max(node.bottom),
        }
    }
}

fn layout(fields: &[&str]) -> Option<String> {
    let (&image, rest) = fields.split_first()?;
    let [image] = bits(&[image])?;
    let (vp, nodes) = rest.split_at_checked(4)?;
    let vp = Bounds::parse(vp)?;
    let (chunks, tail) = nodes.as_chunks::<5>();
    if !tail.is_empty() {
        return None;
    }
    let mut count = 0;
    let mut index = 0;
    let mut bounds: Option<Bounds> = None;
    for (i, row) in chunks.iter().enumerate() {
        let [show] = bits(&row[..1])?;
        let node = Bounds::parse(&row[1..])?;
        if visible(show, node.valid(), vp.valid(), vp.contains(node)) {
            index = i;
            count += 1;
            bounds = Some(bounds.map_or(node, |b| b.union(node)));
        }
    }
    let mode = catalog::region(count == 1, vp.valid(), image, count > 0);
    Some(match mode {
        1 => format!("[1,{index}]"),
        4 => {
            let b = bounds?;
            if !b.valid() {
                return Some("[0]".into());
            }
            format!(
                "[4,{},{},{},{}]",
                b.left,
                b.top,
                b.right - b.left,
                b.bottom - b.top
            )
        }
        _ => format!("[{mode}]"),
    })
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op{
        "rubric-rule"=>{let [a,b,c]=bits(f)?;rubric_rule(a,b,c).to_string()}
        "rubric-usable"=>{let [a,b,c]=bits(f)?;usable(a,b,c).to_string()}
        "rubric-source"=>{let [a,b,c,d]=bits(f)?;review_source(a,b,c,d).to_string()}
        "rubric-layout"=>return layout(f),
        "rubric-config"=>{let [pinned]=bits(f)?;format!("[12,{}]",!pinned)}
        "radar-policy"=>{let [a,b]=bits(f)?;format!(r#"[{},"report-only"]"#,radar_policy(a,b))}
        "radar-exit" if f.len()==1=>match f[0]{"INFRA"=>"3","USAGE"=>"2",_=>"0"}.into(),
        "radar-cadence" if f.is_empty()=>format!(r#"{{"runAtLoad":true,"startIntervalSeconds":{},"daily":"03:15","weekly":"Sunday 04:00","monthly":"day 1 02:30"}}"#,catalog::INTERVAL_SECONDS),
        "clean-probe"=>{let [a,b,c]=bits(f)?;clean_probe(a,b,c).to_string()}
        "scar-fields" if f.is_empty()=>r#"["id","rule_id","platform","tier","official_citation","threshold","since","native_fix","golden_snippet"]"#.into(),
        "scar-id" if f.len()==1=>{
            let key=f[0].as_bytes();
            (key.len()<=81 && key.first()?.is_ascii_alphanumeric() && key.iter().all(|c|c.is_ascii_alphanumeric() || b"._-".contains(c))).to_string()
        }
        _=>return None,
    })
}

#[test]
fn layout_precedence() {
    let plan = |s: &str| layout(&s.split_whitespace().collect::<Vec<_>>());
    assert_eq!(
        plan("0 0 0 0 0 1 -2 1 3 4 1 1 2 3 4").as_deref(),
        Some("[4,-2,1,6,5]")
    );
    assert_eq!(
        plan("1 0 0 10 10 1 -2 1 3 4 1 1 2 3 4").as_deref(),
        Some("[1,1]")
    );
    assert_eq!(plan("1 0 0 10 10 0 1 1 3 4").as_deref(), Some("[2]"));
    assert_eq!(plan("1 0 0 0 0 1 NaN 1 2 3").as_deref(), Some("[3]"));
    assert_eq!(plan("0 0 0 0 0 1 0 0 -1 10").as_deref(), Some("[0]"));
    assert_eq!(plan("1 0 0 10 10 1 0"), None);
}

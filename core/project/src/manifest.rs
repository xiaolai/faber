//! Semantic validation after wire decoding. Both legacy upgrades and current
//! manifests use this normalized representation. No paths are opened here.
pub mod legacy;
use crate::yaml::Value;
use std::collections::BTreeMap;
type Map = BTreeMap<String, Value>;
impl Value {
    fn fields(&self) -> Result<&Map, String> {
        if let Self::Object(v) = self {
            Ok(v)
        } else {
            Err("Expected mapping".into())
        }
    }
    fn get(&self, k: &str) -> Option<&Self> {
        self.fields().ok()?.get(k)
    }
    fn field(&self, k: &str) -> &Self {
        self.get(k).unwrap_or(&Self::Null)
    }
    fn text(&self) -> &str {
        if let Self::String(s) = self {
            s
        } else {
            ""
        }
    }
    fn blank(&self) -> bool {
        self.text().trim().is_empty()
    }
    fn invalid(&self, k: &str) -> bool {
        self.get(k).is_some_and(Self::blank)
    }
    fn list(&self) -> &[Self] {
        if let Self::Array(v) = self {
            v
        } else {
            &[]
        }
    }
    fn numeric(&self) -> f64 {
        match self {
            Self::Integer(n) => *n as f64,
            Self::Number(n) => *n,
            _ => f64::NAN,
        }
    }
}
/// Input classes: tap, swipe, payload-bearing, no arguments, invalid.
pub fn eligible(op: u8, selector: bool, point: bool, endpoint: bool, payload: bool) -> bool {
    match op {
        0 => selector || point,
        1 => point && endpoint,
        2 => payload,
        3 => true,
        _ => false,
    }
}
fn allowed(a: &Value) -> bool {
    let (op, payload) = match a.field("op").text() {
        "tap" => (0, false),
        "swipe" => (1, false),
        "type" => (2, !a.field("text").text().is_empty()),
        "key" => (2, !a.field("key").blank()),
        "scroll" => (2, a.field("delta").list().len() == 2),
        "posture" => (2, a.get("posture").is_some()),
        "back" | "wait" => (3, false),
        _ => (4, false),
    };
    eligible(
        op,
        !a.field("target").blank(),
        a.get("x").is_some() && a.get("y").is_some(),
        a.get("endX").is_some() && a.get("endY").is_some(),
        payload,
    )
}
fn binding(v: &Value, id: &str, t: &str) -> bool {
    v.field(id).get(t).is_some()
}
pub fn validate(m: &Value) -> Result<(), String> {
    let Value::Integer(version) = m.field("version") else {
        return Err("Missing version".into());
    };
    if *version != 1 {
        return Err(format!("Unsupported faber.yaml version {version}"));
    }
    let project = m.field("project");
    if project.field("id").blank() || project.field("name").blank() {
        return Err("A project needs an id and name".into());
    }
    for key in ["token_prefixes", "exclude", "token_files"] {
        if m.field(key).list().iter().any(Value::blank) {
            return Err(format!("{key} entries must be non-blank"));
        }
    }
    let targets = m.field("targets").fields()?;
    if targets.is_empty() {
        return Err("At least one target is required".into());
    }
    for (id, t) in targets {
        if id.trim().is_empty()
            || id == "title"
            || t.invalid("app")
            || t.field("sourcePaths").list().iter().any(Value::blank)
        {
            return Err(format!("Invalid id, app or source path in targets.{id}"));
        }
        let platform = match t.field("platform").text() {
            "macos" => 1,
            "ios" => 2,
            "android" => 3,
            "windows" => 4,
            "linux" => 5,
            "harmony" => 6,
            "web" => 7,
            _ => 0,
        };
        let posture = match t.field("posture").text() {
            "" => 0,
            "desktop" => 1,
            "phone" => 2,
            "tablet" => 3,
            "folded" => 4,
            "unfolded" => 5,
            "half-open" => 6,
            _ => 255,
        };
        if crate::faber_project_posture_v1(platform, posture) == 0 {
            return Err(format!("Invalid posture for targets.{id}"));
        }
        if let Some(v) = t.get("viewport") {
            if v.list().len() != 2
                || !v
                    .list()
                    .iter()
                    .all(|n| matches!(n, Value::Integer(1..=65535)))
            {
                return Err(format!(
                    "targets.{id}.viewport must contain two dimensions in 1...65535"
                ));
            }
        }
    }
    let fixtures = m.field("fixtures");
    for (id, f) in fixtures.fields()? {
        let entries = f.fields()?;
        if id.trim().is_empty()
            || entries.is_empty()
            || entries
                .iter()
                .any(|(t, b)| !targets.contains_key(t) || b.invalid("ready"))
        {
            return Err(format!("Invalid target or ready marker in fixtures.{id}"));
        }
    }
    let routes = m.field("routes");
    for (id, r) in routes.fields()? {
        if id.trim().is_empty() || r.field("title").blank() || r.fields()?.len() < 2 {
            return Err(format!("Invalid route {id}"));
        }
        for (t, b) in r.fields()? {
            if t == "title" {
                continue;
            }
            if !targets.contains_key(t)
                || b.field("open").blank()
                || b.invalid("ready")
                || b.get("fixtures").is_some_and(|f| {
                    !f.fields()
                        .is_ok_and(|e| e.keys().all(|k| binding(fixtures, k, t)))
                })
            {
                return Err(format!("Invalid binding in routes.{id}.{t}"));
            }
        }
    }
    for (id, f) in m.field("flows").fields()? {
        if id.trim().is_empty() || f.list().is_empty() {
            return Err(format!("Empty flow or id in flows.{id}"));
        }
        for step in f.list() {
            let a = step.field("action");
            if step.field("from").blank()
                || step.field("to").blank()
                || step.field("expect").invalid("route")
                || a.field("durationMs").numeric() < 0.
            {
                return Err(format!("Invalid step in flows.{id}"));
            }
            if !allowed(a) {
                return Err(format!(
                    "Missing {} argument in flows.{id}",
                    a.field("op").text()
                ));
            }
        }
    }
    let bound = |c: &Value| {
        let t = c.field("target").text();
        targets.contains_key(t) && binding(routes, c.field("route").text(), t)
    };
    for (id, c) in m.field("matrix").fields()? {
        if id.trim().is_empty()
            || !bound(c)
            || c.get("textScale").is_some_and(|v| v.numeric() <= 0.)
            || c.invalid("locale")
            || c.get("fixture")
                .is_some_and(|f| !binding(fixtures, f.text(), c.field("target").text()))
        {
            return Err(format!(
                "Invalid target, route, fixture, scale or locale in matrix.{id}"
            ));
        }
    }
    for c in m.field("diff").field("ignoreRegions").list() {
        let valid = match c.field("rect").list() {
            [x, y, w, h] => {
                x.numeric() >= 0.
                    && y.numeric() >= 0.
                    && w.numeric() > 0.
                    && h.numeric() > 0.
                    && x.numeric() + w.numeric() <= 1.
                    && y.numeric() + h.numeric() <= 1.
            }
            _ => false,
        };
        if !bound(c) || c.field("reason").blank() || !valid {
            return Err(format!(
                "Invalid binding or normalized rectangle in diff.ignoreRegions for {}",
                c.field("route").text()
            ));
        }
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_title_as_target() {
        let s="version: 1\nproject: {id: a, name: A}\ntargets: {web: {platform: web}}\nfixtures: {}\nflows: {}\nroutes: {home: {title: Home, web: {open: /}}}\nmatrix: {a: {target: web, route: home}}";
        for t in ["title", "web", "missing"] {
            let v = crate::yaml::parse(&s.replace("target: web", &format!("target: {t}"))).unwrap();
            assert_eq!(validate(&v).is_ok(), t == "web")
        }
    }
}

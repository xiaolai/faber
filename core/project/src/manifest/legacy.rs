//! Version 1.0 to v1. Input is the typed wire record (including expanded
//! fixture options). An archived seed remains data and never becomes a command.
use super::{Map, Value};
fn obj<const N: usize>(fields: [(&str, Value); N]) -> Value {
    Value::Object(fields.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
}
fn text(s: &str) -> Value {
    Value::String(s.to_owned())
}
pub fn web_base(s: &str) -> String {
    let url = s.trim();
    let lower = url.to_ascii_lowercase();
    if url.contains("://") {
        url.into()
    } else if ["localhost", "127.0.0.1", "[::1]"]
        .iter()
        .any(|prefix| lower.starts_with(prefix))
    {
        format!("http://{url}")
    } else if url.contains(['.', ':']) {
        format!("https://{url}")
    } else {
        url.into()
    }
}
fn app(old: &Value, id: &str) -> Option<Value> {
    let key = match id {
        "web" => "webBaseURL",
        "macos" => "macOSBundleID",
        "ios" => "iosBundleID",
        "android" => "androidPackage",
        "windows" => "windowsProcess",
        "harmony" => "harmonyBundleID",
        _ => return None,
    };
    let top = old.field(key).text().trim();
    let s = if !top.is_empty() && matches!(id, "macos" | "web") {
        top
    } else {
        old.field("targets").field(key).text().trim()
    };
    (!s.is_empty()).then(|| {
        if id == "web" {
            Value::String(web_base(s))
        } else {
            text(s)
        }
    })
}
fn open(route: &Value, id: &str, scheme: &str) -> Value {
    let deep = route.field("deepLink").text();
    if id != "web" {
        return match deep.strip_prefix('/') {
            Some(rest) => Value::String(format!("{scheme}://{rest}")),
            None => text(deep),
        };
    }
    let web = route.field("webPath").text().trim();
    let link = if web.is_empty() { deep.trim() } else { web };
    let lower = link.to_ascii_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") || link.starts_with('/') {
        return text(link);
    }
    let relative = link.split_once("://").map_or(link, |(_, rest)| rest);
    if relative.starts_with('/') {
        text(relative)
    } else {
        Value::String(format!("/{relative}"))
    }
}
pub fn upgrade(old: &Value) -> Result<Value, String> {
    let version = old.field("version").text();
    if version != "1.0" {
        return Err(format!("Unknown legacy version {version}"));
    }
    let scheme = old.field("deepLinkScheme").text();
    let mut targets = Map::new();
    let mut routes = Map::new();
    let mut fixtures = std::collections::BTreeMap::<String, Map>::new();
    let mut flows = Map::new();
    for route in old.field("routes").list() {
        let key = route.field("id").text();
        if routes.contains_key(key) {
            return Err(format!("Duplicate legacy route {key}"));
        }
        let mut bindings = Map::from([("title".into(), route.field("title").clone())]);
        let mut options = Map::new();
        for fixture in route.field("fixtures").list() {
            let k = fixture.field("name").text();
            if options
                .insert(k.into(), fixture.field("options").clone())
                .is_some()
            {
                return Err(format!("Duplicate legacy fixture {k}"));
            }
        }
        for platform in route.field("platforms").list() {
            let id = platform.text();
            targets.entry(id.into()).or_insert_with(|| {
                let mut target = Map::from([("platform".into(), platform.clone())]);
                if let Some(a) = app(old, id) {
                    target.insert("app".into(), a);
                }
                Value::Object(target)
            });
            for k in options.keys() {
                fixtures
                    .entry(k.clone())
                    .or_default()
                    .insert(id.into(), obj([]));
            }
            bindings.insert(
                id.into(),
                obj([
                    ("open", open(route, id, scheme)),
                    ("fixtures", Value::Object(options.clone())),
                ]),
            );
        }
        routes.insert(key.into(), Value::Object(bindings));
    }
    for flow in old.field("flows").list() {
        let key = flow.field("id").text();
        if flows.contains_key(key) {
            return Err(format!("Duplicate legacy flow {key}"));
        }
        let mut steps = Vec::new();
        for step in flow.field("steps").list() {
            let mut action = step.field("action").fields()?.clone();
            let op = action
                .remove("kind")
                .ok_or("Legacy action requires a kind")?;
            action.insert("op".into(), op);
            let to = step.field("toRoute");
            let expect = match step.get("assertions") {
                Some(values) => obj([("route", to.clone()), ("assertions", values.clone())]),
                None => obj([("route", to.clone())]),
            };
            steps.push(obj([
                ("from", step.field("fromRoute").clone()),
                ("to", to.clone()),
                ("action", Value::Object(action)),
                ("expect", expect),
            ]));
        }
        flows.insert(key.into(), Value::Array(steps));
    }
    Ok(obj([
        ("version", Value::Integer(1)),
        (
            "project",
            obj([("id", text(scheme)), ("name", old.field("app").clone())]),
        ),
        ("targets", Value::Object(targets)),
        ("routes", Value::Object(routes)),
        (
            "fixtures",
            Value::Object(
                fixtures
                    .into_iter()
                    .map(|(k, v)| (k, Value::Object(v)))
                    .collect(),
            ),
        ),
        ("flows", Value::Object(flows)),
        ("matrix", obj([])),
    ]))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn paths() {
        let route = obj([("deepLink", text("demo://page"))]);
        assert_eq!(open(&route, "web", "demo"), text("/page"));
        assert_eq!(open(&route, "ios", "demo"), text("demo://page"));
        assert_eq!(web_base(" localhost:8090 "), "http://localhost:8090");
        assert_eq!(web_base("example.org"), "https://example.org")
    }
}

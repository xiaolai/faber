//! Repository probes accept relative paths and bounded host-supplied text.
//! No filesystem traversal, project build or generated command runs here.
pub fn priority(kind: u8, position: u8) -> u8 {
    match kind {
        1 => 1 + position.min(2),
        2 => 4 + position.min(2),
        3 => 10,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_project_recipe_v1(
    shared: bool,
    build: bool,
    entry: bool,
    demo: bool,
) -> u8 {
    if shared && build && entry {
        1 + u8::from(demo)
    } else {
        0
    }
}
pub fn route_priority(path: &str) -> u8 {
    let lower = path.to_ascii_lowercase();
    let file = lower.rsplit('/').next().unwrap_or("");
    let kind = match file {
        "faber.routes.json" => 1,
        "routes.json" => 2,
        _ if [
            "src/routes.ts",
            "src/routes.tsx",
            "src/routes.js",
            "src/routes.jsx",
            "src/router.ts",
            "src/router.tsx",
            "src/router.js",
            "src/router.jsx",
            "app/routes.ts",
            "app/routes.tsx",
        ]
        .iter()
        .any(|p| {
            lower
                .strip_suffix(p)
                .is_some_and(|prefix| prefix.is_empty() || prefix.ends_with('/'))
        }) =>
        {
            3
        }
        _ => 0,
    };
    priority(
        kind,
        if path == format!("contracts/{file}") {
            0
        } else if path == file {
            1
        } else {
            2
        },
    )
}
const MAC: u16 = 1;
const IOS: u16 = 2;
const ANDROID: u16 = 4;
const WINDOWS: u16 = 8;
const LINUX: u16 = 16;
const HARMONY: u16 = 32;
const WEB: u16 = 64;
const APPLE: u16 = 128;
const NEXT: u16 = 256;
const TOKENS: u16 = 512;
const READ: u16 = 1024;
pub fn classify(path: &str, contents: &str) -> u16 {
    let name = path.rsplit('/').next().unwrap_or("");
    let lower = path.to_ascii_lowercase();
    let file = lower.rsplit('/').next().unwrap_or("");
    let mut flags = 0;
    if ["token", "theme", "designsystem", "design-system", "/ds/"]
        .iter()
        .any(|m| lower.contains(m))
        || lower.starts_with("ds/")
    {
        flags |= TOKENS
    }
    let apple = if name == "Package.swift" {
        Some((contents.contains(".macOS("), contents.contains(".iOS(")))
    } else if file.ends_with(".xcodeproj") {
        Some((
            contents.contains("MACOSX_DEPLOYMENT_TARGET"),
            contents.contains("IPHONEOS_DEPLOYMENT_TARGET"),
        ))
    } else if file == "project.yml" {
        let word = |name| {
            contents
                .split(|c: char| !c.is_alphanumeric() && c != '_')
                .any(|w| w == name)
        };
        Some((word("macOS"), word("iOS")))
    } else if name == "Info.plist" {
        Some((
            contents.contains("LSMinimumSystemVersion") || contents.contains("NSPrincipalClass"),
            [
                "UIRequiredDeviceCapabilities",
                "UIApplicationSceneManifest",
                "LSRequiresIPhoneOS",
            ]
            .iter()
            .any(|m| contents.contains(m)),
        ))
    } else {
        None
    };
    if let Some((mac, ios)) = apple {
        flags |= APPLE | READ;
        if mac {
            flags |= MAC
        }
        if ios {
            flags |= IOS
        }
    }
    if file.ends_with(".csproj") || file.ends_with(".sln") || file == "package.appxmanifest" {
        flags |= WINDOWS
    }
    if matches!(file, "build.gradle" | "build.gradle.kts") || name == "AndroidManifest.xml" {
        flags |= ANDROID
    }
    if matches!(file, "oh-package.json5" | "module.json5") || lower.ends_with("appscope/app.json5")
    {
        flags |= HARMONY
    }
    if ["vite", "next", "nuxt", "svelte", "astro"]
        .iter()
        .any(|m| file.starts_with(&format!("{m}.config.")))
    {
        flags |= WEB
    }
    if file.starts_with("next.config.") {
        flags |= NEXT
    }
    if file.ends_with(".desktop") || file == "meson.build" {
        flags |= LINUX
    }
    if matches!(name, "Cargo.toml" | "CMakeLists.txt") {
        flags |= READ;
        let c = contents.to_ascii_lowercase();
        if [
            "gtk4",
            "gtk-rs",
            "libadwaita",
            "adw",
            "iced",
            "egui",
            "eframe",
            "slint",
            "tauri",
            "relm4",
            "fltk",
            "qt5",
            "qt6",
            "wxwidgets",
            "sdl2",
            "wayland",
            "x11",
            "gdk",
            "pkg_check_modules(gtk",
        ]
        .iter()
        .any(|m| c.contains(m))
        {
            flags |= LINUX
        }
    }
    flags
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn scope_and_order() {
        assert_eq!(route_priority("contracts/faber.routes.json"), 1);
        assert_eq!(route_priority("app/routes.ts"), 10);
        assert_eq!(route_priority("myapp/routes.ts"), 0);
        assert_eq!(route_priority("x/routes.json"), 6);
        assert_eq!(classify("x/project.yml", "macOS iOSApp") & 3, MAC);
        assert_eq!(classify("linux/Cargo.toml", "Gtk4") & LINUX, LINUX);
        assert_eq!(classify("app/module.json5", ""), HARMONY);
        assert_eq!(classify("app/next.config.js", ""), WEB | NEXT)
    }
}

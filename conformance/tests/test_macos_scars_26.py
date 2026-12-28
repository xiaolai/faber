"""Measured macOS 26/27 blind-spot regression tests:
- Static rule `macos.sidebar.native-selection` (alias `macos-sidebar-fake-selection`)
- Assets rule `APPLE-MACOS-SDK-COMPAT` (Mach-O `LC_BUILD_VERSION` / `LC_VERSION_MIN_MACOSX`)
"""

from __future__ import annotations

import struct
from pathlib import Path
from typing import Sequence, Tuple

from conformance import asset_gate, hig_flywheel
from conformance.analyzers.common import load_faber_yaml_config
from conformance.analyzers.swift_ast import analyze_swift
from conformance.audit import run_unified_audit

_MH_MAGIC_64 = 0xFEEDFACF
_MH_EXECUTE = 2
_MH_DYLIB = 6
_CPU_TYPE_ARM64 = 0x0100000C
_CPU_TYPE_X86_64 = 0x01000007
_LC_VERSION_MIN_MACOSX = 0x24
_LC_BUILD_VERSION = 0x32
_PLATFORM_MACOS = 1
_FAT_MAGIC = 0xCAFEBABE
_FAT_MAGIC_64 = 0xCAFEBABF


def _encode_ver(major: int, minor: int = 0, patch: int = 0) -> int:
    return ((major & 0xFFFF) << 16) | ((minor & 0xFF) << 8) | (patch & 0xFF)


def _build_thin_macho64(
    *,
    sdk: Tuple[int, int, int] = (26, 0, 0),
    minos: Tuple[int, int, int] = (26, 0, 0),
    cputype: int = _CPU_TYPE_ARM64,
    filetype: int = _MH_EXECUTE,
    legacy_cmd: bool = False,
    platform_id: int = _PLATFORM_MACOS,
) -> bytes:
    if legacy_cmd:
        cmd = struct.pack(
            "<IIII",
            _LC_VERSION_MIN_MACOSX,
            16,
            _encode_ver(*minos),
            _encode_ver(*sdk),
        )
    else:
        cmd = struct.pack(
            "<IIIIII",
            _LC_BUILD_VERSION,
            24,
            platform_id,
            _encode_ver(*minos),
            _encode_ver(*sdk),
            0,
        )
    header = struct.pack(
        "<IIIIIIII",
        _MH_MAGIC_64,
        cputype,
        0,
        filetype,
        1,
        len(cmd),
        0,
        0,
    )
    return header + cmd


def _build_fat_macho(slices: Sequence[Tuple[int, bytes]], *, fat64: bool = False) -> bytes:
    magic = _FAT_MAGIC_64 if fat64 else _FAT_MAGIC
    arch_size = 32 if fat64 else 20
    offset = 8 + len(slices) * arch_size
    entries = bytearray()
    blobs = bytearray()
    for cputype, data in slices:
        if fat64:
            entries.extend(struct.pack(">IIQQII", cputype, 0, offset, len(data), 0, 0))
        else:
            entries.extend(struct.pack(">IIIII", cputype, 0, offset, len(data), 0))
        blobs.extend(data)
        offset += len(data)
    return struct.pack(">II", magic, len(slices)) + bytes(entries) + bytes(blobs)


def _sidebar_findings(source: str, filename: str = "MainShellView.swift"):
    return [f for f in analyze_swift(Path(filename), source, platform="macos") if f.rule_id == "macos.sidebar.native-selection"]


def _write_faber_yaml(root: Path, target_os: str | None) -> None:
    if target_os is None:
        return
    (root / "faber.yaml").write_text(
        f'version: 1\nplatforms:\n  macos:\n    targetOS: "{target_os}"\n',
        encoding="utf-8",
    )


# ---------------------------------------------------------------------------
# Part A: macos.sidebar.native-selection
# ---------------------------------------------------------------------------


def test_sidebar_helper_fake_selection_fails() -> None:
    source = """
    import SwiftUI
    struct MainShellView: View {
        var body: some View {
            List {
                sidebarNavButton(title: "Library", systemImage: "square.grid.2x2", isSelected: true) {}
            }
            .listStyle(.sidebar)
        }

        private func sidebarNavButton(
            title: String,
            systemImage: String,
            isSelected: Bool,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Label(title, systemImage: systemImage)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                RoundedRectangle(cornerRadius: UPTokens.Radius.sm)
                    .fill(isSelected ? Color.accentColor.opacity(UPTokens.Opacity.badgeFill) : Color.clear)
            )
        }
    }
    """
    hits = _sidebar_findings(source)
    assert len(hits) == 1
    assert hits[0].legacy_alias == "macos-sidebar-fake-selection"
    assert ".listRowBackground" in hits[0].snippet


def test_sidebar_inline_reversed_and_wrapper_patterns_fail() -> None:
    inline = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                ForEach(items) { item in
                    Button(item.title) {}
                        .buttonStyle(.plain)
                        .listRowBackground(Color.accentColor)
                }
            }
            .listStyle(.sidebar)
        }
    }
    """
    assert len(_sidebar_findings(inline)) == 1

    reversed_order = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                Button { select() } label: { Label("Home", systemImage: "house") }
                    .listRowBackground { Color.accentColor }
                    .buttonStyle(PlainButtonStyle())
            }
            .listStyle(SidebarListStyle())
        }
    }
    """
    assert len(_sidebar_findings(reversed_order)) == 1

    wrapper = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                HStack {
                    Button("Home") {}
                        .buttonStyle(.plain)
                }
                .listRowBackground(RoundedRectangle(cornerRadius: UPTokens.Radius.sm).fill(Color.clear))
            }
            .listStyle(.sidebar)
        }
    }
    """
    assert len(_sidebar_findings(wrapper)) == 1


def test_sidebar_native_selection_and_borderless_action_pass() -> None:
    source = """
    import SwiftUI
    struct MainShellView: View {
        @State private var selection: String?
        var body: some View {
            List(selection: $selection) {
                Label("Now Playing", systemImage: "play.rectangle.fill")
                    .tag("now-playing")
                Section("Actions") {
                    Button(action: {}) {
                        Label("Add Source", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .listStyle(.sidebar)
        }
    }
    """
    assert _sidebar_findings(source) == []


def test_sidebar_claviger_vault_window_pattern_has_zero_false_positives() -> None:
    source = """
    import SwiftUI
    struct VaultWindow: View {
        @State private var sidebarSelection: String?
        var body: some View {
            List(selection: $sidebarSelection) {
                Section {
                    Button {
                        sidebarSelection = "settings"
                    } label: {
                        HStack {
                            Label("Settings", systemImage: "gearshape")
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-button")
                    .tag("settings")
                }
                Section {
                    Button("Refresh") {}
                        .buttonStyle(.plain)
                    Label("Inbox", systemImage: "tray")
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
        }

        private func sidebarFolderRow(_ name: String) -> some View {
            let isDropTarget = false
            return Label(name, systemImage: "folder")
                .padding(.vertical, UPTokens.Space.xs)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: UPTokens.Radius.sm, style: .continuous)
                        .fill(isDropTarget ? Color.accentColor : Color.clear)
                )
                .tag(name)
                .dropDestination(for: String.self) { _, _ in false }
        }
    }
    """
    assert _sidebar_findings(source, filename="VaultWindow.swift") == []


def test_sidebar_scoping_ignores_inset_list_and_its_helpers_in_same_file() -> None:
    inline_mixed = """
    import SwiftUI
    struct SplitView: View {
        @State private var selection: String?
        var body: some View {
            NavigationSplitView {
                List(selection: $selection) {
                    Label("Library", systemImage: "square.grid.2x2").tag("lib")
                }
                .listStyle(.sidebar)
            } detail: {
                List {
                    Button("Inspect") {}
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.inset)
            }
        }
    }
    """
    assert _sidebar_findings(inline_mixed) == []

    helper_mixed = """
    import SwiftUI
    struct SplitView: View {
        @State private var selection: String?
        var body: some View {
            NavigationSplitView {
                List(selection: $selection) {
                    Label("Library", systemImage: "square.grid.2x2").tag("lib")
                }
                .listStyle(.sidebar)
            } detail: {
                List {
                    detailRowButton("Inspect") {}
                }
                .listStyle(.inset)
            }
        }

        private func detailRowButton(_ title: String, action: @escaping () -> Void) -> some View {
            Button(title, action: action)
                .buttonStyle(.plain)
                .listRowBackground(Color.accentColor)
        }
    }
    """
    assert _sidebar_findings(helper_mixed) == []


def test_sidebar_non_sidebar_waivers_and_comments_pass() -> None:
    non_sidebar = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                Button("A") {}
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.inset)
        }
    }
    """
    assert _sidebar_findings(non_sidebar) == []

    waived_short = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                Button("A") {}
                    .buttonStyle(.plain)
                    // faber-allow: sidebar-native-selection Custom drag selection surface
                    .listRowBackground(Color.clear)
            }
            .listStyle(.sidebar)
        }
    }
    """
    assert _sidebar_findings(waived_short) == []

    waived_alias = """
    import SwiftUI
    struct S: View {
        var body: some View {
            List {
                Button("A") {}
                    .buttonStyle(.plain)
                    // faber-allow: macos-sidebar-fake-selection Legacy compatibility row
                    .listRowBackground(Color.clear)
            }
            .listStyle(.sidebar)
        }
    }
    """
    assert _sidebar_findings(waived_alias) == []

    comment_only = """
    import SwiftUI
    struct S: View {
        var body: some View {
            // Do not use .listStyle(.sidebar) with .buttonStyle(.plain) and .listRowBackground(Color.clear)
            List { Text("OK") }
        }
    }
    """
    assert _sidebar_findings(comment_only) == []


def test_unified_audit_reports_canonical_id_alias_and_citation(tmp_path: Path) -> None:
    swift_file = tmp_path / "SidebarView.swift"
    swift_file.write_text(
        """
import SwiftUI
struct SidebarView: View {
    var body: some View {
        List {
            Button(action: {}) {
                Label("Library", systemImage: "square.grid.2x2")
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.accentColor)
        }
        .listStyle(.sidebar)
    }
}
""",
        encoding="utf-8",
    )
    receipt = run_unified_audit(target_path=swift_file, platform="macos", strict=True)
    assert receipt["exitCode"] == 1
    matches = [f for f in receipt["findings"] if f["ruleId"] == "macos.sidebar.native-selection"]
    assert len(matches) == 1
    assert matches[0]["legacyAlias"] == "macos-sidebar-fake-selection"
    assert matches[0]["officialCitation"] == "apple-mac"


# ---------------------------------------------------------------------------
# Part B: APPLE-MACOS-SDK-COMPAT
# ---------------------------------------------------------------------------


def test_load_faber_yaml_config_reads_macos_target_os(tmp_path: Path) -> None:
    _write_faber_yaml(tmp_path, "26.0")
    assert load_faber_yaml_config(tmp_path)["macos_target_os"] == "26.0"

    apple_dir = tmp_path / "apple_fallback"
    apple_dir.mkdir()
    (apple_dir / "faber.yaml").write_text(
        'version: 1\nplatforms:\n  apple:\n    targetOS: "27.0"\n',
        encoding="utf-8",
    )
    assert load_faber_yaml_config(apple_dir)["macos_target_os"] == "27.0"


def test_macho_sdk_compat_thin_and_build_dir_fail(tmp_path: Path) -> None:
    _write_faber_yaml(tmp_path, "26.0")
    app_bin = tmp_path / "MyApp.app" / "Contents" / "MacOS" / "MyApp"
    app_bin.parent.mkdir(parents=True)
    app_bin.write_bytes(_build_thin_macho64(sdk=(15, 0, 0), minos=(15, 0, 0)))

    build_bin = tmp_path / "build" / "OtherApp.app" / "Contents" / "MacOS" / "OtherApp"
    build_bin.parent.mkdir(parents=True)
    build_bin.write_bytes(_build_thin_macho64(sdk=(15, 2, 0), minos=(15, 0, 0)))

    report = asset_gate.audit_assets(tmp_path, "macos")
    assert report["exitCode"] == 1
    sdk_checks = [c for c in report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"]
    assert len(sdk_checks) == 2
    assert all(c["status"] == "FAIL" for c in sdk_checks)
    assert any("15.0 < 26.0" in c["detail"] for c in sdk_checks)
    assert any("15.2 < 26.0" in c["detail"] for c in sdk_checks)
    assert all(c["id"] != "MACOS-ASSETS-MISSING" for c in report["checks"])


def test_macho_sdk_compat_universal_fat_and_legacy_cmd(tmp_path: Path) -> None:
    _write_faber_yaml(tmp_path, "26.0")
    mixed_fat = _build_fat_macho(
        [
            (_CPU_TYPE_ARM64, _build_thin_macho64(sdk=(26, 0, 0), cputype=_CPU_TYPE_ARM64)),
            (_CPU_TYPE_X86_64, _build_thin_macho64(sdk=(15, 0, 0), cputype=_CPU_TYPE_X86_64)),
        ]
    )
    fat_path = tmp_path / "Mixed.app" / "Contents" / "MacOS" / "Mixed"
    fat_path.parent.mkdir(parents=True)
    fat_path.write_bytes(mixed_fat)

    legacy_path = tmp_path / "Legacy.app" / "Contents" / "MacOS" / "Legacy"
    legacy_path.parent.mkdir(parents=True)
    legacy_path.write_bytes(_build_thin_macho64(sdk=(15, 0, 0), minos=(14, 0, 0), legacy_cmd=True))

    report = asset_gate.audit_assets(tmp_path, "macos")
    assert report["exitCode"] == 1
    sdk_checks = {Path(c["path"]).name: c for c in report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"}
    assert sdk_checks["Mixed"]["status"] == "FAIL"
    assert sdk_checks["Mixed"]["metric"] == 15.0
    assert sdk_checks["Legacy"]["status"] == "FAIL"
    assert "LC_VERSION_MIN_MACOSX" in sdk_checks["Legacy"]["detail"]


def test_macho_sdk_compat_good_thin_and_universal_pass(tmp_path: Path) -> None:
    _write_faber_yaml(tmp_path, "26.0")
    thin_26 = tmp_path / "Good26.app" / "Contents" / "MacOS" / "Good26"
    thin_26.parent.mkdir(parents=True)
    thin_26.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))

    fat_27 = tmp_path / "Good27.app" / "Contents" / "MacOS" / "Good27"
    fat_27.parent.mkdir(parents=True)
    fat_27.write_bytes(
        _build_fat_macho(
            [
                (_CPU_TYPE_ARM64, _build_thin_macho64(sdk=(26, 0, 0), cputype=_CPU_TYPE_ARM64)),
                (_CPU_TYPE_X86_64, _build_thin_macho64(sdk=(27, 0, 0), cputype=_CPU_TYPE_X86_64)),
            ],
            fat64=True,
        )
    )

    report = asset_gate.audit_assets(tmp_path, "macos")
    assert report["status"] == "PASS"
    assert report["exitCode"] == 0
    assert report["failureCount"] == 0
    sdk_checks = [c for c in report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"]
    assert len(sdk_checks) == 2
    assert all(c["status"] == "PASS" for c in sdk_checks)
    assert all(c["id"] != "MACOS-ASSETS-MISSING" for c in report["checks"])


def test_macho_sdk_compat_skips_legacy_target_os_and_ignores_dylib_and_java(tmp_path: Path) -> None:
    legacy_root = tmp_path / "legacy"
    legacy_root.mkdir()
    _write_faber_yaml(legacy_root, "15.0")
    old_bin = legacy_root / "OldApp.app" / "Contents" / "MacOS" / "OldApp"
    old_bin.parent.mkdir(parents=True)
    old_bin.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))
    report = asset_gate.audit_assets(legacy_root, "macos")
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in report["checks"])

    non_exec = tmp_path / "non_exec"
    non_exec.mkdir()
    dylib = non_exec / "libfoo"
    dylib.write_bytes(_build_thin_macho64(sdk=(15, 0, 0), filetype=_MH_DYLIB))
    java_cls = non_exec / "Hello.class"
    java_cls.write_bytes(struct.pack(">IHH", _FAT_MAGIC, 0, 61) + b"\x00" * 64)
    assert asset_gate.inspect_macho_macos_sdks(dylib) is None
    assert asset_gate.inspect_macho_macos_sdks(java_cls) is None
    assert asset_gate.discover(non_exec)["macos_binaries"] == []


def test_macho_sdk_compat_requires_explicit_target_os_26(tmp_path: Path) -> None:
    no_yaml = tmp_path / "no_yaml"
    old_bin = no_yaml / "App.app" / "Contents" / "MacOS" / "App"
    old_bin.parent.mkdir(parents=True)
    old_bin.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    mac_report = asset_gate.audit_assets(no_yaml, "macos")
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in mac_report["checks"])
    assert [c["id"] for c in mac_report["checks"]] == ["MACOS-ASSETS-MISSING"]

    all_report = asset_gate.audit_assets(no_yaml)
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in all_report["checks"])
    assert [c["id"] for c in all_report["checks"]] == ["ASSETS-NONE"]

    no_target = tmp_path / "no_target"
    ok_bin = no_target / "App.app" / "Contents" / "MacOS" / "App"
    ok_bin.parent.mkdir(parents=True)
    ok_bin.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))
    (no_target / "faber.yaml").write_text("version: 1\nplatforms:\n  macos: {}\n", encoding="utf-8")

    no_target_report = asset_gate.audit_assets(no_target, "macos")
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in no_target_report["checks"])
    assert [c["id"] for c in no_target_report["checks"]] == ["MACOS-ASSETS-MISSING"]


def test_macho_sdk_compat_respects_explicit_build_and_dist_excludes(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        'version: 1\nexclude:\n  - "build/**"\n  - "dist"\nplatforms:\n  macos:\n    targetOS: "26.0"\n',
        encoding="utf-8",
    )
    build_bad = tmp_path / "build" / "Bad.app" / "Contents" / "MacOS" / "Bad"
    build_bad.parent.mkdir(parents=True)
    build_bad.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    dist_bad = tmp_path / "dist" / "BadDist.app" / "Contents" / "MacOS" / "BadDist"
    dist_bad.parent.mkdir(parents=True)
    dist_bad.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    assert asset_gate.discover(tmp_path)["macos_binaries"] == []
    report = asset_gate.audit_assets(tmp_path, "macos")
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in report["checks"])
    assert [c["id"] for c in report["checks"]] == ["MACOS-ASSETS-MISSING"]


def test_macho_sdk_compat_respects_ancestor_glob_exclude(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        'version: 1\nexclude:\n  - "build/*.app"\nplatforms:\n  macos:\n    targetOS: "26.0"\n',
        encoding="utf-8",
    )
    excluded_app = tmp_path / "build" / "OtherApp.app" / "Contents" / "MacOS" / "OtherApp"
    excluded_app.parent.mkdir(parents=True)
    excluded_app.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    kept_app = tmp_path / "dist" / "Kept.app" / "Contents" / "MacOS" / "Kept"
    kept_app.parent.mkdir(parents=True)
    kept_app.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))

    discovered = [p.name for p in asset_gate.discover(tmp_path)["macos_binaries"]]
    assert discovered == ["Kept"]
    report = asset_gate.audit_assets(tmp_path, "macos")
    assert report["exitCode"] == 0
    sdk_checks = [c for c in report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"]
    assert len(sdk_checks) == 1
    assert Path(sdk_checks[0]["path"]).name == "Kept"
    assert sdk_checks[0]["status"] == "PASS"


def test_macho_sdk_compat_discovers_swiftpm_build_products(tmp_path: Path) -> None:
    _write_faber_yaml(tmp_path, "26.0")
    pkg = tmp_path / "apple"
    pkg.mkdir()
    (pkg / "Package.swift").write_text("// swift-tools-version: 6.0\n", encoding="utf-8")

    # Bad sdk 15.0 under inherited targetOS 26.0 (both out/Products/Release and arm64-apple-macosx/debug)
    bad_rel = pkg / ".build" / "out" / "Products" / "Release" / "MyApp"
    bad_rel.parent.mkdir(parents=True)
    bad_rel.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    bad_arm = pkg / ".build" / "arm64-apple-macosx" / "debug" / "MyApp"
    bad_arm.parent.mkdir(parents=True)
    bad_arm.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    # Symlinked .build/debug -> arm64-apple-macosx/debug should deduplicate to the canonical path
    debug_link = pkg / ".build" / "debug"
    debug_link.symlink_to(pkg / ".build" / "arm64-apple-macosx" / "debug")

    # Also ensure non-product directories are never walked
    checkout_bin = pkg / ".build" / "checkouts" / "dep" / "DepTool"
    checkout_bin.parent.mkdir(parents=True)
    checkout_bin.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))

    report = asset_gate.audit_assets(pkg, "macos")
    assert report["exitCode"] == 1
    sdk_checks = [c for c in report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"]
    assert len(sdk_checks) == 2
    assert all(c["status"] == "FAIL" for c in sdk_checks)
    rel_paths = sorted(Path(c["path"]).relative_to(pkg).as_posix() for c in sdk_checks)
    assert rel_paths == [
        ".build/arm64-apple-macosx/debug/MyApp",
        ".build/out/Products/Release/MyApp",
    ]

    # Good sdk 26.0 discovered from repo root (via child/Package.swift) and deduplicated
    bad_rel.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))
    bad_arm.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))
    good_report = asset_gate.audit_assets(tmp_path, "macos")
    assert good_report["exitCode"] == 0
    good_sdk = [c for c in good_report["checks"] if c["id"] == "APPLE-MACOS-SDK-COMPAT"]
    assert len(good_sdk) == 2
    assert all(c["status"] == "PASS" for c in good_sdk)
    assert sorted(Path(c["path"]).relative_to(pkg).as_posix() for c in good_sdk) == [
        ".build/arm64-apple-macosx/debug/MyApp",
        ".build/out/Products/Release/MyApp",
    ]

    # Explicit exclude: [".build/**"] suppresses SwiftPM binaries
    (tmp_path / "faber.yaml").write_text(
        'version: 1\nexclude:\n  - ".build/**"\nplatforms:\n  macos:\n    targetOS: "26.0"\n',
        encoding="utf-8",
    )
    assert asset_gate.discover(tmp_path)["macos_binaries"] == []
    excl_report = asset_gate.audit_assets(tmp_path, "macos")
    assert all(c["id"] != "APPLE-MACOS-SDK-COMPAT" for c in excl_report["checks"])
    assert [c["id"] for c in excl_report["checks"]] == ["MACOS-ASSETS-MISSING"]


def test_hig_flywheel_stage_b_round_trip_for_macos_sdk_compat(tmp_path: Path) -> None:
    src = tmp_path / "fixtures"
    bad_bin = src / "bad" / "Bad.app" / "Contents" / "MacOS" / "Bad"
    bad_bin.parent.mkdir(parents=True)
    bad_bin.write_bytes(_build_thin_macho64(sdk=(15, 0, 0)))
    _write_faber_yaml(src / "bad", "26.0")

    good_bin = src / "good" / "Good.app" / "Contents" / "MacOS" / "Good"
    good_bin.parent.mkdir(parents=True)
    good_bin.write_bytes(_build_thin_macho64(sdk=(26, 0, 0)))
    _write_faber_yaml(src / "good", "26.0")

    clean_bin = src / "clean" / "Clean.app" / "Contents" / "MacOS" / "Clean"
    clean_bin.parent.mkdir(parents=True)
    clean_bin.write_bytes(_build_thin_macho64(sdk=(27, 0, 0)))
    _write_faber_yaml(src / "clean", "26.0")

    inbox = tmp_path / "inbox"
    sha = "a" * 64
    learned = hig_flywheel.learn(
        scar_id="macos-swiftpm-sdk-compat-fallback",
        platform="macos",
        note="macOS 26/27 disables Liquid Glass when LC_BUILD_VERSION sdk < 26.0.",
        tier="assets",
        rule_id="APPLE-MACOS-SDK-COMPAT",
        inbox=inbox,
        bad=str(src / "bad"),
        good=str(src / "good"),
        clean=str(src / "clean"),
        title="macOS 26+ SDK compatibility",
        official_citation="apple-mac",
        citation_sha256=sha,
        observed_sha256=sha,
        threshold="sdk >= 26.0",
        since="26.0",
        native_fix="Update Package.swift to .macOS(.v26) and relink with macOS 26+ SDK.",
        golden_snippet="platforms: [.macOS(.v26)]",
        detect="LC_BUILD_VERSION sdk < 26.0",
    )
    assert learned["exitCode"] == 0
    dest_rules = tmp_path / "out" / "rules.yaml"
    promoted = hig_flywheel.promote(
        "macos-swiftpm-sdk-compat-fallback",
        inbox=inbox,
        apply=True,
        rules_path=dest_rules,
    )
    assert promoted["exitCode"] == 0, promoted
    assert promoted["status"] == "PROMOTED"
    assert "APPLE-MACOS-SDK-COMPAT" in dest_rules.read_text(encoding="utf-8")


# ---------------------------------------------------------------------------
# Part C: Forced .labelStyle(.titleAndIcon) in macOS .toolbar (SDK-003 / macos.glass.native)
# ---------------------------------------------------------------------------


def _toolbar_label_style_findings(source: str, platform: str = "macos"):
    return [
        f
        for f in analyze_swift(Path("MainWindowView.swift"), source, platform=platform)
        if f.rule_id == "SDK-003" and "labelStyle" in f.message
    ]


def test_toolbar_forced_title_and_icon_fails_on_macos(tmp_path: Path) -> None:
    shorthand = """
    import SwiftUI
    struct MainWindowView: View {
        var body: some View {
            Text("Body")
                .toolbar(id: "main.toolbar") {
                    ToolbarItem(id: "inspector", placement: .primaryAction) {
                        Button {} label: {
                            Label("Inspector", systemImage: "sidebar.right")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
        }
    }
    """
    hits = _toolbar_label_style_findings(shorthand)
    assert len(hits) == 1
    assert hits[0].line == 10
    assert ".labelStyle(.titleAndIcon)" in hits[0].snippet

    explicit_type = """
    import SwiftUI
    struct MainWindowView: View {
        var body: some View {
            Text("Body")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {} label: {
                            Label("Inspect", systemImage: "sidebar.right")
                                .labelStyle(TitleAndIconLabelStyle())
                        }
                    }
                }
        }
    }
    """
    explicit_hits = _toolbar_label_style_findings(explicit_type)
    assert len(explicit_hits) == 1
    assert "TitleAndIconLabelStyle()" in explicit_hits[0].snippet

    # Unified audit emits canonical macos.glass.native
    swift_file = tmp_path / "MainWindowView.swift"
    swift_file.write_text(shorthand, encoding="utf-8")
    receipt = run_unified_audit(target_path=swift_file, platform="macos", strict=True)
    assert receipt["exitCode"] == 1
    assert any(f["ruleId"] == "macos.glass.native" and "labelStyle" in f["message"] for f in receipt["findings"])

    # Scoped strictly to macOS (iOS toolbars are unaffected)
    assert _toolbar_label_style_findings(shorthand, platform="ios") == []


def test_toolbar_native_label_and_outside_toolbar_label_style_pass() -> None:
    good = """
    import SwiftUI
    struct MainWindowView: View {
        var body: some View {
            VStack {
                Label("Header", systemImage: "star")
                    .labelStyle(.titleAndIcon)
            }
            .toolbar(id: "main.toolbar") {
                ToolbarItem(id: "inspector", placement: .primaryAction) {
                    Button {} label: {
                        Label("Inspector", systemImage: "sidebar.right")
                    }
                }
            }
        }
    }
    """
    assert _toolbar_label_style_findings(good) == []


def test_toolbar_label_style_waiver_passes() -> None:
    waived_item = """
    import SwiftUI
    struct MainWindowView: View {
        var body: some View {
            Text("Body")
                .toolbar(id: "main.toolbar") {
                    ToolbarItem(id: "status", placement: .primaryAction) {
                        Label("Live", systemImage: "circle.fill")
                            // faber-allow: toolbar-label-style Always show status wording
                            .labelStyle(.titleAndIcon)
                    }
                }
        }
    }
    """
    assert _toolbar_label_style_findings(waived_item) == []

    waived_block = """
    import SwiftUI
    struct MainWindowView: View {
        var body: some View {
            Text("Body")
                // faber-allow: toolbar-label-style Legacy toolbar wrapper
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Label("Live", systemImage: "circle.fill")
                            .labelStyle(TitleAndIconLabelStyle())
                    }
                }
        }
    }
    """
    assert _toolbar_label_style_findings(waived_block) == []

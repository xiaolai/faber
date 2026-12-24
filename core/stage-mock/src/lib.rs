//! Pure zero-float implementation of Rattle T2 `stage_mock` (`#2973`).
//!
//! Enforces schema gatekeeping, node kind/arity bounds, deterministic variant
//! resolution, monotonic hot-reload generation fencing, theme/locale/viewport
//! bounds, pure SwiftUI export gating, and Method 2 hot-swap safety checks.

/// Schema gate check (deterministic priority `1..=7`, `0` = accepted).
#[allow(clippy::too_many_arguments)]
pub fn stage_schema_check(
    schema_ver: u64,
    root_present: u64,
    unknown_kind_count: u64,
    max_depth: u64,
    node_count: u64,
    variant_count: u64,
    dup_variant_count: u64,
    epoch_valid: u64,
) -> u64 {
    if schema_ver != 1 {
        1
    } else if root_present != 1 {
        2
    } else if unknown_kind_count > 0 {
        3
    } else if max_depth > 12 {
        4
    } else if node_count == 0 || node_count > 256 {
        5
    } else if variant_count == 0 || variant_count > 8 || dup_variant_count > 0 {
        6
    } else if epoch_valid != 1 {
        7
    } else {
        0
    }
}

/// Per-node kind (`0..=21`) and child arity check.
/// Returns `0` ok, `1` unknown kind, `2` leaf has children, `3` bad limit, `4` children exceeded.
pub fn stage_node_kind_check(
    kind: u64,
    is_container: u64,
    child_count: u64,
    max_children: u64,
) -> u64 {
    if kind > 21 {
        1
    } else if is_container > 1 {
        2
    } else if is_container == 0 {
        if child_count > 0 {
            2
        } else if max_children == 0 || max_children > 64 {
            3
        } else {
            0
        }
    } else if max_children == 0 || max_children > 64 {
        3
    } else if child_count > max_children {
        4
    } else {
        0
    }
}

/// Deterministic active variant resolver.
/// Returns `255` (`NO_VARIANT`) unless `accepted == 1` and `1 <= variant_count <= 8`.
pub fn stage_variant_resolve(
    accepted: u64,
    variant_count: u64,
    requested_idx: u64,
    fallback_idx: u64,
) -> u64 {
    if accepted != 1 || variant_count == 0 || variant_count > 8 {
        255
    } else if requested_idx < variant_count {
        requested_idx
    } else if fallback_idx < variant_count {
        fallback_idx
    } else {
        0
    }
}

/// Monotonic hot-reload generation fencing and stale-frame rejection.
/// Returns `0` bad epoch, `1` wrong screen, `2` stale frame, `3` duplicate frame, `4` accept advance.
pub fn stage_generation_fence(
    current_gen: u64,
    incoming_gen: u64,
    source_epoch_ok: u64,
    same_screen: u64,
) -> u64 {
    if source_epoch_ok != 1 {
        0
    } else if same_screen != 1 {
        1
    } else if incoming_gen < current_gen {
        2
    } else if incoming_gen == current_gen {
        3
    } else {
        4
    }
}

/// Theme (`0`=light, `1`=dark), locale (`0`=en, `1`=zh, `2`=ja), scale (`10|20|30`), and viewport check.
/// Returns `0` ok, `1` bad theme, `2` bad locale, `3` bad scale, `4` bad viewport.
pub fn stage_theme_locale_check(
    theme: u64,
    locale: u64,
    scale_x10: u64,
    width: u64,
    height: u64,
) -> u64 {
    if theme > 1 {
        1
    } else if locale > 2 {
        2
    } else if scale_x10 != 10 && scale_x10 != 20 && scale_x10 != 30 {
        3
    } else if !(320..=3840).contains(&width) || !(240..=2160).contains(&height) {
        4
    } else {
        0
    }
}

/// Pure deterministic SwiftUI code-export guard.
/// Returns `0` allow, `1` not accepted, `2` source mutated, `3` nondeterministic,
/// `4` non-native HTML, `5` magic number, `6` unguarded glass API.
pub fn stage_export_purity_guard(
    accepted: u64,
    source_mutated: u64,
    deterministic_ast: u64,
    contains_html: u64,
    contains_magic_number: u64,
    has_unguarded_glass: u64,
) -> u64 {
    if accepted != 1 {
        1
    } else if source_mutated != 0 {
        2
    } else if deterministic_ast != 1 {
        3
    } else if contains_html != 0 {
        4
    } else if contains_magic_number != 0 {
        5
    } else if has_unguarded_glass != 0 {
        6
    } else {
        0
    }
}

/// Single-file SwiftUI hot-swap safety gate (Method 2).
/// Returns `0` ok, `1` not Swift, `2` missing SwiftUI, `3` forbidden call, `4` file size, `5` compile fail.
pub fn stage_hotswap_gate(
    ext_is_swift: u64,
    has_import_swiftui: u64,
    has_forbidden_call: u64,
    file_bytes: u64,
    max_bytes: u64,
    compile_ok: u64,
) -> u64 {
    if ext_is_swift != 1 {
        1
    } else if has_import_swiftui != 1 {
        2
    } else if has_forbidden_call != 0 {
        3
    } else if max_bytes == 0 || max_bytes > 262_144 || file_bytes == 0 || file_bytes > max_bytes {
        4
    } else if compile_ok != 1 {
        5
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decisive_counterexamples_hold() {
        assert_eq!(stage_schema_check(1, 1, 1, 3, 12, 3, 0, 1), 3);
        assert_eq!(stage_schema_check(1, 1, 0, 13, 20, 3, 0, 1), 4);
        assert_eq!(stage_schema_check(1, 1, 0, 4, 20, 3, 1, 1), 6);
        assert_eq!(stage_schema_check(1, 1, 0, 12, 256, 8, 0, 1), 0);
        assert_eq!(stage_node_kind_check(10, 0, 1, 16), 2);
        assert_eq!(stage_node_kind_check(22, 1, 0, 16), 1);
        assert_eq!(stage_variant_resolve(0, 3, 0, 0), 255);
        assert_eq!(stage_variant_resolve(1, 3, 2, 0), 2);
        assert_eq!(stage_variant_resolve(1, 3, 9, 1), 1);
        assert_eq!(stage_generation_fence(5, 4, 1, 1), 2);
        assert_eq!(stage_generation_fence(5, 5, 1, 1), 3);
        assert_eq!(stage_generation_fence(5, 6, 1, 1), 4);
        assert_eq!(stage_theme_locale_check(1, 1, 20, 1120, 720), 0);
        assert_eq!(stage_theme_locale_check(1, 1, 15, 1120, 720), 3);
        assert_eq!(stage_export_purity_guard(1, 0, 1, 1, 0, 0), 4);
        assert_eq!(stage_export_purity_guard(1, 0, 1, 0, 1, 0), 5);
        assert_eq!(stage_export_purity_guard(1, 0, 1, 0, 0, 0), 0);
        assert_eq!(stage_hotswap_gate(1, 1, 1, 1024, 262_144, 1), 3);
        assert_eq!(stage_hotswap_gate(1, 1, 0, 1024, 262_144, 1), 0);
    }
}

//! MCP discovery and invocation use the same admitted tool set.
#[no_mangle]
pub extern "C" fn faber_mcp_tool_v1(
    disabled: bool,
    offline: bool,
    legacy: bool,
    hig: bool,
    design: bool,
    review: bool,
) -> bool {
    if disabled {
        !offline && legacy
    } else if offline {
        hig || design
    } else {
        legacy || design || review
    }
}
#[no_mangle]
pub extern "C" fn faber_mcp_dispatch_v1(
    allowed: bool,
    review: bool,
    design: bool,
    legacy: bool,
    restricted: bool,
    list: bool,
) -> u8 {
    if !allowed {
        if review {
            1
        } else if design {
            2
        } else if legacy {
            3
        } else {
            5
        }
    } else if restricted && !list {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_mcp_set_v1(width: bool, height: bool, activity: bool, other: bool) -> u8 {
    if width != height {
        0
    } else if activity {
        if !width && !other {
            2
        } else {
            0
        }
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_mcp_scope_v1(
    assets: bool,
    path: bool,
    target: bool,
    manifest: bool,
    rubric: bool,
    input: bool,
) -> u8 {
    if assets {
        if path || target {
            2
        } else {
            1
        }
    } else if !path && !target && !manifest && !rubric && !input {
        0
    } else if target && manifest && !rubric && !input {
        4
    } else {
        3
    }
}

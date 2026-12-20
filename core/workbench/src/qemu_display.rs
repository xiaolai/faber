//! The daemon and Screen Sharing each get one private listener on the same framebuffer.
pub(crate) fn display_args(base: &str) -> Option<[String; 6]> {
    if !base.starts_with('/')
        || base.len() + ".share".len() >= 104
        || !base
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"/.-_".contains(&b))
        || base
            .split('/')
            .skip(1)
            .any(|s| matches!(s, "." | ".." | ""))
    {
        return None;
    }
    Some([
        "-vnc".into(),
        format!("unix:{base}.rfb,id=console"),
        "-vnc".into(),
        format!("unix:{base}.share,id=share,password=on"),
        "-qmp".into(),
        format!("unix:{base}.qmp,server=on,wait=off"),
    ])
}

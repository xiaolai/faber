/// Thin SwiftPM anchor owning the offline `RustCore` build tool plugin and
/// `libfaber_host_bridge.a` + `sqlite3` linker flags so pure-Swift data
/// targets (`FaberSpecRegistry`) carry zero Rust or native linker dependencies.
public enum FaberNativeBridge {
    public static let isLinked = true
}

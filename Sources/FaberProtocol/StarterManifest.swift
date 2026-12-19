import FaberRust

extension FaberManifest {
    /// This built-in fixture is compiled into the shared core.
    package static let starter = try! FaberManifest.parse(yaml: String(cString: faber_project_starter_v1()))
}

import Foundation
import Testing

/// Exercise the actual distribution schemas with an independent implementation.
/// Keep the Python dependency and subprocess entirely outside the shipped module.
func validateSchema(_ fixture: Data, named name: String, valid: Bool = true) throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let schema = root.appendingPathComponent("schemas/\(name).schema.json")
    #if !FABER_APP_STORE
    let validator = Process()
    validator.executableURL = URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/python3")
    validator.arguments = ["-c", """
        import json, sys
        try:
            from jsonschema.validators import validator_for
        except ModuleNotFoundError:
            sys.exit(f"Schema tests require jsonschema. Install with {sys.executable} -m pip install --user jsonschema")
        with open(sys.argv[1], encoding="utf-8") as f:
            schema = json.load(f)
        cls = validator_for(schema)
        cls.check_schema(schema)
        error = next(cls(schema).iter_errors(json.load(sys.stdin)), None)
        if error is not None:
            print(error.json_path, error.message[:1000])
            sys.exit(10)
        """, schema.path]
    let input = Pipe()
    let output = Pipe()
    validator.standardInput = input
    validator.standardOutput = output
    validator.standardError = output
    try validator.run()
    try input.fileHandleForWriting.write(contentsOf: fixture)
    try input.fileHandleForWriting.close()
    let diagnostic = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    validator.waitUntilExit()
    #expect(validator.terminationStatus == (valid ? 0 : 10),
            "\(name): expected \(valid ? "valid" : "invalid") fixture. \(diagnostic)")
    #else
    // The sandbox gate checks JSON readability without spawning the external validator.
    _ = try JSONSerialization.jsonObject(with: Data(contentsOf: schema))
    _ = try JSONSerialization.jsonObject(with: fixture, options: .fragmentsAllowed)
    #endif
}

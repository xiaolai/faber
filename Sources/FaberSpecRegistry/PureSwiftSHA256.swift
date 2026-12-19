import Foundation
import FaberRust

/// Compatibility facade for registry callers across macOS, Linux and Windows.
public enum PureSwiftSHA256 {
    public static func digest(_ data: Data) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 32)
        let ok = data.withUnsafeBytes { raw in
            bytes.withUnsafeMutableBufferPointer { output in
                faber_registry_sha256_v1(raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                         output.baseAddress, output.count)
            }
        }
        precondition(ok, "Invalid registry digest buffers")
        return bytes
    }

    public static func hexDigest(of data: Data) -> String {
        digest(data).map { String(format: "%02x", $0) }.joined()
    }
}

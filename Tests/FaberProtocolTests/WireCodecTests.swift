import FaberProtocol
import Foundation
import Testing

@Suite("Control and media wire contracts")
struct WireCodecTests {
    @Test("Control prefix counts UTF-8 bytes in network order and preserves JSON values")
    func controlFrame() throws {
        let request = JSONRPCMessage.request(
            id: .integer(9_007_199_254_740_993), method: "inspect",
            params: .object(["session": .string("窗口"), "som": .bool(true),
                             "flags": .array([.null, .number(0.75), .integer(-1)])])
        )
        let frame = try JSONRPCCodec.encode(request)
        let length = frame.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        #expect(length == frame.count - 4)
        #expect(try JSONRPCCodec.payloadLength(from: frame.prefix(4)) == length)
        let body = try #require(JSONSerialization.jsonObject(with: frame.dropFirst(4)) as? [String: Any])
        #expect(body["jsonrpc"] as? String == "2.0")
        #expect(body["method"] as? String == "inspect")
        #expect(try JSONRPCCodec.decode(frame) == request)
    }

    @Test("Unsigned epochs and log cursors survive the full control channel without rounding")
    func unsignedCounters() throws {
        let request = JSONRPCMessage.request(
            id: .unsigned(UInt64.max), method: "inspect",
            params: .object(["epoch": .unsigned(UInt64.max - 1), "logs": .object(["after": .unsigned(UInt64.max)])])
        )
        let response = JSONRPCMessage.result(id: .unsigned(UInt64.max), value: .unsigned(UInt64.max))
        for message in [request, response] {
            let bytes = try JSONRPCCodec.encode(message)
            #expect(String(decoding: bytes.dropFirst(4), as: UTF8.self).contains("18446744073709551615"))
            #expect(try JSONRPCCodec.decode(bytes) == message)
        }
    }

    @Test("Missing IDs are notifications and explicit null is preserved")
    func rpcSemantics() throws {
        let messages: [JSONRPCMessage] = [
            .request(method: "session.list"),
            .request(id: .null, method: "daemon.health", params: .array([])),
            .result(id: .string("r1"), value: .null),
            .error(id: .null, error: .init(code: -32600, message: "Invalid Request", data: .null)),
            .batch([.request(id: .integer(2), method: "inspect"), .request(method: "session.stop")]),
        ]
        for message in messages {
            #expect(try JSONRPCCodec.decode(JSONRPCCodec.encode(message)) == message)
        }
        let notification = try JSONRPCCodec.encode(messages[0])
        let body = try #require(JSONSerialization.jsonObject(with: notification.dropFirst(4)) as? [String: Any])
        #expect(body["id"] == nil)
    }

    @Test("Reject invalid RPC envelopes on read and write, including non-UTF8 payloads")
    func invalidRPC() throws {
        let invalid = [
            #"{"jsonrpc":"1.0","method":"act"}"#,
            #"{"jsonrpc":"2.0","method":"act","id":true}"#,
            #"{"jsonrpc":"2.0","method":"act","params":null}"#,
            #"{"jsonrpc":"2.0","method":"act","id":1,"result":true}"#,
            #"{"jsonrpc":"2.0","id":1,"result":null,"error":{"code":1,"message":"bad"}}"#,
            #"{"jsonrpc":"2.0","id":1,"error":{"code":"1","message":"bad"}}"#,
            #"{"jsonrpc":"2.0","result":null}"#,
            #"{"jsonrpc":"2.0","id":null}"#, "[]", "[[]]", "{",
            #"[{"jsonrpc":"2.0","method":"act"},{"jsonrpc":"2.0","id":2,"result":42}]"#,
        ]
        for raw in invalid {
            #expect(throws: (any Error).self) { try JSONRPCCodec.decode(prefixed(Data(raw.utf8))) }
        }
        let deeplyNested = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
        let raw = #"{"jsonrpc":"2.0","method":"act","params":\#(deeplyNested)}"#
        #expect(throws: (any Error).self) { try JSONRPCCodec.decode(prefixed(Data(raw.utf8))) }
        let utf16 = try #require(#"{"jsonrpc":"2.0","method":"act"}"#.data(using: .utf16LittleEndian))
        #expect(throws: (any Error).self) { try JSONRPCCodec.decode(prefixed(utf16)) }
        #expect(throws: (any Error).self) { try JSONRPCCodec.encode(.request(method: "act", params: .bool(true))) }
        #expect(throws: (any Error).self) { try JSONRPCCodec.encode(.batch([])) }
        #expect(throws: (any Error).self) {
            try JSONRPCCodec.encode(.batch([.request(method: "act"), .result(id: .integer(1), value: .null)]))
        }
    }

    @Test("Control length limits are checked at the prefix, before waiting for a payload")
    func controlLimits() throws {
        #expect(try JSONRPCCodec.payloadLength(from: Data([1, 0, 0, 0])) == 16 * 1_024 * 1_024)
        for var bytes in [Data([1, 0, 0, 1]), Data(repeating: 255, count: 4)] {
            #expect(throws: WireCodecError.payloadTooLarge) { try JSONRPCCodec.decodeNext(from: &bytes) }
            #expect(bytes.count == 4)
        }
        #expect(throws: WireCodecError.invalidLength) { try JSONRPCCodec.decode(Data(repeating: 0, count: 4)) }
        let tooLarge = String(repeating: "x", count: 16 * 1_024 * 1_024)
        #expect(throws: WireCodecError.payloadTooLarge) {
            try JSONRPCCodec.encode(.result(id: .integer(1), value: .string(tooLarge)))
        }
    }

    @Test("Partial and concatenated frames retain exact buffer boundaries, including nonzero Data indices")
    func streamReads() throws {
        let request = JSONRPCMessage.request(id: .string("r2"), method: "act")
        let control = try JSONRPCCodec.encode(request)
        let media = MediaFrame(header: try header(), payload: Data([1, 2, 3]))
        let bytes = try MediaFrameCodec.encode(media)
        var controlBuffer = Data([0]).dropFirst()
        for byte in control.dropLast() {
            controlBuffer.append(byte)
            #expect(try JSONRPCCodec.decodeNext(from: &controlBuffer) == nil)
        }
        #expect(throws: WireCodecError.incompleteFrame) { try JSONRPCCodec.decode(controlBuffer) }
        controlBuffer.append(control.suffix(1))
        controlBuffer.append(control)
        #expect(throws: WireCodecError.trailingBytes) { try JSONRPCCodec.decode(controlBuffer) }
        #expect(try JSONRPCCodec.decodeNext(from: &controlBuffer) == request)
        #expect(try JSONRPCCodec.decodeNext(from: &controlBuffer) == request)
        #expect(controlBuffer.isEmpty)

        var mediaBuffer = Data()
        for byte in bytes.dropLast() {
            mediaBuffer.append(byte)
            #expect(try MediaFrameCodec.decodeNext(from: &mediaBuffer) == nil)
        }
        #expect(throws: WireCodecError.incompleteFrame) { try MediaFrameCodec.decode(mediaBuffer) }
        mediaBuffer.append(bytes.suffix(1))
        mediaBuffer.append(bytes)
        #expect(throws: WireCodecError.trailingBytes) { try MediaFrameCodec.decode(mediaBuffer) }
        #expect(try MediaFrameCodec.decodeNext(from: &mediaBuffer) == media)
        #expect(try MediaFrameCodec.decodeNext(from: &mediaBuffer) == media)
        #expect(mediaBuffer.isEmpty)
    }

    @Test("FBM1 is an ASCII FourCC followed by versioned fields and little-endian integers")
    func mediaGoldenBytes() throws {
        let expected = Data([
            0x46, 0x42, 0x4D, 0x31, 1, 3, 2, 3,
            0x0b, 0xbd, 0xaa, 0x80, 0x46, 0xd8, 0x30, 0xa4,
            8, 7, 6, 5, 4, 3, 2, 1,
            16, 15, 14, 13, 12, 11, 10, 9,
            24, 23, 22, 21, 20, 19, 18, 17,
            0xa0, 5, 0x84, 3, 3, 0, 0, 0,
        ])
        let original = try header()
        #expect(MediaFrameHeader.magic == 0x46424D31)
        #expect(MediaFrameHeader.sessionHash("hello") == 0xa430d84680aabd0b)
        #expect(original.encoded().count == 48)
        #expect(original.encoded() == expected)
        #expect(try MediaFrameHeader.decode(expected) == original)
        for (index, kind) in [CaptureKind.continuousVideo, .sampledPreview, .settledStill].enumerated() {
            var bytes = expected
            bytes[5] = UInt8(index + 1)
            bytes[6] = UInt8(index + 1)
            let decoded = try MediaFrameHeader.decode(bytes)
            #expect(decoded.captureKind == kind)
            #expect(decoded.codec == [MediaCodec.png, .jpeg, .h264AnnexB][index])
            #expect(decoded.encoded() == bytes)
        }
    }

    @Test("Invalid media headers and mismatched payloads fail before dispatch")
    func mediaValidation() throws {
        let original = try header()
        let data = original.encoded()
        #expect(throws: (any Error).self) { try MediaFrameHeader.decode(data.dropLast()) }
        #expect(throws: (any Error).self) { try MediaFrameHeader.decode(data + Data([0])) }
        for offset in [0, 4, 5, 6, 7, 40, 42] {
            var bytes = data
            bytes[offset] = 0xff
            if offset >= 40 {
                bytes[offset] = 0
                bytes[offset + 1] = 0
            }
            #expect(throws: WireCodecError.invalidMediaHeader) { try MediaFrameHeader.decode(bytes) }
        }
        var oversize = data
        oversize[47] = 2
        #expect(throws: WireCodecError.payloadTooLarge) { try MediaFrameCodec.decodeNext(from: &oversize) }
        #expect(throws: WireCodecError.payloadTooLarge) { try header(length: 32 * 1_024 * 1_024 + 1) }
        let maximum = try header(length: 32 * 1_024 * 1_024)
        #expect(try MediaFrameHeader.decode(maximum.encoded()) == maximum)
        #expect(throws: WireCodecError.invalidLength) {
            try MediaFrameCodec.encode(MediaFrame(header: original, payload: Data([1, 2])))
        }
    }

    private func header(length: UInt32 = 3) throws -> MediaFrameHeader {
        try MediaFrameHeader(
            codec: .h264AnnexB, captureKind: .sampledPreview, flags: [.keyframe, .settled],
            sessionHash: MediaFrameHeader.sessionHash("hello"), generation: 0x0102030405060708,
            seq: 0x090a0b0c0d0e0f10, ptsNs: 0x1112131415161718, width: 1440, height: 900, payloadLen: length
        )
    }

    private func prefixed(_ body: Data) -> Data {
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }
}

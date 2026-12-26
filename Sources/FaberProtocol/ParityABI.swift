import FaberRust
import Foundation

/// Thin Swift wrapper over the single coarse `faber_parity_eval_v1` C-ABI entrypoint in `core/ffi`.
package enum ParityABI {
    private static func emptyInput(op: UInt8) -> FaberParityEvalInput {
        FaberParityEvalInput(
            op: op, a0: 0, a1: 0, a2: 0,
            b0: false, b1: false, b2: false, b3: false, b4: false, b5: false,
            u0: 0, u1: 0,
            i0: 0, i1: 0, i2: 0, i3: 0, i4: 0, i5: 0,
            size0: 0, size1: 0, size2: 0,
            f0: 0, f1: 0, f2: 0,
            ptr0: nil, ptr1: nil, boxes: nil
        )
    }

    package static func frame(_ ok: Bool, _ board: Bool, _ revision: Bool, _ bytes: Bool, _ digest: Bool) -> Bool {
        var input = emptyInput(op: 0)
        input.b0 = ok; input.b1 = board; input.b2 = revision; input.b3 = bytes; input.b4 = digest
        return faber_parity_eval_v1(input).flag
    }

    package static func capacity(_ count: UInt64, _ verify: Bool, _ duplicate: Bool, _ unavailable: Bool, _ equal: Bool) -> UInt8 {
        var input = emptyInput(op: 1)
        input.u0 = count; input.b0 = verify; input.b1 = duplicate; input.b2 = unavailable; input.b3 = equal
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func route(_ action: UInt8, _ exists: Bool, _ closing: Bool, _ busy: Bool) -> UInt8 {
        var input = emptyInput(op: 2)
        input.a0 = action; input.b0 = exists; input.b1 = closing; input.b2 = busy
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func publish(_ close: Bool, _ failed: Bool, _ settings: Bool, _ columns: Bool) -> UInt8 {
        var input = emptyInput(op: 3)
        input.b0 = close; input.b1 = failed; input.b2 = settings; input.b3 = columns
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func intent(_ action: UInt8, _ attached: Bool, _ saved: Bool, _ working: Bool, _ same: Bool, _ permitted: Bool) -> UInt8 {
        var input = emptyInput(op: 4)
        input.a0 = action; input.b0 = attached; input.b1 = saved; input.b2 = working; input.b3 = same; input.b4 = permitted
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func fence(_ current: Bool, _ same: Bool, _ good: Bool, _ ready: Bool) -> Bool {
        var input = emptyInput(op: 5)
        input.b0 = current; input.b1 = same; input.b2 = good; input.b3 = ready
        return faber_parity_eval_v1(input).flag
    }

    package struct SessionState: Equatable, Sendable {
        package var generation: UInt64 = 0
        package var working: Bool = false
        package var polling: Bool = false
        package var capturing: Bool = false
        package var owned: Bool = false
        package init() {}
    }

    package static func session(_ state: SessionState, _ event: UInt8, _ generation: UInt64) -> SessionState {
        var input = emptyInput(op: 6)
        input.u0 = state.generation; input.u1 = generation; input.a0 = event
        input.b0 = state.working; input.b1 = state.polling; input.b2 = state.capturing; input.b3 = state.owned
        let res = faber_parity_eval_v1(input)
        var out = SessionState()
        out.generation = res.u0
        out.working = res.b0
        out.polling = res.b1
        out.capturing = res.b2
        out.owned = res.b3
        return out
    }

    package struct BoardState: Equatable, Sendable {
        package var started: UInt8 = 0
        package var closing: Bool = false
        package var busy: Bool = false
        package init() {}
    }

    package static func board(_ state: BoardState, _ event: UInt8, _ mask: UInt8) -> BoardState {
        var input = emptyInput(op: 7)
        input.a0 = state.started; input.a1 = event; input.a2 = mask
        input.b0 = state.closing; input.b1 = state.busy
        let res = faber_parity_eval_v1(input)
        var out = BoardState()
        out.started = res.a0
        out.closing = res.b0
        out.busy = res.b1
        return out
    }

    package static func effect(_ event: UInt8, _ a: Bool, _ b: Bool, _ c: Bool, _ d: Bool, _ e: Bool) -> UInt8 {
        var input = emptyInput(op: 8)
        input.a0 = event; input.b0 = a; input.b1 = b; input.b2 = c; input.b3 = d; input.b4 = e
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func field(_ op: UInt8, _ key: UInt8) -> UInt8 {
        var input = emptyInput(op: 9)
        input.a0 = op; input.a1 = key
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func navigation(_ navigate: Bool, _ address: Bool, _ column: Bool, _ changes: Bool) -> UInt8 {
        var input = emptyInput(op: 10)
        input.b0 = navigate; input.b1 = address; input.b2 = column; input.b3 = changes
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func address(_ bytes: Int, _ clean: Bool, _ scheme: Bool, _ host: Bool, _ anonymous: Bool, _ valid: Bool) -> Bool {
        var input = emptyInput(op: 11)
        input.size0 = bytes; input.b0 = clean; input.b1 = scheme; input.b2 = host; input.b3 = anonymous; input.b4 = valid
        return faber_parity_eval_v1(input).flag
    }

    package static func bounds() -> (minWidth: Int64, maxWidth: Int64, minHeight: Int64, maxHeight: Int64) {
        let res = faber_parity_eval_v1(emptyInput(op: 12))
        return (res.i0, res.i1, res.i2, res.i3)
    }

    package static func viewport(_ hasWidth: Bool, _ hasHeight: Bool, _ width: Int64, _ height: Int64) -> Bool {
        var input = emptyInput(op: 13)
        input.b0 = hasWidth; input.b1 = hasHeight; input.i0 = width; input.i1 = height
        return faber_parity_eval_v1(input).flag
    }

    package static func theme(_ index: Int) -> UnsafePointer<CChar>? {
        var input = emptyInput(op: 14)
        input.size0 = index
        return faber_parity_eval_v1(input).cstr
    }

    package static func locale(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer { ptr in
            var input = emptyInput(op: 15)
            input.ptr0 = ptr.baseAddress
            input.size0 = ptr.count
            return faber_parity_eval_v1(input).flag
        }
    }

    package static func note(_ size: Int, _ blank: Bool, _ nul: Bool) -> Bool {
        var input = emptyInput(op: 16)
        input.size0 = size; input.b0 = blank; input.b1 = nul
        return faber_parity_eval_v1(input).flag
    }

    package static func position(_ x: Double, _ y: Double, _ scroll: Double) -> Bool {
        var input = emptyInput(op: 17)
        input.f0 = x; input.f1 = y; input.f2 = scroll
        return faber_parity_eval_v1(input).flag
    }

    package static func available(_ columns: Int, _ browsers: Int, _ frames: Int, _ issues: Bool, _ warnings: Bool) -> Bool {
        var input = emptyInput(op: 18)
        input.size0 = columns; input.size1 = browsers; input.size2 = frames; input.b0 = issues; input.b1 = warnings
        return faber_parity_eval_v1(input).flag
    }

    package static func mark(_ prior: Bool, _ same: Bool, _ current: Bool, _ frame: Bool, _ source: Bool, _ notes: Int) -> UInt8 {
        var input = emptyInput(op: 19)
        input.b0 = prior; input.b1 = same; input.b2 = current; input.b3 = frame; input.b4 = source; input.size0 = notes
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func peer(_ origin: Bool, _ unique: Bool, _ same: Bool, _ matches: Int) -> UInt8 {
        var input = emptyInput(op: 20)
        input.b0 = origin; input.b1 = unique; input.b2 = same; input.size0 = matches
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func budget(_ bytes: Int, _ maximum: Int) -> Bool {
        var input = emptyInput(op: 21)
        input.size0 = bytes; input.size1 = maximum
        return faber_parity_eval_v1(input).flag
    }

    package static func sample(
        width: Int64, height: Int64, expectedWidth: Int64, expectedHeight: Int64,
        pngWidth: Int64, pngHeight: Int64, scroll: Double,
        version: Bool, address: Bool, budget: Bool, verify: Bool
    ) -> Bool {
        var input = emptyInput(op: 22)
        input.i0 = width; input.i1 = height
        input.i2 = expectedWidth; input.i3 = expectedHeight
        input.i4 = pngWidth; input.i5 = pngHeight
        input.f0 = scroll
        input.b0 = version; input.b1 = address; input.b2 = budget; input.b3 = verify
        return faber_parity_eval_v1(input).flag
    }

    package static func hit(_ boxes: [FaberParityBox], _ x: Double, _ y: Double, _ width: Int64, _ height: Int64) -> Int {
        boxes.withUnsafeBufferPointer { ptr in
            var input = emptyInput(op: 23)
            input.boxes = ptr.baseAddress
            input.size0 = ptr.count
            input.f0 = x; input.f1 = y; input.i0 = width; input.i1 = height
            return faber_parity_eval_v1(input).size0
        }
    }

    package static func control(_ tag: [UInt8]) -> Bool {
        tag.withUnsafeBufferPointer { ptr in
            var input = emptyInput(op: 24)
            input.ptr0 = ptr.baseAddress
            input.size0 = ptr.count
            return faber_parity_eval_v1(input).flag
        }
    }

    package static func css(_ bytes: [UInt8], _ sizes: [Int]) -> Bool {
        bytes.withUnsafeBufferPointer { bytePtr in
            sizes.withUnsafeBufferPointer { sizePtr in
                var input = emptyInput(op: 25)
                input.ptr0 = bytePtr.baseAddress
                input.size0 = bytePtr.count
                input.ptr1 = sizePtr.baseAddress
                input.size1 = sizePtr.count
                return faber_parity_eval_v1(input).flag
            }
        }
    }

    package static func lane(_ op: UInt8) -> UInt8 {
        var input = emptyInput(op: 26)
        input.a0 = op
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func lifecycle(_ image: Bool, _ capture: Bool) -> UInt8 {
        var input = emptyInput(op: 27)
        input.b0 = image; input.b1 = capture
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func resize(_ url: Bool, _ verify: Bool, _ same: Bool) -> Bool {
        var input = emptyInput(op: 28)
        input.b0 = url; input.b1 = verify; input.b2 = same
        return faber_parity_eval_v1(input).flag
    }

    package static func frameSource(_ browser: Bool, _ known: Bool, _ revision: Bool, _ bytes: Bool, _ digest: Bool) -> UInt8 {
        var input = emptyInput(op: 29)
        input.b0 = browser; input.b1 = known; input.b2 = revision; input.b3 = bytes; input.b4 = digest
        return UInt8(truncatingIfNeeded: faber_parity_eval_v1(input).code)
    }

    package static func dimension(_ height: Bool, _ requested: Int) -> Int {
        var input = emptyInput(op: 30)
        input.b0 = height; input.size0 = requested
        return faber_parity_eval_v1(input).size0
    }
}

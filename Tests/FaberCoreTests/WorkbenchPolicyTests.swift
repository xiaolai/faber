import FaberCore
import FaberProtocol
import Testing

@Suite("Workbench decision parity")
struct WorkbenchPolicyTests {
    @Test func compareAdmissionBeforeCapacity() {
        #expect(WorkbenchPolicy.inlineColumns == 3)
        for count in [0, 2, 3, 4] {
            for cross in [false, true] {
                #expect(WorkbenchPolicy.admission(count: count, duplicate: true,
                                                   sameClass: true, crossClass: cross) == .reject)
                let decision = WorkbenchPolicy.admission(count: count, duplicate: false,
                                                          sameClass: false, crossClass: cross)
                let expected: WorkbenchPolicy.Admission = !cross ? .reject : count < 3 ? .append : .overflow
                #expect(decision == expected)
            }
        }
    }

    @Test func postureScopeAndClamping() {
        #expect(WorkbenchPolicy.fullPostureCount == FaberPosture.allCases.count)
        for platform in FaberPlatform.allCases {
            let capable = platform == .android || platform == .harmony
            for count in [0, 1, 5, 6, 7] {
                let scope = WorkbenchPolicy.scope(platform: platform, declared: count)
                let expected: WorkbenchPolicy.Scope = !capable || count == 0 ? .hidden : count == 6 ? .broadcast : .focused
                #expect(scope == expected)
                for selected in FaberPosture.allCases {
                    let value = WorkbenchPolicy.broadcast(scope: scope, selected: selected, current: .folded)
                    let wanted: FaberPosture? = scope == .broadcast ? (selected == .desktop ? .folded : selected) : nil
                    #expect(value == wanted)
                }
            }
        }
        #expect(WorkbenchPolicy.broadcast(scope: .broadcast, selected: .desktop, current: nil) == .phone)
    }
}

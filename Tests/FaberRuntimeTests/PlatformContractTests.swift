import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Testing

struct PlatformContractTests {
    @Test func protocolVocabularyCoversRuntimeAndRegistry() {
        #expect(Set(FaberPlatform.allCases.map(\.rawValue)) == Set(LivePlatform.allCases.map(\.rawValue)))
        #expect(Set(FaberPosture.allCases.map(\.rawValue)) == Set(DevicePosture.allCases.map(\.rawValue)))
        #expect(Set(FaberPlatform.allCases.map(\.specPlatformID)) == Set(PlatformID.allCases))
        for platform in FaberPlatform.allCases {
            #expect(platform.specPlatformID == LivePlatform(rawValue: platform.rawValue)?.specPlatformID)
        }
    }
}

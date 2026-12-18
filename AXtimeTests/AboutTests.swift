// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

@MainActor
struct AboutTests {
    @Test func namesTheVersionAndBuild() {
        #expect(AboutView.version(["CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "7"]) == "1.2.0 (7)")
        #expect(AboutView.version(["CFBundleShortVersionString": "1.2.0"]) == "1.2.0")
    }

    /// App Store uploads are refused when the file is missing, or doesn't name an API that needs
    /// a reason (the app keeps its settings in UserDefaults).
    @Test func theAppCarriesItsPrivacyFile() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        #expect(info["NSPrivacyTracking"] as? Bool == false)
        let apis = try #require(info["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        #expect(apis.compactMap { $0["NSPrivacyAccessedAPIType"] as? String } == ["NSPrivacyAccessedAPICategoryUserDefaults"])
        #expect(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool == false)
    }
}

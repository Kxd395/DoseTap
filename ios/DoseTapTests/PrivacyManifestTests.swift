import Foundation
import XCTest

/// Exercise the host app's copied resource so missing target membership also fails.
final class PrivacyManifestTests: XCTestCase {
    func testPhoneDeclaresRequiredReasonsForPreferencesAndFileMetadata() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let manifest = try XCTUnwrap(object as? [String: Any])
        let declarations = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        func check(_ category: String, _ reasons: Set<String>) throws {
            let matches = declarations.filter { $0["NSPrivacyAccessedAPIType"] as? String == category }
            XCTAssertEqual(matches.count, 1, category)
            let recorded = try XCTUnwrap(matches.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], category)
            XCTAssertEqual(Set(recorded), reasons, category)
        }
        try check("NSPrivacyAccessedAPICategoryUserDefaults", ["CA92.1"])
        // App-container diagnostic retention and database sidecars, plus user-chosen import metadata.
        try check("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1", "3B52.1"])
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
    }
}

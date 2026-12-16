import XCTest

final class RunnerTests: XCTestCase {
  func testAlertSoundAndPrivacyManifestAreBundled() {
    XCTAssertNotNil(Bundle.main.url(forResource: "FalconAlert", withExtension: "wav"))
    XCTAssertNotNil(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
  }
}

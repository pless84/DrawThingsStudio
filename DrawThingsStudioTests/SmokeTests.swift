import XCTest
@testable import DrawThingsStudio

final class SmokeTests: XCTestCase {
    func testHostAppLoads() {
        XCTAssertNotNil(AppSettings.shared as AnyObject)
    }
}

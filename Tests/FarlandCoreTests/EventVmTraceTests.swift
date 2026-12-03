import XCTest
@testable import FarlandCore

final class EventVmTraceTests: XCTestCase {
    func testTraceSinkIsOptIn() {
        XCTAssertNil(EventVm.traceSink)
    }
}

import XCTest
@testable import Powderlog

final class SmokeTests: XCTestCase {
    func testCoreLinked() { XCTAssertGreaterThan(Geo.distance(Coord(lat: 0, lon: 0), Coord(lat: 0, lon: 1)), 100_000) }
}

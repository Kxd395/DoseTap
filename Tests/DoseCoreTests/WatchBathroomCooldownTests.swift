import XCTest
@testable import DoseCore

final class WatchBathroomCooldownTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_798_063_200)

    func testLocalVsSnapshotLastTimeAndExact30sBoundary() {
        let localLast = base.addingTimeInterval(-10)
        let snapshotLast = base.addingTimeInterval(-25)

        // Uses latest (localLast)
        let next = WatchBathroomCooldown.nextAllowed(
            localLast: localLast,
            snapshotLast: snapshotLast,
            cooldownSeconds: 30
        )
        XCTAssertEqual(next, localLast.addingTimeInterval(30))

        // At 29.5s elapsed -> 1s remaining
        XCTAssertEqual(
            WatchBathroomCooldown.remainingSeconds(
                localLast: localLast,
                snapshotLast: snapshotLast,
                cooldownSeconds: 30,
                now: localLast.addingTimeInterval(29.5)
            ),
            1
        )

        // At exact 30.0s -> 0s remaining
        XCTAssertEqual(
            WatchBathroomCooldown.remainingSeconds(
                localLast: localLast,
                snapshotLast: snapshotLast,
                cooldownSeconds: 30,
                now: localLast.addingTimeInterval(30.0)
            ),
            0
        )
    }

    func testZeroCooldownAlwaysReturnsZero() {
        XCTAssertNil(
            WatchBathroomCooldown.nextAllowed(
                localLast: base,
                snapshotLast: base,
                cooldownSeconds: 0
            )
        )
        XCTAssertEqual(
            WatchBathroomCooldown.remainingSeconds(
                localLast: base,
                snapshotLast: base,
                cooldownSeconds: 0,
                now: base
            ),
            0
        )
    }
}

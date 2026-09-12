import XCTest
@testable import DesktopPet

final class CharacterRecoveryTests: XCTestCase {
    func testHandshakeTimeoutAllowsOneAutomaticReplacementThenFallsBack() {
        var recovery = CharacterRecoveryStateMachine(startedAt: 100)
        XCTAssertEqual(recovery.phase, .awaitingHandshake)
        XCTAssertEqual(recovery.deadline, 120)

        XCTAssertEqual(recovery.tick(at: 119.9), [])
        XCTAssertEqual(recovery.tick(at: 120), [.replaceWebProcess])
        XCTAssertEqual(recovery.phase, .awaitingHandshake)
        XCTAssertEqual(recovery.deadline, 140)
        XCTAssertEqual(recovery.tick(at: 140), [.enterFallback])
        XCTAssertEqual(recovery.phase, .fallback)
    }

    func testStableReadyResetsReplacementBudgetAfterThirtySeconds() {
        var recovery = CharacterRecoveryStateMachine(startedAt: 0)
        XCTAssertEqual(recovery.tick(at: 20), [.replaceWebProcess])
        recovery.receivedReady(at: 21)
        XCTAssertEqual(recovery.deadline, 41)
        recovery.snapshotSynchronized(at: 22)
        XCTAssertEqual(recovery.phase, .ready)
        XCTAssertEqual(recovery.deadline, 52)

        XCTAssertEqual(recovery.tick(at: 51.9), [])
        XCTAssertEqual(recovery.tick(at: 52), [.resetReplacementBudget])
        XCTAssertEqual(recovery.webProcessTerminated(at: 53), [.replaceWebProcess])
        XCTAssertEqual(recovery.phase, .awaitingHandshake)
    }

    func testContextRestoreHasTenSecondDeadlineAndResendsSnapshotOnce() {
        var recovery = CharacterRecoveryStateMachine(startedAt: 0)
        recovery.receivedReady(at: 1)
        recovery.snapshotSynchronized(at: 2)

        recovery.contextLost(at: 10)
        XCTAssertEqual(recovery.phase, .restoringContext)
        XCTAssertEqual(recovery.deadline, 20)
        XCTAssertEqual(recovery.contextRestored(at: 11), [.resyncSnapshot])
        XCTAssertEqual(recovery.deadline, 31)
        XCTAssertEqual(recovery.contextRestored(at: 12), [])
        recovery.snapshotSynchronized(at: 13)
        XCTAssertEqual(recovery.phase, .ready)

        recovery.contextLost(at: 20)
        XCTAssertEqual(recovery.tick(at: 30), [.replaceWebProcess])
    }

    func testFirstBridgeRejectionResyncsAndSecondFallsBack() {
        var recovery = CharacterRecoveryStateMachine(startedAt: 0)
        recovery.receivedReady(at: 1)
        recovery.snapshotSynchronized(at: 2)

        XCTAssertEqual(recovery.bridgeRejected(at: 3), [.resyncSnapshot])
        XCTAssertEqual(recovery.bridgeRejected(at: 4), [.enterFallback])
        XCTAssertEqual(recovery.phase, .fallback)
    }

    func testExplicitRetryAdvancesEpochAndResetsAllBudgets() {
        var recovery = CharacterRecoveryStateMachine(startedAt: 0)
        let initialEpoch = recovery.epoch
        XCTAssertEqual(recovery.tick(at: 20), [.replaceWebProcess])
        XCTAssertEqual(recovery.tick(at: 40), [.enterFallback])

        XCTAssertEqual(recovery.retry(at: 100), [.reloadPage])
        XCTAssertEqual(recovery.epoch, initialEpoch + 2)
        XCTAssertEqual(recovery.phase, .awaitingHandshake)
        XCTAssertEqual(recovery.deadline, 120)
        XCTAssertEqual(recovery.tick(at: 120), [.replaceWebProcess])
    }

    func testNavigationPolicyAllowsOnlyExactMainFrameProductionPage() {
        let directory = URL(fileURLWithPath: "/bundle/Resources/Character", isDirectory: true)
        let page = directory.appendingPathComponent("production.html")
        let policy = CharacterPagePolicy(pageURL: page, readAccessURL: directory)

        XCTAssertTrue(policy.allowsNavigation(to: page, targetFrameIsMain: true))
        XCTAssertFalse(policy.allowsNavigation(to: page, targetFrameIsMain: false))
        XCTAssertFalse(policy.allowsNavigation(to: nil, targetFrameIsMain: true))
        XCTAssertFalse(
            policy.allowsNavigation(
                to: directory.appendingPathComponent("other.html"),
                targetFrameIsMain: true
            )
        )
        XCTAssertFalse(
            policy.allowsNavigation(
                to: URL(string: "https://example.com")!,
                targetFrameIsMain: true
            )
        )
        XCTAssertFalse(
            policy.allowsNavigation(
                to: directory.deletingLastPathComponent().appendingPathComponent("production.html"),
                targetFrameIsMain: true
            )
        )
    }

    func testTopLevelNavigationAuthorizationIsSingleUse() {
        var authorization = CharacterTopLevelNavigationAuthorization()

        XCTAssertFalse(authorization.consume(isExpectedPage: true))
        authorization.prepare()
        XCTAssertFalse(authorization.consume(isExpectedPage: false))
        XCTAssertFalse(authorization.consume(isExpectedPage: true))
        authorization.prepare()
        XCTAssertTrue(authorization.consume(isExpectedPage: true))
        XCTAssertFalse(authorization.consume(isExpectedPage: true))
    }
}

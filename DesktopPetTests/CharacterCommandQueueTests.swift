import XCTest
@testable import DesktopPet

final class CharacterCommandQueueTests: XCTestCase {
    func testPreReadyUpdatesCompactAndEventsAreDiscarded() throws {
        var queue = CharacterCommandQueue()
        let first = snapshot(revision: 1)
        let latest = snapshot(revision: 2)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.25, y: 0.75))

        queue.replaceSnapshot(first)
        queue.replaceSnapshot(latest)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 1))
        XCTAssertNil(queue.nextCommand())

        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: true))
        XCTAssertFalse(queue.isUsable)
        queue.commandCompleted(succeeded: true)
        XCTAssertTrue(queue.isUsable)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testReadyQueueRetainsOnlyLatestValuesAndOnePendingEvent() throws {
        var queue = CharacterCommandQueue()
        let first = snapshot(revision: 1)
        let latest = snapshot(revision: 3)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.6, y: 0.4))

        queue.replaceSnapshot(first)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(first, initial: true))
        queue.replaceSnapshot(latest)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 4))
        queue.enqueue(event(sequence: 5))
        queue.commandCompleted(succeeded: true)

        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 5)))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testRetainedPointerIsRequeuedAfterANewRuntimeSnapshot() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 11)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.3, y: 0.7))
        queue.replaceSnapshot(current)
        queue.replacePointer(pointer)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)

        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
    }

    func testEventsLeadPointersButCannotStarveThem() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 12)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.4, y: 0.6))
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 20))

        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 20)))
        queue.enqueue(event(sequence: 21))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 21)))
    }

    func testRevisionOnlySnapshotChangeRetainsSameEpochEvent() {
        var queue = readyQueue(snapshot(revision: 30, contextEpoch: 7))
        let retained = event(sequence: 31, contextEpoch: 7)

        queue.enqueue(retained)
        queue.replaceSnapshot(snapshot(revision: 32, contextEpoch: 7))

        XCTAssertEqual(
            queue.nextCommand(),
            .snapshot(snapshot(revision: 32, contextEpoch: 7), initial: false)
        )
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(retained))
    }

    func testEpochChangeDiscardsPendingEventAndRejectsMismatchedEnqueue() {
        var queue = readyQueue(snapshot(revision: 30, contextEpoch: 7))
        queue.enqueue(event(sequence: 31, contextEpoch: 7))

        queue.replaceSnapshot(snapshot(revision: 32, contextEpoch: 8))

        XCTAssertEqual(
            queue.nextCommand(),
            .snapshot(snapshot(revision: 32, contextEpoch: 8), initial: false)
        )
        queue.commandCompleted(succeeded: true)
        queue.enqueue(event(sequence: 33, contextEpoch: 7))
        XCTAssertNil(queue.nextCommand())
    }

    func testPendingEventUsesFixedKindPriorityAndNewerWinsTies() {
        var queue = readyQueue(snapshot(revision: 40))

        let failure = event(sequence: 41, kind: .turnFailed)
        queue.enqueue(failure)
        queue.enqueue(event(sequence: 42, kind: .requestArrived))
        XCTAssertEqual(queue.nextCommand(), .event(failure))
        queue.commandCompleted(succeeded: true)

        let first = event(sequence: 43, kind: .turnCompleted)
        let newer = event(sequence: 44, kind: .turnCompleted)
        queue.enqueue(first)
        queue.enqueue(newer)
        XCTAssertEqual(queue.nextCommand(), .event(newer))
        queue.commandCompleted(succeeded: true)

        let interruption = event(sequence: 49, kind: .turnInterrupted)
        for candidate in [
            event(sequence: 45, kind: .turnCompleted),
            event(sequence: 46, kind: .exceptionalSuccess),
            event(sequence: 47, kind: .requestArrived),
            event(sequence: 48, kind: .turnFailed),
            interruption,
        ] {
            queue.enqueue(candidate)
        }
        XCTAssertEqual(queue.nextCommand(), .event(interruption))
    }

    func testSnapshotResyncAndContextRestoreAreExplicitAndDisposeIsIdempotent() {
        var queue = readyQueue(snapshot(revision: 8))

        queue.requestSnapshotResync()
        queue.requestSnapshotResync()
        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot(revision: 8), initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())

        queue.dispose()
        queue.dispose()
        queue.replaceSnapshot(snapshot(revision: 9))
        queue.enqueue(event(sequence: 10))
        XCTAssertTrue(queue.isDisposed)
        XCTAssertNil(queue.nextCommand())
    }

    private func readyQueue(_ snapshot: CharacterSnapshot) -> CharacterCommandQueue {
        var queue = CharacterCommandQueue()
        queue.replaceSnapshot(snapshot)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot, initial: true))
        queue.commandCompleted(succeeded: true)
        return queue
    }

    private func snapshot(
        revision: UInt64,
        contextEpoch: UInt64 = 1
    ) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            contextEpoch: contextEpoch,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium
        )
    }

    private func event(
        sequence: UInt64,
        contextEpoch: UInt64 = 1,
        kind: CharacterEventKind = .turnCompleted
    ) -> CharacterEvent {
        CharacterEvent(
            sequence: sequence,
            contextEpoch: contextEpoch,
            kind: kind
        )
    }
}

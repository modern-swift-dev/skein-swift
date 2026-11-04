import Foundation
import Skein
import XCTest

final class SharedCreationResultTests: XCTestCase {
    private struct CreationFailure: Error, Equatable {}

    func testEveryWaiterReceivesTheCompletedValue() async throws {
        let shared = SharedCreationResult<Int>()
        let waiters = (0 ..< 32).map { _ in
            Task { try await shared.value().get() }
        }
        await Task.yield()

        shared.complete(with: .success(42))

        for waiter in waiters {
            let value = try await waiter.value
            XCTAssertEqual(value, 42)
        }
    }

    func testWaitersReceiveTheCreationFailureAsAResult() async throws {
        let shared = SharedCreationResult<Int>()
        let waiter = Task { try await shared.value() }
        await Task.yield()

        shared.complete(with: .failure(CreationFailure()))

        let result = try await waiter.value
        XCTAssertThrowsError(try result.get()) { error in
            XCTAssertEqual(error as? CreationFailure, CreationFailure())
        }
    }

    func testResultCompletedBeforeWaitingIsReturnedImmediately() async throws {
        let shared = SharedCreationResult<Int>()
        shared.complete(with: .success(7))

        let value = try await shared.value().get()

        XCTAssertEqual(value, 7)
    }

    func testCancelledWaiterStopsWaitingWhileTheCreationIsPending() async throws {
        let shared = SharedCreationResult<Int>()
        let parked = expectation(description: "waiter started")
        let waiter = Task {
            parked.fulfill()
            return try await shared.value()
        }
        await fulfillment(of: [parked], timeout: 2)

        waiter.cancel()

        do {
            _ = try await waiter.value
            XCTFail("Expected the cancelled waiter to throw")
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)")
        }
        // The creation was never completed, so returning at all proves the waiter did not wait for it.
        shared.complete(with: .success(1))
    }

    func testAlreadyCancelledCallerThrowsEvenWhenTheResultIsAvailable() async throws {
        let shared = SharedCreationResult<Int>()
        shared.complete(with: .success(3))
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await shared.value()
        }

        do {
            _ = try await waiter.value
            XCTFail("Expected the cancelled caller to throw")
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)")
        }
    }

    func testRacingCancellationAndCompletionResumeEveryWaiterExactlyOnce() async throws {
        for _ in 0 ..< 20 {
            let shared = SharedCreationResult<Int>()
            let waiters = (0 ..< 64).map { _ in
                Task { try await shared.value() }
            }
            for (index, waiter) in waiters.enumerated() where index.isMultiple(of: 2) {
                waiter.cancel()
            }
            shared.complete(with: .success(5))

            for (index, waiter) in waiters.enumerated() {
                do {
                    let value = try await waiter.value.get()
                    XCTAssertEqual(value, 5)
                } catch is CancellationError {
                    XCTAssertTrue(index.isMultiple(of: 2), "Only cancelled waiters may throw CancellationError")
                }
            }
        }
    }
}

import Foundation
import XCTest
@testable import CloudCodeCore

final class LocalTaskEntryTests: XCTestCase {
    @MainActor
    func testColdStartDoesNotSubmitToUnreadyRuntime() {
        let runtime = EntryRuntime()
        runtime.taskEntryReady = false
        XCTAssertThrowsError(try LocalTaskEntry.submit("inspect a file", to: runtime))
        XCTAssertTrue(runtime.requests.isEmpty)
    }

    @MainActor
    func testBusyOrChangingConfigurationNeverSteersExistingTask() {
        let runtime = EntryRuntime()
        runtime.taskEntryBusy = true
        XCTAssertThrowsError(try LocalTaskEntry.submit("new task", to: runtime))
        runtime.taskEntryBusy = false
        runtime.taskEntryConfigurationBusy = true
        XCTAssertThrowsError(try LocalTaskEntry.submit("new task", to: runtime))
        XCTAssertTrue(runtime.requests.isEmpty)
    }

    @MainActor
    func testDirectProviderRequiredAndInvalidInputRejected() {
        let runtime = EntryRuntime()
        runtime.taskEntryUsesDirectProvider = false
        XCTAssertThrowsError(try LocalTaskEntry.submit("inspect", to: runtime))
        runtime.taskEntryUsesDirectProvider = true
        for input in [" \n", String(repeating: "中", count: 6000), "x\0y"] {
            XCTAssertThrowsError(try LocalTaskEntry.submit(input, to: runtime))
        }
        XCTAssertTrue(runtime.requests.isEmpty)
    }

    @MainActor
    func testSubmissionReturnsRuntimeTaskIdentityAndCannotSubmitAgainWhileRunning() throws {
        let runtime = EntryRuntime()
        let receipt = try LocalTaskEntry.submit(" inspect ", to: runtime)
        XCTAssertEqual(receipt.sessionID, runtime.taskEntrySessionID)
        XCTAssertTrue(receipt.accepted)
        XCTAssertEqual(runtime.requests, ["inspect"])
        XCTAssertThrowsError(try LocalTaskEntry.submit("inspect", to: runtime))
        XCTAssertEqual(runtime.requests.count, 1)
    }

    @MainActor
    func testFailedAdmissionDoesNotReportAccepted() {
        let runtime = EntryRuntime()
        runtime.accept = false
        XCTAssertThrowsError(try LocalTaskEntry.submit("inspect", to: runtime)) { error in
            XCTAssertEqual(error as? LocalTaskEntryError, .notAccepted)
        }
    }

    @MainActor
    func testStopRequiresExactCurrentTaskAndOnlyRequestsCancellation() throws {
        let runtime = EntryRuntime()
        let receipt = try LocalTaskEntry.submit("inspect", to: runtime)
        XCTAssertThrowsError(try LocalTaskEntry.stop(UUID(), in: runtime))
        XCTAssertEqual(runtime.stops, 0)
        XCTAssertTrue(try LocalTaskEntry.stop(receipt.sessionID, in: runtime))
        XCTAssertEqual(runtime.stops, 1)
        XCTAssertTrue(runtime.taskEntryCurrentRunning)
        runtime.taskEntryCurrentRunning = false
        XCTAssertFalse(try LocalTaskEntry.stop(receipt.sessionID, in: runtime))
    }
}

@MainActor
private final class EntryRuntime: LocalTaskEntryRuntime {
    var taskEntryReady = true
    var taskEntryBusy = false
    var taskEntryConfigurationBusy = false
    var taskEntryUsesDirectProvider = true
    var taskEntrySessionID = UUID()
    var taskEntryCurrentRunning = false
    var accept = true
    var requests: [String] = []
    var stops = 0
    func taskEntrySubmit(_ text: String) {
        requests.append(text)
        taskEntrySessionID = UUID()
        taskEntryCurrentRunning = accept
        taskEntryBusy = accept
    }
    func taskEntryStopCurrent() { stops += 1 }
}

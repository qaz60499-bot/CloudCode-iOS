import Foundation
import XCTest

final class InspectorRuntimeMaintenancePolicyTests: XCTestCase {
    func testSourceRequiresRealAndEffectiveRootBeforeProcessInspection() throws {
        let source = try sourceFile("Sources/CloudCodeRootHelper/main.m")
        let handler = try section(
            source,
            from: "static int InspectorRuntimeMaintenanceJSON(BOOL reset)",
            to: "static NSArray<NSNumber *> *ProcessesUnderBundlePath("
        )
        XCTAssertTrue(handler.contains("if (getuid() != 0 || geteuid() != 0) { error = @\"root-required\"; }"))
        XCTAssertTrue(handler.contains("NSDictionary *before = error ? nil : InspectorServiceSnapshot(&error);"))
        XCTAssertEqual(occurrences(of: "InspectorServiceSnapshot(", in: handler), 2)
        XCTAssertEqual(occurrences(of: "InspectorServiceSnapshot(&error)", in: handler), 1)
        XCTAssertLessThan(
            try index(of: "getuid() != 0 || geteuid() != 0", in: handler),
            try index(of: "InspectorServiceSnapshot(&error)", in: handler)
        )
    }

    func testSourceFailsClosedOnMissingOrAmbiguousProcessSnapshot() throws {
        let source = try sourceFile("Sources/CloudCodeRootHelper/main.m")
        let snapshot = try section(
            source,
            from: "static NSDictionary *InspectorServiceSnapshot(NSString **error)",
            to: "static BOOL InspectorOriginalProcessGone(NSDictionary *record)"
        )
        let invalidCountBranch = try section(
            snapshot,
            from: "if (count <= 0 || count > 4096)",
            to: "NSArray<NSString *> *services"
        )
        XCTAssertTrue(invalidCountBranch.contains("*error = @\"incomplete-process-snapshot\";"))
        XCTAssertLessThan(
            try index(of: "*error = @\"incomplete-process-snapshot\";", in: invalidCountBranch),
            try index(of: "return nil;", in: invalidCountBranch)
        )
        let ambiguousProcessBranch = try section(
            snapshot,
            from: "if ([snapshot[service][@\"pid\"] intValue] != 0)",
            to: #"snapshot[service] = @{@"pid": @(pid), @"path": path};"#
        )
        XCTAssertTrue(ambiguousProcessBranch.contains("stringByAppendingString:@\":ambiguous-processes\""))
        XCTAssertLessThan(
            try index(of: "ambiguous-processes", in: ambiguousProcessBranch),
            try index(of: "return nil;", in: ambiguousProcessBranch)
        )
    }

    func testSourceRejectsUnexpectedMaintenanceArgumentsBeforeDispatch() throws {
        let source = try sourceFile("Sources/CloudCodeRootHelper/PCControlServer.m")
        let dispatch = try section(
            source,
            from: "if ([operation isEqualToString:@\"inspector-runtime-status\"] || [operation isEqualToString:@\"reset-inspector-runtime\"])",
            to: "NSArray<NSString *> *arguments = nil;"
        )
        let validation = try section(dispatch, from: "for (id key in request)", to: "BOOL reset =")
        XCTAssertTrue(validation.contains("if (![key isEqual:@\"op\"] && ![key isEqual:@\"token\"]) {"))
        XCTAssertTrue(validation.contains("unexpected-maintenance-parameter"))
        XCTAssertLessThan(
            try index(of: "return @{", in: validation),
            try index(of: "CloudCodePCRunCapturedWithTimeout", in: dispatch)
        )
        XCTAssertFalse(dispatch.contains("request[@\"pid\"]"))
        XCTAssertFalse(dispatch.contains("request[@\"path\"]"))
    }

    func testSourceSignalsOnlyFixedServicesAfterRecheckingIdentity() throws {
        let source = try sourceFile("Sources/CloudCodeRootHelper/main.m")
        let handler = try section(
            source,
            from: "static int InspectorRuntimeMaintenanceJSON(BOOL reset)",
            to: "static NSArray<NSNumber *> *ProcessesUnderBundlePath("
        )
        let fixedServices = #"@[@"axauditd", @"AccessibilityUIServer"]"#
        XCTAssertTrue(handler.contains("for (NSString *service in \(fixedServices))"))
        XCTAssertEqual(occurrences(of: "kill(", in: handler), 1)
        let identityCheck = try section(
            handler,
            from: "if (ProcPidPath()(pid, buffer",
            to: "if (kill(pid, SIGTERM) != 0"
        )
        XCTAssertTrue(identityCheck.contains("isEqualToString:record[@\"path\"]"))
        XCTAssertTrue(identityCheck.contains("IsInspectorServiceExecutable(record[@\"path\"], service)"))
        XCTAssertLessThan(
            try index(of: "IsInspectorServiceExecutable(record[@\"path\"], service)", in: identityCheck),
            try index(of: "kill(pid, SIGTERM)", in: handler)
        )
        XCTAssertFalse(handler.contains("request[@"))
    }

    private func sourceFile(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func section(_ source: String, from start: String, to end: String) throws -> String {
        guard let startRange = source.range(of: start),
              let endRange = source.range(of: end, range: startRange.upperBound..<source.endIndex) else {
            throw SourceContractError.missingSection(start)
        }
        return String(source[startRange.lowerBound..<endRange.lowerBound])
    }

    private func index(of marker: String, in source: String) throws -> String.Index {
        guard let range = source.range(of: marker) else {
            throw SourceContractError.missingMarker(marker)
        }
        return range.lowerBound
    }

    private func occurrences(of marker: String, in source: String) -> Int {
        source.components(separatedBy: marker).count - 1
    }
}

private enum SourceContractError: Error {
    case missingSection(String)
    case missingMarker(String)
}

import XCTest
@testable import UberMotoHelper

/// Gravação da telemetria em disco (achado 8 da revisão de 10/12/2026). Só no alvo do app.
final class MetricsStoreTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("metrics-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    func testDropSurvivesImmediateTerminationWithoutFlush() {
        let store = MetricsStore(directory: directory)
        store.record(.ocrRun)
        store.record(.streamDrop)
        store.record(.resumeAttempt)
        let restored = MetricsStore(directory: directory).today()
        XCTAssertEqual(restored.value(.streamDrop), 1)
        XCTAssertEqual(restored.value(.resumeAttempt), 1)
    }

    /// Meio-dia UTC: cai no mesmo dia em qualquer fuso de até 11 h.
    private func noon(_ day: Int) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = day; c.hour = 12
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    func testDayRollSavesPreviousDayAndExportHasNoDuplicates() throws {
        let store = MetricsStore(directory: directory)
        store.record(.ocrRun, now: noon(1))
        store.record(.ocrRun, now: noon(2))
        store.record(.ocrRun, now: noon(2))
        store.flush()
        XCTAssertEqual(try files(), ["2026-11-01.json", "2026-11-02.json"])

        let days = try JSONDecoder().decode([CaptureMetrics].self, from: store.exportData())
        XCTAssertEqual(days.count, Set(days.map(\.day)).count, "dia repetido na exportação")
        XCTAssertEqual(days.first { $0.day == "2026-11-01" }?.value(.ocrRun), 1)
    }

    /// O arquivo de hoje pode estar até 30 s atrás da memória. A exportação traz o dia uma vez, com o valor novo.
    func testExportReplacesStaleTodayFile() throws {
        let store = MetricsStore(directory: directory)
        store.record(.ocrRun)
        store.flush()                       // arquivo de hoje com 1
        store.record(.ocrRun)               // memória com 2, sem gravar (menos de 30 s)
        let today = store.today().day
        let days = try JSONDecoder().decode([CaptureMetrics].self, from: store.exportData())
        let todays = days.filter { $0.day == today }
        XCTAssertEqual(todays.count, 1)
        XCTAssertEqual(todays.first?.value(.ocrRun), 2)
    }

    func testUnreadableFileIsKeptAside() throws {
        let store = MetricsStore(directory: directory)
        let today = store.today().day
        let file = directory.appendingPathComponent(today + ".json")
        try Data("não é json".utf8).write(to: file)

        let reopened = MetricsStore(directory: directory)
        XCTAssertEqual(reopened.today().value(.ocrRun), 0)
        reopened.record(.ocrRun)
        reopened.flush()
        let names = try files()
        XCTAssertTrue(names.contains(today + ".json"))
        XCTAssertTrue(names.contains { $0.hasPrefix(today + ".ilegivel-") }, "\(names)")
    }

    func testReopenKeepsTodayCounts() throws {
        let store = MetricsStore(directory: directory)
        store.record(.missedByUser)
        store.flush()
        XCTAssertEqual(MetricsStore(directory: directory).today().value(.missedByUser), 1)
    }
}

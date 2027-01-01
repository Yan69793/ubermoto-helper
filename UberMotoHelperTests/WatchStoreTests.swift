import XCTest
@testable import UberMotoHelper

final class WatchStoreTests: XCTestCase {

    private var directory: URL!
    /// Meio-dia local, longe da virada em qualquer fuso do simulador.
    private var noon: Date { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())! }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("vigia-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() }

    func testSegmentSurvivesAnAppThatWasKilled() {
        let start = noon
        let store = WatchStore(directory: directory, now: start)
        for s in stride(from: 0.0, through: 40, by: 10) { store.seen(at: start.addingTimeInterval(s)) }

        let reopened = WatchStore(directory: directory, now: start.addingTimeInterval(600))
        XCTAssertEqual(reopened.all().segments.count, 1)
        XCTAssertEqual(reopened.all().segments.first?.reason, "app encerrado")
        let lost = 40 - (reopened.all().segments.first?.end.timeIntervalSince(start) ?? 0)
        XCTAssertLessThanOrEqual(lost, 30, "perde no máximo um intervalo de gravação")
    }

    func testMidnightSplitsTheSegmentInTwoFiles() throws {
        let midnight = Calendar.current.startOfDay(for: noon)
        let store = WatchStore(directory: directory, now: midnight.addingTimeInterval(-20))
        store.seen(at: midnight.addingTimeInterval(-15))
        store.seen(at: midnight.addingTimeInterval(-5))
        store.seen(at: midnight.addingTimeInterval(5))
        XCTAssertEqual(try files().count, 2)
        XCTAssertEqual(store.all().segments.map(\.reason), ["virada do dia", nil])
    }

    func testUnreadableFileIsKeptAside() throws {
        let start = noon
        WatchStore(directory: directory, now: start).seen(at: start)
        let name = try XCTUnwrap(files().first)
        try Data("quebrado".utf8).write(to: directory.appendingPathComponent(name))

        let store = WatchStore(directory: directory, now: start.addingTimeInterval(60))
        store.seen(at: start.addingTimeInterval(60))
        XCTAssertEqual(store.all().segments.count, 1)
        XCTAssertEqual(store.all().unreadable, 1)
        let aside = try XCTUnwrap(files().first { $0.contains("ilegivel") })
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(aside), encoding: .utf8), "quebrado")
    }

    func testOnlyOldDaysArePruned() throws {
        for name in ["2020-01-01.json", "outro.json"] {
            try Data("{\"segments\":[]}".utf8).write(to: directory.appendingPathComponent(name))
        }
        let recent = noon.addingTimeInterval(-10 * 86_400)
        WatchStore(directory: directory, now: recent).seen(at: recent)
        _ = WatchStore(directory: directory, now: noon)
        XCTAssertEqual(try files().count, 2)
        XCTAssertFalse(try files().contains("2020-01-01.json"))
    }

    /// Disco falhou no fechamento: o motivo não se perde, a próxima chance grava.
    func testFailedCloseIsWrittenLater() throws {
        let start = noon
        let store = WatchStore(directory: directory, now: start)
        store.seen(at: start)
        let name = try XCTUnwrap(files().first)
        let file = directory.appendingPathComponent(name)
        // Uma pasta com conteúdo no lugar do arquivo faz a gravação falhar.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("ocupada"), withIntermediateDirectories: true)
        store.close(.stopped, at: start.addingTimeInterval(5))
        try FileManager.default.removeItem(at: file)
        store.flush(now: start.addingTimeInterval(6))
        let saved = try JSONDecoder().decode(WatchLog.self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.segments.map(\.reason), ["parada"])
    }

    func testNothingIsWrittenWithoutCapture() throws {
        WatchStore(directory: directory, now: noon).close(.onScreen, at: noon)
        XCTAssertTrue(try files().isEmpty)
    }
}

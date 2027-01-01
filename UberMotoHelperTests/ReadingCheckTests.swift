import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Comando "Conferir leitura" dos Atalhos: avisa só com a leitura desligada, no máximo uma vez a cada 10 minutos.
@MainActor
final class ReadingCheckTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_798_800_000)

    private func withCheck(wait: @escaping @MainActor () async throws -> Void = {},
                           _ body: (ReadingCheck, UserDefaults) async throws -> Void) async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(ReadingCheck(defaults: defaults, wait: wait), defaults)
    }

    func testWarnsOnlyWhenReadingIsOff() async throws {
        try await withCheck { check, _ in
            var warnings = 0
            check.isReading = { true }
            await check.run(clock: { self.t0 }) { warnings += 1; return true }
            XCTAssertEqual(warnings, 0, "com a leitura ligada não há o que avisar")
            check.isReading = { false }
            await check.run(clock: { self.t0 }) { warnings += 1; return true }
            XCTAssertEqual(warnings, 1, "a conferida com a leitura ligada não gasta a janela")
        }
    }

    /// O iOS abre o app em segundo plano só para o comando: sem controlador, não há captura.
    func testProcessWithoutMonitorCountsAsOff() async throws {
        try await withCheck { check, _ in
            var warnings = 0
            await check.run(clock: { self.t0 }) { warnings += 1; return true }
            XCTAssertEqual(warnings, 1)
        }
    }

    func testAtMostOneWarningEveryTenMinutes() async throws {
        try await withCheck { _, defaults in
            var at: [TimeInterval] = []
            // Trocar do Waze para a Uber também dispara a automação.
            for second in [0.0, 30, 599, 600, 900, 1_199, 1_200] {
                // O iOS pode encerrar o app entre dois disparos: a janela tem de valer no processo seguinte.
                let next = ReadingCheck(defaults: defaults, wait: {})
                await next.run(clock: { self.t0.addingTimeInterval(second) }) { at.append(second); return true }
            }
            XCTAssertEqual(at, [0, 600, 1_200])
        }
    }

    func testClockMovedBackDoesNotSilenceTheCheck() async throws {
        try await withCheck { check, _ in
            var warnings = 0
            await check.run(clock: { self.t0 }) { warnings += 1; return true }
            await check.run(clock: { self.t0.addingTimeInterval(-3_600) }) { warnings += 1; return true }
            XCTAssertEqual(warnings, 2)
        }
    }

    /// Aviso recusado pelo iOS não foi visto por ninguém.
    func testRefusedNoticeDoesNotSpendTheWindow() async throws {
        try await withCheck { check, _ in
            var attempts = 0
            await check.run(clock: { self.t0 }) { attempts += 1; return false }
            await check.run(clock: { self.t0.addingTimeInterval(5) }) { attempts += 1; return true }
            await check.run(clock: { self.t0.addingTimeInterval(10) }) { attempts += 1; return true }
            XCTAssertEqual(attempts, 2)
        }
    }

    /// Dois disparos quase juntos, com o primeiro ainda esperando o iOS aceitar o aviso.
    func testTwoRunsAtOnceWarnOnce() async throws {
        try await withCheck { check, _ in
            var warnings = 0
            let warn: @MainActor () async -> Bool = {
                warnings += 1
                try? await Task.sleep(for: .milliseconds(50))       // tempo de sobra para o segundo passar pela janela
                return true
            }
            async let first: Void = check.run(clock: { self.t0 }, warn: warn)
            async let second: Void = check.run(clock: { self.t0 }, warn: warn)
            _ = await (first, second)
            XCTAssertEqual(warnings, 1)
        }
    }

    /// A captura pode estar religando quando a Uber abre: o estado que vale é o de depois da espera.
    func testCaptureThatComesBackDuringTheWaitIsNotWarned() async throws {
        var reading = false
        try await withCheck(wait: { reading = true }) { check, _ in
            var warnings = 0
            check.isReading = { reading }
            await check.run(clock: { self.t0 }) { warnings += 1; return true }
            XCTAssertEqual(warnings, 0)
        }
    }

    /// Comando cancelado pelo iOS durante a espera não avisa antes da hora.
    func testCancelledRunDoesNotWarn() async throws {
        try await withCheck(wait: { try await Task.sleep(for: .seconds(30)) }) { check, _ in
            var warnings = 0
            let run = Task { await check.run(clock: { self.t0 }) { warnings += 1; return true } }
            run.cancel()
            await run.value
            XCTAssertEqual(warnings, 0)
        }
    }

    // MARK: Junto de "Captura parou"

    private func warnings(_ defaults: UserDefaults, at second: TimeInterval) async -> Int {
        var count = 0
        // Só o aviso de queda em jogo: a janela do próprio comando tem teste à parte.
        defaults.removeObject(forKey: "readingCheckWarnedAt")
        await ReadingCheck(defaults: defaults, wait: {}).run(clock: { self.t0.addingTimeInterval(second) }) { count += 1; return true }
        return count
    }

    /// A queda avisa em 15 s e repete em 10 e 20 min. O comando só volta a avisar 10 min depois da última.
    func testSilentAroundStoppedNoticeAndItsRepeats() async throws {
        try await withCheck { _, defaults in
            StoppedRings(defaults: defaults).scheduled(after: 15, now: t0)
            for second in [5.0, 16, 300, 614, 616, 1_216, 1_814] {
                let count = await warnings(defaults, at: second)
                XCTAssertEqual(count, 0, "\(second) s")
            }
            let after = await warnings(defaults, at: 1_815)
            XCTAssertEqual(after, 1)
        }
    }

    /// Encerrou pelo botão logo depois de ouvir o aviso: o que tocou ainda conta, o que foi cancelado não.
    func testClearedNoticeCountsOnlyIfItRang() async throws {
        try await withCheck { _, defaults in
            let rings = StoppedRings(defaults: defaults)
            rings.scheduled(after: nil, now: t0)
            XCTAssertTrue(rings.hasUpcoming(now: t0))
            rings.cleared(now: t0.addingTimeInterval(60))
            XCTAssertFalse(rings.hasUpcoming(now: t0))
            let soon = await warnings(defaults, at: 120)
            XCTAssertEqual(soon, 0)
            let later = await warnings(defaults, at: 600)
            XCTAssertEqual(later, 1)
        }
        try await withCheck { _, defaults in
            let rings = StoppedRings(defaults: defaults)
            rings.scheduled(after: 150, now: t0)
            rings.cleared(now: t0.addingTimeInterval(60))
            let count = await warnings(defaults, at: 200)
            XCTAssertEqual(count, 1, "cancelado antes de tocar")
        }
    }

    /// Seletor aberto e cancelado: as repetições seguem valendo.
    func testAcknowledgedKeepsTheRepeats() async throws {
        try await withCheck { _, defaults in
            let rings = StoppedRings(defaults: defaults)
            rings.scheduled(after: nil, now: t0)
            rings.acknowledged(now: t0.addingTimeInterval(30))
            XCTAssertTrue(rings.hasUpcoming(now: t0.addingTimeInterval(1_199)))
            XCTAssertFalse(rings.hasUpcoming(now: t0.addingTimeInterval(1_200)))
            let count = await warnings(defaults, at: 1_300)
            XCTAssertEqual(count, 0)
        }
    }

    func testClockMovedBackDoesNotSilenceAfterStoppedNotice() async throws {
        try await withCheck { _, defaults in
            let rings = StoppedRings(defaults: defaults)
            rings.scheduled(after: nil, now: t0)
            rings.cleared(now: t0.addingTimeInterval(1))
            let count = await warnings(defaults, at: -3_600)
            XCTAssertEqual(count, 1)
        }
    }
}

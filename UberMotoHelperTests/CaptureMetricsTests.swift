import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Telemetria da captura (pesquisa de 10/12/2026, ideias 1 e 2).
final class CaptureMetricsTests: XCTestCase {

    func testFramesAddUpAndKeepLongestGap() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.frames(complete: 10, idle: 30, other: 1, longestGapAny: 0.6, longestGapComplete: 4))
        m.record(.frames(complete: 2, idle: 5, other: 0, longestGapAny: 2.5, longestGapComplete: 1))
        XCTAssertEqual(m.value(.frameComplete), 12)
        XCTAssertEqual(m.value(.frameIdle), 35)
        XCTAssertEqual(m.value(.frameOther), 1)
        XCTAssertEqual(m.value(.longestGapAny), 2.5)
        XCTAssertEqual(m.value(.longestGapComplete), 4)
    }

    func testOffersLatencyAndConfidenceBuckets() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.offerDelivered(latency: 0.8, minNumberConfidence: 0.95))
        m.record(.offerDelivered(latency: 3.1, minNumberConfidence: 0.42))
        m.record(.offerDelivered(latency: 3.5, minNumberConfidence: nil))
        m.record(.offerRepeated)
        XCTAssertEqual(m.value(.offerDelivered), 3)
        XCTAssertEqual(m.value(.offerRepeated), 1)
        XCTAssertEqual(m.entries(.latency).map(\.key), ["ate 4 s", "ate 1 s"])
        XCTAssertEqual(m.entries(.latency).first?.count, 2)
        XCTAssertEqual(Set(m.entries(.confidence).map(\.key)), ["90 ou mais", "abaixo de 50"])
    }

    func testConsensusOutcomes() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.consensus(.first))
        m.record(.consensus(.conflict))
        m.record(.consensus(.confirmed(delay: 1.6)))
        m.record(.consensus(.repeated))
        XCTAssertEqual(m.value(.consensusFirst), 2)
        XCTAssertEqual(m.value(.consensusConflict), 1)
        XCTAssertEqual(m.value(.consensusConfirmed), 1)
        XCTAssertEqual(m.entries(.consensusDelay).map(\.key), ["ate 2 s"])
    }

    func testBlindTimeAndRecovery() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.streamDrop)
        m.record(.resumeAttempt)
        m.record(.captureBack(blindSeconds: 42, automatic: true))
        m.record(.captureBack(blindSeconds: 300, automatic: false))
        m.record(.dropAbandoned)
        XCTAssertEqual(m.value(.blindSecondsAuto), 42)
        XCTAssertEqual(m.value(.blindSecondsManual), 300)
        XCTAssertEqual(m.value(.longestBlind), 300)
        XCTAssertEqual(m.value(.captureBackAuto), 1)
        XCTAssertEqual(m.value(.captureBackManual), 1)
        XCTAssertEqual(m.value(.dropAbandoned), 1)
    }

    /// iPhone sem senha: a volta conta, mas o tempo fica fora do tempo cego (achado da 2ª revisão de 10/12).
    func testUnverifiedReturnIsNotBlindTime() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.captureBackUnverified(seconds: 600, automatic: true))
        XCTAssertEqual(m.value(.captureBackAuto), 1)
        XCTAssertEqual(m.value(.backUnverified), 1)
        XCTAssertEqual(m.value(.secondsUnverified), 600)
        XCTAssertEqual(m.value(.blindSecondsAuto), 0)
        XCTAssertEqual(m.value(.longestBlind), 0)
    }

    /// Almoço com a captura caída: volta depois de 40 min não vira tempo cego (achado Alto da revisão de 10/12).
    func testLongBreakIsNotBlindTime() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.captureBack(blindSeconds: 2_400, automatic: false))
        XCTAssertEqual(m.value(.backAfterLongBreak), 1)
        XCTAssertEqual(m.value(.blindSecondsManual), 0)
        XCTAssertEqual(m.value(.longestBlind), 0)
        XCTAssertEqual(m.value(.captureBackManual), 1)
    }

    /// O motivo do parser leva números da oferta. A chave guarda só o texto antes do primeiro número.
    func testRejectionKeyDropsOfferNumbers() {
        XCTAssertEqual(CaptureMetrics.rejectionKey("R$/km da Uber 1.63 fora da faixa 1.50 a 1.70 (tarifa ou km mal lidos)"),
                       "valor por distância da Uber")
        XCTAssertEqual(CaptureMetrics.rejectionKey("mais de duas distâncias: tela em transição"),
                       "mais de duas distâncias: tela em transição")
        XCTAssertEqual(CaptureMetrics.rejectionKey(nil), "sem motivo")
    }

    func testMergeSumsCountersAndKeepsMaxima() {
        var a = CaptureMetrics(day: "2026-12-10")
        var b = CaptureMetrics(day: "2026-12-11")
        a.record(.ocrRun); a.record(.captureBack(blindSeconds: 10, automatic: true))
        b.record(.ocrRun); b.record(.ocrRun); b.record(.captureBack(blindSeconds: 90, automatic: true))
        b.record(.rejection(nil))
        let total = a.merging(b)
        XCTAssertEqual(total.day, "2026-12-10")
        XCTAssertEqual(total.value(.ocrRun), 3)
        XCTAssertEqual(total.value(.longestBlind), 90)
        XCTAssertEqual(total.entries(.rejection).first?.key, "sem motivo")
    }

    func testMapLookupsGroupByKindOutcomeAndState() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.mapLookup(kind: "geocodificacao", outcome: "erro MKErrorDomain 4", background: true))
        m.record(.mapLookup(kind: "geocodificacao", outcome: "erro MKErrorDomain 4", background: true))
        m.record(.mapLookup(kind: "rota", outcome: "ok", background: false))
        let items = m.entries(.maps)
        XCTAssertEqual(items.first?.key, "geocodificacao erro MKErrorDomain 4 (fundo)")
        XCTAssertEqual(items.first?.count, 2)
        XCTAssertTrue(items.contains { $0.key == "rota ok (frente)" && $0.count == 1 })
    }

    func testJSONRoundTrip() throws {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.bufferFormat("420f planar, linha 640 para largura 590"))
        m.record(.missedByUser)
        let data = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(CaptureMetrics.self, from: data), m)
    }

    /// O resumo aparece na tela que pode entrar na captura: nada nele pode virar tarifa ou distância.
    func testSummaryHasNoFareOrDistance() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.frames(complete: 3, idle: 9, other: 0, longestGapAny: 1, longestGapComplete: 6))
        m.record(.offerDelivered(latency: 2, minNumberConfidence: 0.8))
        m.record(.rejection("menos de duas distâncias abaixo da tarifa"))
        for line in m.summaryLines {
            XCTAssertFalse(line.contains("R$"), line)
            XCTAssertNil(line.range(of: #"\d\s*km\b"#, options: .regularExpression), line)
        }
    }
}

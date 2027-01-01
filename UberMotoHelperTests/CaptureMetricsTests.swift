import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Telemetria da captura (pesquisa de 10/12/2026, ideias 1 e 2).
final class CaptureMetricsTests: XCTestCase {
    func testMonitoringSkipsSuspensionAndChargingInBatteryRate() throws {
        var metrics = CaptureMetrics(day: "2026-12-15")
        metrics.record(.monitoring(seconds: 16, dischargePoints: 10))
        metrics.record(.monitoring(seconds: 10, dischargePoints: nil))
        metrics.record(.monitoring(seconds: -1, dischargePoints: 1))
        for _ in 0..<89 { metrics.record(.monitoring(seconds: 10, dischargePoints: 0)) }
        XCTAssertNil(metrics.batteryPointsPerHour)
        metrics.record(.monitoring(seconds: 10, dischargePoints: 3))
        XCTAssertEqual(metrics.value(.monitoredSeconds), 910)
        XCTAssertEqual(metrics.value(.batterySeconds), 900)
        XCTAssertEqual(try XCTUnwrap(metrics.batteryPointsPerHour), 12, accuracy: 0.001)
    }

    func testLastOfferTimeIgnoresRepetitionAndLateEvent() {
        var metrics = CaptureMetrics(day: "2026-12-15")
        XCTAssertEqual(metrics.value(.lastOfferTimestamp), 0)
        for t in [50.0, 40.0] {
            metrics.record(.offerDelivered(latency: 1, minNumberConfidence: nil), now: Date(timeIntervalSince1970: t))
        }
        metrics.record(.offerRepeated)
        XCTAssertEqual(metrics.value(.lastOfferTimestamp), 50)
    }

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

    // MARK: Consultas de mapa

    func testMapOutcomeNamesKnownMapKitCodes() {
        XCTAssertEqual(MapLookupOutcome.label(domain: "MKErrorDomain", code: 3),
                       "erro MKErrorDomain 3 limite de consultas")
        XCTAssertEqual(MapLookupOutcome.label(domain: "MKErrorDomain", code: 4),
                       "erro MKErrorDomain 4 endereco nao achado")
        XCTAssertEqual(MapLookupOutcome.label(domain: "MKErrorDomain", code: 99), "erro MKErrorDomain 99")
        XCTAssertEqual(MapLookupOutcome.label(domain: "GEOErrorDomain", code: -8), "erro GEOErrorDomain -8")
    }

    /// Oferta nova cancela a checagem anterior: não pode contar como falha da Apple.
    func testCancellationIsNotAnError() {
        XCTAssertEqual(MapLookupOutcome.label(domain: NSURLErrorDomain, code: NSURLErrorCancelled), "cancelada")
        XCTAssertEqual(MapLookupOutcome.label(domain: "Swift.CancellationError", code: 1), "cancelada")
        XCTAssertNotEqual(MapLookupOutcome.label(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), "cancelada")
    }

    /// O rótulo vira chave do contador e aparece na tela: domínio estranho não pode carregar texto livre.
    func testMapOutcomeKeepsOnlyDomainAndCode() {
        let label = MapLookupOutcome.label(domain: "Rua das Flores, 123 - Copacabana", code: 7)
        XCTAssertFalse(label.contains(" das "))
        XCTAssertFalse(label.contains(","))
        XCTAssertFalse(label.contains("123"))
        XCTAssertTrue(label.hasSuffix(" 7"))
        XCTAssertLessThanOrEqual(MapLookupOutcome.label(domain: String(repeating: "x", count: 500), code: 1).count, 60)
        XCTAssertEqual(MapLookupOutcome.label(domain: "", code: 2), "erro ? 2")
    }

    func testOnlyMapKitNotFoundIsCachedAsMiss() {
        XCTAssertTrue(MapLookupOutcome.isNotFound(domain: "MKErrorDomain", code: 4))
        XCTAssertFalse(MapLookupOutcome.isNotFound(domain: "MKErrorDomain", code: 3))   // limite: tentar depois
        XCTAssertFalse(MapLookupOutcome.isNotFound(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
    }

    func testRecentMissesExpire() {
        let t0: TimeInterval = 1_000
        var misses = RecentMisses(ttl: 300, limit: 50)
        misses.insert("rua x", now: t0)
        XCTAssertTrue(misses.contains("rua x", now: t0 + 299))
        XCTAssertFalse(misses.contains("rua y", now: t0 + 299))
        XCTAssertFalse(misses.contains("rua x", now: t0 + 300))
    }

    /// Endereço vencido sai da memória na próxima consulta, sem depender de outra falta chegar.
    func testRecentMissesDropExpiredKeysOnLookup() {
        var misses = RecentMisses(ttl: 300, limit: 50)
        misses.insert("rua x", now: 1_000)
        _ = misses.contains("outra", now: 1_300)
        XCTAssertTrue(misses.entries.isEmpty)
    }

    /// O relógio padrão anda e nunca volta.
    func testRecentMissesClockIsMonotonic() {
        let a = RecentMisses.uptime()
        let b = RecentMisses.uptime()
        XCTAssertGreaterThanOrEqual(a, 0)
        XCTAssertGreaterThanOrEqual(b, a)
    }

    func testRecentMissesStayBounded() {
        let t0: TimeInterval = 1_000
        var misses = RecentMisses(ttl: 300, limit: 3)
        for i in 0..<5 { misses.insert("k\(i)", now: t0 + Double(i)) }
        XCTAssertEqual(misses.entries.count, 3)
        XCTAssertFalse(misses.contains("k0", now: t0 + 5))   // o mais antigo sai primeiro
        XCTAssertTrue(misses.contains("k4", now: t0 + 5))
        misses.insert("novo", now: t0 + 1_000)
        XCTAssertEqual(Set(misses.entries.keys), ["novo"])
    }

    /// O resumo da tela com consultas de mapa continua sem endereço.
    func testMapSummaryLineCarriesNoAddress() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.mapLookup(kind: "rota", outcome: MapLookupOutcome.label(domain: "MKErrorDomain", code: 5),
                            background: true))
        m.record(.mapLookup(kind: "rota", outcome: MapLookupOutcome.cancelled, background: false))
        let line = m.summaryLines.first { $0.hasPrefix("Consultas de mapa") }
        XCTAssertEqual(line, "Consultas de mapa: rota cancelada (frente) (1), rota erro MKErrorDomain 5 rota nao achada (fundo) (1)")
    }

    func testJSONRoundTrip() throws {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.bufferFormat("420f planar, linha 640 para largura 590"))
        m.record(.missedByUser)
        let data = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(CaptureMetrics.self, from: data), m)
    }

    func testReadingTimeThermalAndSaveFailure() throws {
        var m = CaptureMetrics(day: "2026-12-16")
        XCTAssertNil(m.averageReadingSeconds)
        m.record(.ocrDuration(seconds: 0.2, level: "accurate"))
        m.record(.ocrDuration(seconds: 0.4, level: "fast"))
        m.record(.ocrDuration(seconds: -1, level: "accurate"))
        XCTAssertEqual(try XCTUnwrap(m.averageReadingSeconds), 0.3, accuracy: 0.0001)
        XCTAssertEqual(Set(m.entries(.ocrDuration).map(\.key)), ["preciso ate 0,3 s", "rápido ate 0,6 s"])
        m.record(.device(seconds: 10, thermal: "quente", lowPower: true))
        m.record(.device(seconds: 10, thermal: "quente", lowPower: false))
        m.record(.device(seconds: 500, thermal: "normal", lowPower: true))       // app suspenso não conta
        XCTAssertEqual(m.entries(.thermal).map(\.key), ["quente"])
        XCTAssertEqual(m.entries(.thermal).first?.count, 20)
        XCTAssertEqual(m.value(.lowPowerSeconds), 10)
        m.record(.homoglyphs(3))
        m.record(.ocrError("erro com.apple.Vision 9"))
        m.record(.saveFailure("oferta erro NSCocoaErrorDomain 134030"))
        XCTAssertEqual(m.value(.homoglyphs), 3)
        XCTAssertTrue(m.summaryLines.contains { $0.hasPrefix("Falhas ao gravar no histórico: oferta") })
    }

    func testDropTimesKeepClockAndLabel() throws {
        var m = CaptureMetrics(day: "2026-12-22")
        XCTAssertNil(m.dropTimes)
        let at = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 5, second: 9)))
        m.record(.captureError(moment: .start, label: "SCStream -3802", background: false), now: at)
        XCTAssertNil(m.dropTimes)
        m.record(.captureError(moment: .drop, label: "SCStream -3817 encerrada pelo sistema a pedido", background: true), now: at)
        XCTAssertEqual(m.dropTimes, ["07:05:09 SCStream -3817 encerrada pelo sistema a pedido (fundo)"])
        XCTAssertTrue(m.summaryLines.contains("Hora das quedas: 07:05:09 SCStream -3817 encerrada pelo sistema a pedido (fundo)"))
        XCTAssertEqual(try JSONDecoder().decode(CaptureMetrics.self, from: JSONEncoder().encode(m)), m)
        for i in 0..<60 { m.record(.captureError(moment: .drop, label: "erro \(i)", background: true), now: at) }
        XCTAssertEqual(m.dropTimes?.count, CaptureMetrics.maxDropTimes)
        XCTAssertEqual(m.dropTimes?.last, "07:05:09 erro 59 (fundo)")
        XCTAssertEqual(m.merging(m).dropTimes?.count, CaptureMetrics.maxDropTimes)
        let empty = CaptureMetrics(day: "2026-12-22")
        XCTAssertNil(empty.merging(empty).dropTimes)
    }

    /// A Pouca Energia encurta o bloqueio da tela e é hipótese para as quedas. Sem a leitura, a linha não diz nada.
    func testDropLineSaysWhetherLowPowerWasOn() throws {
        let at = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 19, minute: 41, second: 6)))
        var m = CaptureMetrics(day: "2027-01-02")
        for lowPower in [true, false, nil] {
            m.record(.captureError(moment: .drop, label: "SCStream -3817", background: true, lowPower: lowPower), now: at)
        }
        XCTAssertEqual(m.dropTimes, ["19:41:06 SCStream -3817 (fundo, Pouca Energia ligada)",
                                     "19:41:06 SCStream -3817 (fundo, Pouca Energia desligada)",
                                     "19:41:06 SCStream -3817 (fundo)"])
        XCTAssertEqual(m.entries(.captureError).map(\.key), ["queda SCStream -3817 (fundo)"], "o contador continua comparável com os dias antigos")
        XCTAssertEqual(m.dropCount, 3)
        m.record(.captureError(moment: .resume, label: "SCStream -3802", background: true, lowPower: true), now: at)
        XCTAssertEqual(m.dropTimes?.count, 3, "falha de religar não é queda")
    }

    /// 28/12: quatro quedas encerradas pelo sistema e a tela dizia zero.
    func testDropCountIncludesTheOnesEndedByTheSystem() {
        var m = CaptureMetrics(day: "2026-12-28")
        XCTAssertEqual(m.dropCount, 0)
        for _ in 0..<4 { m.record(.captureError(moment: .drop, label: "SCStream -3817 encerrada pelo sistema a pedido", background: true)) }
        XCTAssertEqual(m.value(.streamDrop), 0)
        XCTAssertEqual(m.dropCount, 4)
        XCTAssertTrue(m.summaryLines.contains { $0.hasPrefix("Quedas: 4, tentativas 0") })
        // A queda que o app tenta religar passa pelos dois registros e conta uma vez.
        m.record(.captureError(moment: .drop, label: "SCStream -3805", background: true))
        m.record(.streamDrop)
        XCTAssertEqual(m.dropCount, 5)
    }

    func testBatteryStepIsCountedOnce() {
        var lowest: Double?, total = 0.0
        func read(_ charge: Double?) {
            let step = CaptureMetrics.discharge(lowest: lowest, charge: charge)
            lowest = step.lowest
            total += step.points ?? 0
        }
        for charge in [0.50, 0.45, 0.50, 0.45, 0.50, 0.45] { read(charge) }
        XCTAssertEqual(total, 5, accuracy: 0.001, "oscilar no degrau não é gastar de novo")
        read(0.40)
        XCTAssertEqual(total, 10, accuracy: 0.001)
        read(nil)            // carregador
        read(0.80)
        XCTAssertEqual(total, 10, accuracy: 0.001, "depois de carregar começa de novo")
        read(0.75)
        XCTAssertEqual(total, 15, accuracy: 0.001)
    }

    /// Arquivo gravado antes do campo existir tem de continuar legível, senão o dia seria renomeado e zerado.
    func testDayFileWithoutDropTimesStillDecodes() throws {
        let old = Data(#"{"day":"2026-12-21","counters":{"streamDrop":2},"maxima":{}}"#.utf8)
        let m = try JSONDecoder().decode(CaptureMetrics.self, from: old)
        XCTAssertNil(m.dropTimes)
        XCTAssertEqual(m.value(.streamDrop), 2)
    }

    /// O resumo aparece na tela que pode entrar na captura: nada nele pode virar tarifa ou distância.
    func testSummaryHasNoFareOrDistance() {
        var m = CaptureMetrics(day: "2026-12-10")
        m.record(.frames(complete: 3, idle: 9, other: 0, longestGapAny: 1, longestGapComplete: 6))
        m.record(.offerDelivered(latency: 2, minNumberConfidence: 0.8))
        m.record(.rejection("menos de duas distâncias abaixo da tarifa"))
        m.record(.ocrDuration(seconds: 0.2, level: "accurate"))
        m.record(.device(seconds: 10, thermal: "normal", lowPower: false))
        m.record(.captureError(moment: .drop, label: "SCStream -3817", background: true))
        for line in m.summaryLines {
            XCTAssertFalse(line.contains("R$"), line)
            XCTAssertNil(line.range(of: #"\d\s*km\b"#, options: .regularExpression), line)
        }
    }
}

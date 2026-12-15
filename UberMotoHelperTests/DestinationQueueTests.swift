import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Corrida A em andamento, B aceita, C aparece. B não pode sumir.
final class DestinationQueueTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func relaunch(_ queue: DestinationQueue) throws -> DestinationQueue {
        try JSONDecoder().decode(DestinationQueue.self, from: JSONEncoder().encode(queue))
    }

    func testNextBecomesCurrentWhenScreenShowsNewPickup() throws {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(1))
        XCTAssertEqual(q.observe(.toPickup, minutes: 5, at: at(2)), .none)
        XCTAssertEqual(q.observe(.toDestination, minutes: 20, at: at(8)), .tripStarted(a))
        q.assign(b, asNext: true, readAt: at(15), now: at(16))
        // C aparece e é ignorada pela fila. O app reinicia no meio.
        q = try relaunch(q)
        XCTAssertEqual(q.observe(.toDestination, minutes: 1, at: at(27)), .none)
        XCTAssertEqual(q.observe(.toPickup, minutes: 6, at: at(29)), .advanced(from: a, to: b))
        XCTAssertEqual(q.current, b)
        XCTAssertNil(q.next)
        XCTAssertEqual(q.previous, a, "a anterior continua consultável")
        XCTAssertTrue(q.undoWasAutomatic)
        // A leitura seguinte do mesmo painel não mexe de novo.
        XCTAssertEqual(q.observe(.toPickup, minutes: 5, at: at(30)), .none)
        XCTAssertEqual(q.current, b)
    }

    func testUndoOfAutomaticAdvanceIsNotRedoneByNextReading() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        _ = q.observe(.toPickup, minutes: 3, at: at(10))
        XCTAssertEqual(q.current, b)
        q.undo()
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(11)), .none)
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        XCTAssertFalse(q.canUndo)
    }

    /// Desfazer uma fixação errada não apaga a evidência da viagem em curso.
    func testUndoOfManualPinKeepsTripEvidence() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        q.assign(c, asNext: true, readAt: at(7), now: at(7))      // tocou na oferta errada
        q.undo()
        XCTAssertEqual(q.next, b)
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(10)), .advanced(from: a, to: b))
    }

    /// "Tornar atual" um pouco antes de a viagem A sair da tela.
    func testManualAdvanceDuringPreviousTripDoesNotEndTheNewOne() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 2, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        q.advance(now: at(7))
        XCTAssertEqual(q.observe(.toDestination, minutes: 1, at: at(7.5)), .none)
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(9)), .none)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 12, at: at(14)), .tripStarted(b))
    }

    /// A viagem na tela começou antes de a oferta existir: não é da corrida fixada como atual.
    func testPinningCurrentDuringAnotherTripWaitsForItsPickup() {
        var q = DestinationQueue()
        _ = q.observe(.toDestination, minutes: 9, at: at(0))
        q.assign(a, asNext: false, readAt: at(3), now: at(4))
        q.assign(b, asNext: true, readAt: at(5), now: at(5))
        XCTAssertEqual(q.observe(.toDestination, minutes: 5, at: at(5)), .none)
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(9)), .none)
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 8, at: at(13)), .tripStarted(a))
    }

    /// Fixou a atual já dentro da viagem dela: a viagem começou depois da oferta, então é dela.
    func testPinningCurrentLateStillFollowsItsTrip() {
        var q = DestinationQueue()
        _ = q.observe(.toDestination, minutes: 9, at: at(8))
        q.assign(a, asNext: false, readAt: at(0), now: at(9))
        XCTAssertEqual(q.observe(.toDestination, minutes: 7, at: at(10)), .tripStarted(a))
    }

    func testUnpinnedCurrentStillPromotesNext() {
        var q = DestinationQueue()
        _ = q.observe(.toDestination, minutes: 9, at: at(0))
        q.assign(b, asNext: true, readAt: at(2), now: at(2))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(9)), .advanced(from: nil, to: b))
    }

    /// Sem viagem vista antes, "Encontro com" pode ser o embarque de uma corrida que ninguém fixou.
    func testPickupWithoutTripEvidenceDoesNotPromote() {
        var q = DestinationQueue()
        q.assign(b, asNext: true, readAt: at(0), now: at(0))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(1)), .none)
        XCTAssertEqual(q.next, b)
        XCTAssertNil(q.current)
    }

    func testStaleTripEvidenceDoesNotPromoteUnpinnedRide() {
        var q = DestinationQueue()
        _ = q.observe(.toDestination, minutes: 9, at: at(0))
        q.assign(b, asNext: true, readAt: at(50), now: at(50))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(51)), .none)
        XCTAssertEqual(q.next, b)
    }

    func testEndWithoutNextKeepsRideAsPrevious() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toPickup, minutes: 2, at: at(2))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(20)), .ended(a))
        XCTAssertNil(q.current)
        XCTAssertEqual(q.previous, a)
    }

    // MARK: Viagem que o app não viu começar

    /// B aceita com a viagem X em andamento, sem o app saber de X. O embarque de B não pode encerrar B.
    func testScreenAcceptDuringUnseenTripKeepsRide() {
        var q = DestinationQueue()
        XCTAssertTrue(q.acceptedOnScreen(b, readAt: at(1), at: at(1)))
        XCTAssertEqual(q.observe(.toDestination, minutes: 5, at: at(2)), .none, "viagem de X")
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(8)), .none)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(12)), .tripStarted(b))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(22)), .ended(b))
    }

    /// O mesmo com o toque em "Fixar atual".
    func testManualPinDuringUnseenTripKeepsRide() {
        var q = DestinationQueue()
        q.assign(b, asNext: false, readAt: at(1), now: at(1))
        _ = q.observe(.toDestination, minutes: 5, at: at(2))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(8)), .none)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(12)), .tripStarted(b))
    }

    /// Fixada à mão, depois o cartão de aceite: a viagem de X que já tinha sido atribuída a ela é descartada.
    func testAcceptAfterManualPinDropsForeignTrip() {
        var q = DestinationQueue()
        q.assign(b, asNext: false, readAt: at(1), now: at(1))
        _ = q.observe(.toDestination, minutes: 5, at: at(2))
        q.acceptedOnScreen(b, readAt: at(1), at: at(3))
        XCTAssertEqual(q.observe(.toDestination, minutes: 4, at: at(4)), .none)
        XCTAssertNil(q.detail(b)?.tripStartedAt)
    }

    /// Captura fora do ar durante todo o embarque de B. Ninguém pode adivinhar qual é a atual.
    func testLongGapAsksInsteadOfPromoting() throws {
        func gap() -> DestinationQueue {
            var q = DestinationQueue()
            q.assign(a, asNext: false, readAt: at(0), now: at(0))
            _ = q.observe(.toPickup, minutes: 1, at: at(4))
            _ = q.observe(.toDestination, minutes: 9, at: at(5))
            q.assign(b, asNext: true, readAt: at(6), now: at(6))
            XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(40)), .none)
            XCTAssertTrue(q.needsCheck)
            XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(50)), .none)
            return q
        }
        var q = try relaunch(gap())
        XCTAssertTrue(q.needsCheck, "sobrevive a reinício")
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        q.confirmNext(now: at(51))
        XCTAssertFalse(q.needsCheck)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(52)), .none)

        q = gap()
        q.confirmCurrent(now: at(51))
        XCTAssertFalse(q.needsCheck)
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(52)), .none)
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        _ = q.observe(.toDestination, minutes: 9, at: at(55))
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(65)), .advanced(from: a, to: b))
    }

    /// Queda menor que 30 min, mas a viagem na tela não pode ser mais a de A.
    func testShorterGapWithDifferentTripAsks() {
        func queue() -> DestinationQueue {
            var q = DestinationQueue()
            q.assign(a, asNext: false, readAt: at(0), now: at(0))
            _ = q.observe(.toDestination, minutes: 4, at: at(5))
            q.assign(b, asNext: true, readAt: at(6), now: at(6))
            return q
        }
        var more = queue()
        _ = more.observe(.toDestination, minutes: 12, at: at(20))
        XCTAssertTrue(more.needsCheck, "faltavam 4 min e agora faltam 12")
        var late = queue()
        _ = late.observe(.toDestination, minutes: 3, at: at(25))
        XCTAssertTrue(late.needsCheck, "A devia ter acabado há muito tempo")
        var same = queue()
        _ = same.observe(.toDestination, minutes: 1, at: at(10))
        XCTAssertFalse(same.needsCheck)
        XCTAssertEqual(same.observe(.toPickup, minutes: 4, at: at(12)), .advanced(from: a, to: b))
    }

    /// Aceite de A lido, embarque de A perdido, B na fila. O "Encontro com" pode já ser o de B.
    func testLostPickupOfScreenAcceptAsks() {
        var q = DestinationQueue()
        q.acceptedOnScreen(a, readAt: at(1), at: at(1))
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(6)), .none)
        q.acceptedOnScreen(b, readAt: at(8), at: at(8))
        XCTAssertEqual(q.next, b)
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(15)), .none)
        XCTAssertTrue(q.needsCheck)
        q.confirmNext(now: at(16))
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(17)), .none)
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(20)), .tripStarted(b))
    }

    /// Com o embarque visto, a próxima que entra depois não gera pergunta.
    func testSeenPickupClearsDoubt() {
        var q = DestinationQueue()
        q.acceptedOnScreen(a, readAt: at(1), at: at(1))
        _ = q.observe(.toDestination, minutes: 2, at: at(2))        // viagem de X
        _ = q.observe(.toPickup, minutes: 4, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        _ = q.observe(.toPickup, minutes: 3, at: at(7))
        XCTAssertFalse(q.needsCheck)
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(9)), .tripStarted(a))
    }

    /// A em viagem, B na fila e uma queda longa. A tela ainda mostra um "Destino de".
    private func unsureInTrip() -> DestinationQueue {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        _ = q.observe(.toDestination, minutes: 9, at: at(40))
        XCTAssertTrue(q.needsCheck)
        return q
    }

    /// "Já é a próxima" e a viagem de B segue na tela: quando ela acaba, B encerra.
    func testConfirmedTripEndsNormally() {
        var q = unsureInTrip()
        q.confirmNext(now: at(41))
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 7, at: at(42)), .tripStarted(b))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(50)), .ended(b))
    }

    /// A acabou sem resposta à pergunta. Por qualquer dos três botões, o "Encontro com" seguinte é o embarque de B.
    func testNextStaysCurrentAtItsOwnPickupAfterGap() {
        let buttons: [(String, (inout DestinationQueue) -> Void)] = [
            ("Já é a próxima", { $0.confirmNext(now: self.at(45)) }),
            ("Tornar atual", { $0.advance(now: self.at(45)) }),
            ("Encerrar", { $0.close(.finished, now: self.at(45)) })
        ]
        for (name, press) in buttons {
            var q = unsureInTrip()
            press(&q)
            XCTAssertEqual(q.current, b, name)
            XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(46)), .none, name)
            XCTAssertEqual(q.current, b, name)
            XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(52)), .tripStarted(b), name)
            XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(62)), .ended(b), name)
        }
    }

    /// "Já é a próxima" tocado um pouco antes de A acabar: B não encerra no próprio embarque nem passa a vez para C.
    func testEarlyAnswerDoesNotEndNextRide() {
        var q = unsureInTrip()
        q.confirmNext(now: at(45))
        _ = q.observe(.toDestination, minutes: 1, at: at(46))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(47)), .none)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.observe(.toDestination, minutes: 9, at: at(52)), .tripStarted(b))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(62)), .ended(b))

        q = unsureInTrip()
        q.confirmNext(now: at(45))
        _ = q.observe(.toDestination, minutes: 1, at: at(46))
        q.assign(c, asNext: true, readAt: at(46), now: at(46))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(47)), .none)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.next, c)
        XCTAssertTrue(q.needsCheck)
    }

    /// "Tornar atual" um pouco antes de A acabar: o resto da viagem de A não conta como viagem de B.
    func testLeftoverTripOfPreviousRideIsNotTheNextOne() {
        var q = unsureInTrip()
        q.advance(now: at(45))
        XCTAssertEqual(q.observe(.toDestination, minutes: 1, at: at(46)), .none)
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(48)), .none)
        XCTAssertEqual(q.current, b)
    }

    func testDetailWithoutNewFieldsKeepsCorrection() throws {
        let saved = Data("{\"current\":\"\(a.uuidString)\",\"details\":{\"\(a.uuidString)\":{\"source\":\"driver\",\"waitsForPickup\":false,\"correctedDestination\":\"R. Nova, 2\"}}}".utf8)
        let q = try JSONDecoder().decode(DestinationQueue.self, from: saved)
        XCTAssertEqual(q.detail(a)?.correctedDestination, "R. Nova, 2")
    }

    func testShortGapStillPromotes() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 25, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(30)), .advanced(from: a, to: b))
        XCTAssertFalse(q.needsCheck)
    }

    /// Refixar A em vez de tocar em Desfazer: a viagem antiga dela não pode derrubá-la.
    func testRepinningFinishedRideStartsClean() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        _ = q.observe(.toPickup, minutes: 4, at: at(10))
        XCTAssertEqual(q.current, b)
        q.assign(a, asNext: false, readAt: at(0), now: at(11))
        XCTAssertEqual(q.slots.replaced, b, "B continua consultável")
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(12)), .none)
        XCTAssertEqual(q.current, a)
    }

    /// Tocou em "Fixar próxima" na oferta errada e a atual terminou depois. B ainda está à mão.
    func testReplacedNextSurvivesAutomaticAdvance() throws {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.assign(b, asNext: true, readAt: at(6), now: at(6))
        q.assign(c, asNext: true, readAt: at(7), now: at(7))
        XCTAssertEqual(q.observe(.toPickup, minutes: 4, at: at(10)), .advanced(from: a, to: c))
        q = try relaunch(q)
        XCTAssertEqual(q.slots.replaced, b)
        XCTAssertEqual(q.previous, a)
        q.assign(b, asNext: false, readAt: at(6), now: at(11))
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.slots.replaced, c)
        q.prune(lifetime: 3_600, now: at(67.5))
        XCTAssertNil(q.slots.replaced, "a trocada também vence")
    }

    /// Minutos do embarque não valem como tempo restante da viagem.
    func testMinutesDoNotLeakBetweenStages() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toPickup, minutes: 1, at: at(4))
        _ = q.observe(.toDestination, minutes: nil, at: at(5))
        XCTAssertNil(q.stageMinutes)
        XCTAssertEqual(q.detail(a)?.tripStartSeen, true)
        _ = q.observe(.toDestination, minutes: 7, at: at(6))
        _ = q.observe(.toDestination, minutes: nil, at: at(7))
        XCTAssertEqual(q.stageMinutes, 7)
    }

    // MARK: Mesma corrida

    func testSameRideNeedsPickupAndStreet() {
        func offer(_ pickup: Double, _ trip: Double, _ to: String?) -> ParsedOffer {
            var o = ParsedOffer(fare: 7.02, pickupKm: pickup, tripKm: trip, pickupMin: 4, tripMin: 9)
            o.destinationAddress = to
            return o
        }
        let ride = offer(1.1, 3.2, "R. Exemplo B, 10, Bairro, Rio de Janeiro")
        XCTAssertTrue(ride.isSameRide(as: offer(1.1, 3.2, "Rua Exêmplo B, 10, Bairro, Rio de Janeiro")))
        XCTAssertTrue(ride.isSameRide(as: offer(1.1, 3.2, nil)), "destino não lido não prova diferença")
        XCTAssertFalse(ride.isSameRide(as: offer(2.0, 3.3, "R. Exemplo B, 10, Bairro, Rio de Janeiro")), "outra busca")
        XCTAssertFalse(ride.isSameRide(as: offer(1.1, 3.2, "R. Exemplo C, 10, Bairro, Rio de Janeiro")), "outra rua")
        XCTAssertFalse(ride.isSameRide(as: offer(1.1, 3.2, "R. Exemplo B, 20, Bairro, Rio de Janeiro")), "outro número")
        let misread = offer(1.1, 3.2, "R. Exempl0 B, 10, Bairro, Rio de Janeiro")
        XCTAssertFalse(ride.isSameRide(as: misread))
        XCTAssertTrue(ride.isReread(of: misread), "uma letra trocada")
        XCTAssertFalse(ride.isReread(of: offer(1.1, 3.2, "R. Ezempl0 B, 10, Bairro, Rio de Janeiro")), "duas letras")
        XCTAssertFalse(ride.isReread(of: offer(1.1, 3.2, "R. Exemplo C, 10, Bairro, Rio de Janeiro")), "palavra curta")
        XCTAssertFalse(ride.isReread(of: offer(1.1, 3.2, "R. Exempl0 B, 11, Bairro, Rio de Janeiro")), "outro número")
    }

    // MARK: Aceite lido na tela

    func testScreenAcceptFillsOnlyEmptySlots() {
        var q = DestinationQueue()
        XCTAssertTrue(q.acceptedOnScreen(a, readAt: at(0), at: at(0)))
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.detail(a)?.source, .screen)
        XCTAssertTrue(q.acceptedOnScreen(b, readAt: at(5), at: at(5)))
        XCTAssertEqual(q.next, b)
        XCTAssertFalse(q.acceptedOnScreen(c, readAt: at(6), at: at(6)))
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b, "aceite lido nunca troca o que está guardado")
        XCTAssertEqual(q.suggestion, .init(id: c, at: at(6), seenOnScreen: true))
    }

    func testScreenAcceptDuringUnpinnedTripGoesToNext() {
        var q = DestinationQueue()
        _ = q.observe(.toDestination, minutes: 9, at: at(0))
        q.acceptedOnScreen(b, readAt: at(1), at: at(1))
        XCTAssertNil(q.current)
        XCTAssertEqual(q.next, b)
    }

    func testScreenAcceptOfPinnedRideOnlyRecordsTime() {
        var q = DestinationQueue()
        q.assign(a, asNext: true, readAt: at(0), now: at(0))
        XCTAssertFalse(q.acceptedOnScreen(a, readAt: at(0), at: at(1)))
        XCTAssertEqual(q.next, a)
        XCTAssertEqual(q.detail(a)?.acceptedAt, at(1))
        XCTAssertEqual(q.detail(a)?.source, .driver)
    }

    func testLikelyAcceptedNeedsASingleMatch() {
        let offers: [DestinationQueue.Candidate] = [.init(id: a, readAt: at(0), pickupKm: 1.1),
                                                    .init(id: b, readAt: at(0.5), pickupKm: 3.4)]
        XCTAssertEqual(DestinationQueue.likelyAccepted(offers, remainingKm: 3.2, now: at(1)), b)
        XCTAssertNil(DestinationQueue.likelyAccepted(offers, remainingKm: 6, now: at(1)))
        XCTAssertNil(DestinationQueue.likelyAccepted(offers, remainingKm: nil, now: at(1)))
        XCTAssertNil(DestinationQueue.likelyAccepted(offers, remainingKm: 3.2, now: at(5)), "oferta velha")
        XCTAssertNil(DestinationQueue.likelyAccepted(offers + [.init(id: c, readAt: at(0.8), pickupKm: 3.5)],
                                                     remainingKm: 3.2, now: at(1)), "duas parecidas não provam nada")
    }

    /// Desfazer um aceite que entrou como próxima não mexe na viagem atual.
    func testUndoOfScreenAcceptKeepsTripEvidence() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        _ = q.observe(.toDestination, minutes: 9, at: at(5))
        q.acceptedOnScreen(c, readAt: at(6), at: at(6))
        q.undo()
        XCTAssertNil(q.next)
        q.assign(b, asNext: true, readAt: at(7), now: at(7))
        XCTAssertEqual(q.observe(.toPickup, minutes: 3, at: at(10)), .advanced(from: a, to: b))
    }

    // MARK: Gravação

    func testLegacySavedPinsSurviveUpdate() throws {
        let old = Data("{\"current\":\"\(a.uuidString)\",\"next\":\"\(b.uuidString)\"}".utf8)
        let q = try JSONDecoder().decode(DestinationQueue.self, from: old)
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.next, b)
        var aging = q
        aging.prune(lifetime: 3_600, now: at(0))
        XCTAssertEqual(aging.current, a)
        aging.prune(lifetime: 3_600, now: at(61))
        XCTAssertNil(aging.current, "fixada sem data também vence")
        let damaged = Data("{\"current\":\"\(a.uuidString)\",\"details\":7,\"stage\":\"nova\"}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(DestinationQueue.self, from: damaged).current, a)
    }

    func testPruneDropsOnlyExpired() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        q.assign(b, asNext: true, readAt: at(100), now: at(100))
        q.correctDestination("R. Nova, 2", for: a)
        q.prune(lifetime: 3 * 3_600, now: at(181))
        XCTAssertNil(q.current)
        XCTAssertEqual(q.next, b)
        XCTAssertNil(q.detail(a), "endereço corrigido sai junto com a corrida")
        XCTAssertFalse(q.canUndo)
    }

    func testCorrectedDestinationSurvivesRelaunchAndCanBeCleared() throws {
        var q = DestinationQueue()
        q.assign(b, asNext: true, readAt: at(0), now: at(0))
        q.correctDestination("  R. Nova, 2, Bairro, Rio de Janeiro ", for: b)
        q = try relaunch(q)
        q.advance(now: at(1))
        XCTAssertEqual(q.detail(b)?.correctedDestination, "R. Nova, 2, Bairro, Rio de Janeiro")
        q.correctDestination("", for: b)
        XCTAssertNil(q.detail(b)?.correctedDestination)
        q.correctDestination("R. X, 1", for: c)          // fora da fila
        XCTAssertNil(q.detail(c))
    }

    func testCancelledNextLeavesCurrentAlone() {
        var q = DestinationQueue()
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        q.assign(b, asNext: true, readAt: at(1), now: at(1))
        q.removeNext()
        XCTAssertEqual(q.current, a)
        XCTAssertNil(q.next)
        q.undo()
        XCTAssertEqual(q.next, b)
        q.close(.cancelled, now: at(2))
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.previous, a)
        XCTAssertEqual(q.slots.ending, .cancelled)
    }

    // MARK: Filtro e estado

    func testStageNeedsTwoReadings() {
        var f = StageFilter()
        XCTAssertFalse(f.confirm(.toPickup, at: t0))
        XCTAssertFalse(f.confirm(.toPickup, at: t0.addingTimeInterval(1.5)), "perto demais")
        XCTAssertTrue(f.confirm(.toPickup, at: t0.addingTimeInterval(3)))
        XCTAssertFalse(f.confirm(.toDestination, at: t0.addingTimeInterval(5)), "leitura solta")
        XCTAssertFalse(f.confirm(.toPickup, at: t0.addingTimeInterval(7)))
        XCTAssertFalse(f.confirm(.toPickup, at: t0.addingTimeInterval(60)), "longe demais")
    }

    func testPhases() {
        var q = DestinationQueue()
        func phase(_ r: NavigationReading?, offer: Date? = nil) -> RidePhase {
            .resolve(queue: q, reading: r, readingAt: r == nil ? nil : at(0), lastOfferAt: offer, now: at(0.5))
        }
        let trip = NavigationReading(stage: .toDestination, minutes: 5, km: 2)
        XCTAssertEqual(phase(nil), .available)
        XCTAssertEqual(phase(nil, offer: at(0)), .offerReceived)
        XCTAssertEqual(phase(.init(stage: .toPickup, minutes: 5, km: 2)), .toPickup)
        XCTAssertEqual(phase(.init(stage: .toPickup, minutes: 1, km: 0.1)), .nearPickup)
        XCTAssertEqual(phase(trip), .inTrip)
        XCTAssertEqual(phase(trip, offer: at(0)), .nextOffered)
        q.suggest(c, at: at(0))
        XCTAssertEqual(phase(nil), .possiblyAccepted)
        q.assign(b, asNext: true, readAt: at(0), now: at(0))
        XCTAssertEqual(phase(trip), .nextConfirmed)
        q.dismissSuggestion()
        q.advance(now: at(0))
        XCTAssertEqual(phase(nil), .accepted)
        q.close(.finished, now: at(0))
        XCTAssertEqual(phase(nil), .ended)
        XCTAssertEqual(phase(trip), .ended, "o painel lido antes de encerrar era da corrida que saiu")
        XCTAssertEqual(RidePhase.resolve(queue: q, reading: trip, readingAt: at(1), lastOfferAt: nil, now: at(1)), .inTrip)
    }

    /// A sugestão nasce da leitura do embarque, então a própria leitura não pode escondê-la.
    func testPossibleAcceptShowsOverPickupPanel() {
        var q = DestinationQueue()
        q.suggest(c, at: at(0))
        let reading = NavigationReading(stage: .toPickup, minutes: 5, km: 2)
        XCTAssertEqual(RidePhase.resolve(queue: q, reading: reading, readingAt: at(0), lastOfferAt: nil, now: at(0.5)), .possiblyAccepted)
        q.assign(a, asNext: false, readAt: at(0), now: at(0))
        XCTAssertEqual(RidePhase.resolve(queue: q, reading: reading, readingAt: at(0), lastOfferAt: nil, now: at(0.5)), .toPickup)
    }
}

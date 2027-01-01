import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// O motorista aperta X numa oferta, a Uber manda a mesma de novo e ela aparecia calada por até 60 s (30/12/2026).
final class RecentOffersTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_798_600_000)
    private let map = ["Fique offline", "Procurando viagens"]
    private let card = ["Moto", "R$ 10,07", "Est. de R$1,44/km", "5 min • 1.6 km", "R. Exemplo A, 1, Bairro",
                        "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Aceitar"]
    private var other: [String] { card.map { $0 == "R$ 10,07" ? "R$ 10,20" : $0 == "12 minutos • 5.4 km" ? "12 minutos • 5.5 km" : $0 } }

    /// Uma leitura a cada `step` segundos. Devolve o que saiu em cada cartão lido por inteiro.
    private func run(_ frames: [[String]], step: TimeInterval = 4, accepted: Set<Int> = [], late: Set<Int> = []) -> [RecentOffers.Verdict] {
        var memory = RecentOffers()
        return frames.enumerated().compactMap { index, lines in
            guard let offer = OfferParser.parse(lines: lines) else {
                if !late.contains(index) { memory.missed(lines: lines) }
                return nil
            }
            return memory.observe(offer, lines: lines, button: OfferParser.uberButton(in: lines),
                                  accepted: accepted.contains(index) || NavigationParser.mentionsAccepted(lines),
                                  counts: !late.contains(index), at: start.addingTimeInterval(Double(index) * step))
        }
    }

    func testOfferThatLeftTheScreenAndCameBackAlertsAgain() {
        XCTAssertEqual(run([card, card, map, map, card, card]), [.deliver, .repeated, .returned, .repeated])
        // Outra oferta no meio também prova que a primeira saiu.
        XCTAssertEqual(run([card, other, other, card]), [.deliver, .deliver, .repeated, .returned])
        // Duas voltas, dois avisos.
        XCTAssertEqual(run([card, map, map, card, map, map, card]), [.deliver, .returned, .returned])
    }

    /// Outra ponta: o cartão que continua na tela não avisa em dobro.
    func testCardStillOnScreenStaysQuiet() {
        XCTAssertEqual(run([card, card, card, card]), [.deliver, .repeated, .repeated, .repeated])
        XCTAssertEqual(run([card, map, card], step: 6), [.deliver, .repeated], "um quadro só pode ser animação")
        // Cartão lido pela metade ainda mostra a tarifa.
        let half = ["Moto", "R$ 10,07", "Aceitar"], noSign = ["Moto", "S 10,07"]
        XCTAssertEqual(run([card, half, half, noSign, half, card], step: 6), [.deliver, .repeated])
        // Leitura vazia não diz nada.
        XCTAssertEqual(run([card, [], [], [], card]), [.deliver, .repeated])
        // Quadro atrasado não prova o que está na tela.
        XCTAssertEqual(run([card, map, map, card], late: [1, 2]), [.deliver, .repeated])
    }

    /// A volta quase nunca começa com o cartão inteiro: a animação e o OCR entregam pedaços dele antes.
    func testPartialReadingDoesNotEraseTheReturn() {
        let half = ["Moto", "R$ 10,07"]
        XCTAssertEqual(run([card, map, map, map, half, card, card]), [.deliver, .returned, .repeated])
        let sliding = card + ["3 min • 0.9 km"]
        XCTAssertNil(OfferParser.parse(lines: sliding))
        XCTAssertEqual(run([card, map, map, map, sliding, card, card]), [.deliver, .returned, .repeated])
        // Pedaço lido durante a espera do intervalo.
        XCTAssertEqual(run([card, map, map, card, half, card, card], step: 2), [.deliver, .repeated, .returned, .repeated])
    }

    /// Central, Ajustes ou aviso do próprio app por cima do cartão: a tela da Uber está escondida, não mudou.
    func testOwnNoticeOverTheCardIsNotAbsence() {
        let center = ["Central de Notificações", "Líquido/h 21,30, lucro 7,10", "Destino final: R. Exemplo B, 2"]
        XCTAssertEqual(run([card, card, center, center, card, center, center, card]), [.deliver, .repeated, .repeated, .repeated])
    }

    /// Tarifa mal lida com o cartão parado: o botão, o R$/km ou a mesma distância dizem que ele continua lá.
    func testMisreadFareIsNotAbsence() {
        let letters = card.map { $0 == "R$ 10,07" ? "R$ 1O,O7" : $0 }
        XCTAssertNil(OfferParser.parse(lines: letters))
        XCTAssertEqual(run([card, letters, letters, card], step: 6), [.deliver, .repeated])
        XCTAssertEqual(run([card, letters.filter { $0 != "Aceitar" }, letters.filter { $0 != "Aceitar" }, card], step: 6), [.deliver, .repeated])
        let digit = card.map { $0 == "R$ 10,07" ? "R$ 10,01" : $0 }
        XCTAssertEqual(run([card, digit, digit, card], step: 6), [.deliver, .deliver, .repeated, .repeated])
    }

    /// Cartão da 99, sem "/km": o botão é o único sinal de que ele continua na tela.
    func testDeliveryCardWithUnreadableFareIsStillThere() {
        let food = ["Entrega Food", "R$9,09", "Distância total 5,8 km", "Loja Exemplo", "Aceitar pedido"]
        let blurred = food.map { $0 == "R$9,09" ? "R$ g,09" : $0 }
        XCTAssertNil(OfferParser.parse(lines: blurred))
        XCTAssertEqual(run([food, blurred, blurred, food], step: 6), [.deliver, .repeated])
    }

    /// Lista com outras ofertas: botão e R$/km são delas, e a primeira saiu. Layout suposto, nunca lido.
    func testListOfOtherOffersProvesTheFirstLeft() {
        let list = ["Caso você não tenha visto", "R$ 8,40", "Est. de R$1,60/km", "Tenho interesse",
                    "R$ 12,30", "Est. de R$1,50/km", "Tenho interesse"]
        XCTAssertNil(OfferParser.parse(lines: list))
        XCTAssertEqual(run([card, list, list, list, card, card]), [.deliver, .returned, .repeated])
        // Com a própria oferta na lista, ela não saiu.
        let withCard = list + ["R$ 10,07", "Tenho interesse"]
        XCTAssertEqual(run([card, withCard, withCard, withCard, card]), [.deliver, .repeated])
    }

    /// Quadro atrasado do cartão antigo não prova que ele voltou, nem apaga a saída já vista.
    func testLateCardFrameIsNotAReturn() {
        XCTAssertEqual(run([card, map, map, card, card], late: [3]), [.deliver, .repeated, .returned])
    }

    /// Voltou rápido demais: espera o intervalo, e o aviso sai na leitura seguinte sem se perder.
    func testQuickReturnWaitsForTheGap() {
        XCTAssertEqual(run([card, map, map, card, card, card, card], step: 2),
                       [.deliver, .repeated, .repeated, .returned, .repeated])
    }

    /// "Viagem encontrada" repete os números da oferta aceita. Não é chamada nova.
    func testAcceptedCardIsNotAReturn() {
        XCTAssertEqual(run([card, map, map, card, card], accepted: [3, 4]), [.deliver, .repeated, .repeated])
        // O OCR pode perder um dos dois textos do cartão de aceite.
        let base = card.filter { $0 != "Aceitar" }
        XCTAssertEqual(run([card, map, map, ["Viagem encontrada"] + base]), [.deliver, .repeated])
        XCTAssertEqual(run([card, map, map, base + ["Iniciar navegação"]]), [.deliver, .repeated])
    }

    func testRadarButtonRuleIsKept() {
        let interest = card.map { $0 == "Aceitar" ? "Tenho interesse" : $0 }
        XCTAssertEqual(run([interest, card, card], step: 1), [.deliver, .turnedIntoAccept, .repeated])
        XCTAssertEqual(run([card, interest, card], step: 1), [.deliver, .repeated, .repeated])
        XCTAssertEqual(run([interest, map, map, interest]), [.deliver, .returned])
    }

    func testSameCardAfterTheWindowIsDeliveredAsBefore() {
        XCTAssertEqual(run([card, card], step: 61), [.deliver, .deliver])
    }

    func testFareStillMentioned() {
        XCTAssertTrue(OfferParser.mentions(fare: 10.07, in: ["Total 10,07"]))
        XCTAssertTrue(OfferParser.mentions(fare: 8, in: ["R$ 8"]))
        XCTAssertTrue(OfferParser.mentions(fare: 10, in: ["RS 10"]))
        XCTAssertFalse(OfferParser.mentions(fare: 8, in: ["8 min • 1.6 km"]))
        XCTAssertFalse(OfferParser.mentions(fare: 10.07, in: ["R$ 110,07", "10.071"]))
    }
}

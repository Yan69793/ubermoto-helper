import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Estrutura dos textos REAIS lidos no iPhone entre 07/12 e 14/12/2026. Nomes, ruas e valores são inventados.
final class NavigationParserTests: XCTestCase {

    /// Aviso de outro app com valor em reais no alto e o painel do Uber embaixo. Virava oferta de R$ 26.
    static let pickupPanel = ["23:34", "82", "Lembrete", "Assinatura - R$ 26,...", "Amanhã", "Vire à direita", "300 m",
                              "Rua Exemplo", "Parque Exemplo", "8 min", "3,2 km", "Encontro com Fulana"]
    static let tripPanel = ["22:04", "R$ 4", "Faça uma curva", "450 m suave à esquerda", "Rua Exemplo", "9 min", "5,9 km",
                            "Destino de Fulano"]

    static let accepted = ["18:30", "Viagem encontrada", "• Moto", "R$ 7,02", "Est. de R$1,63/km",
                           "4 min • 1.1 km", "Rua Exemplo A, Bairro, Rio de", "Janeiro", "4,89 (1478)", "Verificado",
                           "9 minutos • 3.2 km", "R. Exemplo B, 1, Bairro, Rio de", "Janeiro", "Iniciar navegação"]

    func testPanelsGiveStageTimeAndDistance() {
        XCTAssertEqual(NavigationParser.read(Self.pickupPanel), NavigationReading(stage: .toPickup, minutes: 8, km: 3.2))
        XCTAssertEqual(NavigationParser.read(Self.tripPanel), NavigationReading(stage: .toDestination, minutes: 9, km: 5.9))
    }

    func testPanelVariants() {
        XCTAssertEqual(NavigationParser.read(["1 min", "x 0,4 km", "Encontro com Fulana"]),
                       NavigationReading(stage: .toPickup, minutes: 1, km: 0.4))
        XCTAssertEqual(NavigationParser.read(["150 m", "1 min", "Destino de Fulano"]),
                       NavigationReading(stage: .toDestination, minutes: 1, km: 0.15))
        XCTAssertEqual(NavigationParser.read(["1 h 5 min", "42 km", "Destino de Fulano"]),
                       NavigationReading(stage: .toDestination, minutes: 65, km: 42))
        XCTAssertEqual(NavigationParser.read(["12 min • 5,1 km", "Destino de Fulano"]),
                       NavigationReading(stage: .toDestination, minutes: 12, km: 5.1))
    }

    /// Prova de duas pontas: o painel deixa de ser oferta e a oferta continua sendo.
    func testNavigationPanelIsNotAnOffer() {
        for panel in [Self.pickupPanel, Self.tripPanel] {
            var reason: String?
            XCTAssertNil(OfferParser.parse(lines: panel, rejection: &reason))
            XCTAssertEqual(reason, "tela de navegação")
        }
        XCTAssertNotNil(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
    }

    /// Cartão por cima do painel: vale a oferta.
    func testOfferOverPanelIsStillRead() throws {
        let lines = OfferParserTests.realUberMotoCard + ["8 min", "3,2 km", "Encontro com Fulana"]
        XCTAssertNil(NavigationParser.read(lines))
        XCTAssertEqual(OfferParser.parse(lines: lines), OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
        XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: lines)).fare, 7.02, accuracy: 0.001)
        // Sem painel embaixo, uma terceira distância continua sendo tela em transição.
        XCTAssertNil(OfferParser.parse(lines: OfferParserTests.realUberMotoCard + ["8 min", "3,2 km"]))
    }

    func testTextWithoutPanelIsNotNavigation() {
        XCTAssertNil(NavigationParser.read(["Destino de Fulano"]))                   // sem tempo nem distância
        XCTAssertNil(NavigationParser.read(["8 min", "3,2 km", "Rua Encontro com Deus"]))
        XCTAssertNil(NavigationParser.read(["Destino final: R. Exemplo, 1", "8 min", "3,2 km"]))
        XCTAssertNil(NavigationParser.read([]))
    }

    func testAcceptedCardNeedsBothTexts() {
        XCTAssertTrue(NavigationParser.isAcceptedCard(Self.accepted))
        XCTAssertFalse(NavigationParser.isAcceptedCard(OfferParserTests.realUberMotoCard))
        XCTAssertFalse(NavigationParser.isAcceptedCard(["Viagem encontrada", "R$ 7,02"]))
        XCTAssertFalse(NavigationParser.isAcceptedCard(Self.accepted + ["Aceitar"]))
    }

    func testAcceptedCardKeepsFullDestination() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.accepted))
        XCTAssertEqual(offer.destinationAddress, "R. Exemplo B, 1, Bairro, Rio de Janeiro")
    }

    /// Nome, rua e valor não passam. Só a moldura da frase.
    func testVocabularyNeverKeepsPersonalText() {
        let phrases = ScreenVocabulary.phrases(in: [
            "Aguardando Fulana de Tal", "Próxima viagem", "Entregar em Rua Secreta, 120", "Retirada no Mercado Beltrano",
            "R$ 12,50", "Rua Qualquer, 10", "Encontro com Fulana",
        ])
        XCTAssertTrue(phrases.contains("próxima viagem"))
        XCTAssertTrue(phrases.contains("aguardando … de …"))
        for secret in ["fulana", "tal", "secreta", "120", "mercado", "beltrano", "qualquer", "12"] {
            XCTAssertFalse(phrases.contains { $0.contains(secret) }, secret)
        }
    }

    func testMetricsCapDistinctPhrases() {
        var m = CaptureMetrics(day: "2026-12-15")
        for i in 0..<(CaptureMetrics.maxPhrases + 20) { m.record(.screenPhrase("frase \(i)")) }
        m.record(.screenPhrase("frase 0"))
        XCTAssertEqual(m.entries(.screenPhrase).count, CaptureMetrics.maxPhrases)
        XCTAssertEqual(m.entries(.screenPhrase).first?.count, 2)
    }
}

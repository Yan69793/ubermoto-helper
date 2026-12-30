import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// `realUberMotoCard` e `realNinetyNineFoodCard` vêm de print real. Os demais textos são SINTÉTICOS
/// (99 Moto de passageiro ainda não visto).
/// Adicionar texto real copiado da aba "Último texto lido (OCR)" conforme aparecerem capturas.
final class OfferParserTests: XCTestCase {

    /// Textos do OCR do iPhone (71 "Aceitar" e 9 "Tenho interesse" no histórico) e a forma colada, lida no PC.
    func testUberButton() {
        XCTAssertEqual(OfferParser.uberButton(in: Self.realUberMotoCard), .interest)
        XCTAssertEqual(OfferParser.uberButton(in: ["Moto", "Tenhointeresse"]), .interest)
        XCTAssertEqual(OfferParser.uberButton(in: ["Moto", "Exclusivo", "Aceitar"]), .accept)
        XCTAssertNil(OfferParser.uberButton(in: ["Tenho interesse", "Aceitar"]), "troca de cartão")
        for other in ["Aceitar pedido", "Deslize para aceitar o pedido", "Aceitei", "Rua Aceitar, 10, Bairro"] {
            XCTAssertNil(OfferParser.uberButton(in: ["R$ 7,02", other]), other)
        }
    }

    func testUberFormat() throws {
        let lines = ["UberMoto", "R$ 12,50", "★ 4,92", "4 min (1,2 km) de distância",
                     "Rua das Laranjeiras, 100", "Viagem de 15 min (6,3 km)", "Av. Atlântica, 1702", "Aceitar"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.fare, 12.50, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 1.2, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 6.3, accuracy: 0.001)
        XCTAssertEqual(offer.pickupMin, 4)
        XCTAssertEqual(offer.tripMin, 15)
    }

    func testNinetyNineFormat() throws {
        let lines = ["99Moto", "R$ 9,80", "Embarque", "1,5 km · 4 min", "Corrida", "8,2 km · 18 min"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.fare, 9.80, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 1.5, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 8.2, accuracy: 0.001)
        XCTAssertEqual(offer.tripMin, 18)
    }

    func testMetersAndBonusLineIgnored() throws {
        let lines = ["+R$ 2,00 incluído", "R$ 7,30", "3 min (800 m) de distância", "Viagem de 9 min (3,1 km)"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.fare, 7.30, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 0.8, accuracy: 0.001)
    }

    func testTotalIncludesPickupIsNotDoubleCounted() throws {
        let lines = ["R$ 14,00", "5 min (2,0 km) de distância", "Total 25 min (9,0 km)"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.pickupKm, 2.0, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 7.0, accuracy: 0.001)
        XCTAssertEqual(offer.tripMin, 20)
    }

    func testRejectsScreenWithoutOffer() {
        XCTAssertNil(OfferParser.parse(lines: ["Você está online", "Procurando viagens"]))
        XCTAssertNil(OfferParser.parse(lines: ["R$ 120,40", "Ganhos de hoje"]))           // sem distâncias
        XCTAssertNil(OfferParser.parse(lines: ["R$ 10,00", "Viagem de 15 min (6,3 km)"])) // só uma perna
    }

    /// Cartão REAL do Uber Moto (print de 07/12/2026). Endereços trocados por genéricos (dado de terceiro).
    static let realUberMotoCard = [
        "Bairro do Mapa", "14:11", "100", "Praça Exemplo", "Rótulo de", "Mapa",
        "Moto", "R$ 7,02", "Est. de R$1,63/km",
        "4 min • 1.1 km", "Rua Exemplo A, Bairro, Rio de", "Janeiro", "4,89 (1478)",
        "9 minutos • 3.2 km", "R. Exemplo B, 1, Bairro, Rio", "de Janeiro", "Tenho interesse",
    ]

    func testRealUberMotoCard() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard))
        XCTAssertEqual(offer.fare, 7.02, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)   // decimal com PONTO no Uber
        XCTAssertEqual(offer.tripKm, 3.2, accuracy: 0.001)
        XCTAssertEqual(offer.pickupMin, 4)
        XCTAssertEqual(offer.tripMin, 9)                       // "9 minutos"
        XCTAssertEqual(try XCTUnwrap(offer.platformPerKm), 1.63, accuracy: 0.001)
    }

    /// Se o OCR ler a tarifa errada (7,02 -> 1,02), o R$/km da Uber não bate e a oferta é descartada.
    func testMisreadIsRejectedByPlatformPerKm() {
        var lines = Self.realUberMotoCard
        lines[lines.firstIndex(of: "R$ 7,02")!] = "R$ 1,02"
        XCTAssertNil(OfferParser.parse(lines: lines))
    }

    /// Cartão REAL de 28/12 (números do banco, endereços trocados): o R$/km redondo vem sem casas.
    /// Antes a conferência era pulada nesse cartão, porque o leitor exigia vírgula.
    func testWholePlatformPerKmIsReadAndStillChecks() throws {
        let card = ["+R$ 2", "+R$ 3", "+R$ 8,50", "Moto", "R$ 17,61", "Est. de R$2/km", "+R$ 7,25 incluído",
                    "10 min • 4.8 km", "R. Exemplo A, 1, Bairro", "6 minutos • 4.0 km", "R. Exemplo B, 2, Bairro",
                    "Tenho interesse", "Próxima viagem: +R$ 7,25"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: card))
        XCTAssertEqual(offer.fare, 17.61, accuracy: 0.001)
        XCTAssertEqual(offer.destinationAddress, "R. Exemplo B, 2, Bairro")
        XCTAssertEqual(try XCTUnwrap(offer.platformPerKm), 2.0, accuracy: 0.001)
        // Com a conferência de volta, tarifa mal lida nesse cartão é descartada.
        var misread = card
        misread[misread.firstIndex(of: "R$ 17,61")!] = "R$ 11,61"
        XCTAssertNil(OfferParser.parse(lines: misread))
        // O formato com casas continua igual.
        XCTAssertEqual(OfferParser.extractPlatformPerKm(["Est. de R$2,40/km"]), 2.4)
        XCTAssertNil(OfferParser.extractPlatformPerKm(["R$ 17,61", "8.8 km"]))
        // Sem o rótulo "Est." o valor redondo não é o da Uber (achado do revisor, 29/12): promoção de outro app
        // em cima do cartão não pode derrubar uma oferta boa.
        XCTAssertNil(OfferParser.extractPlatformPerKm(["99: ganhe R$ 2 por km hoje"]))
        XCTAssertNil(OfferParser.extractPlatformPerKm(["Neste sábado R$ 3/km"]))
    }

    /// Valor por km de outro app em cima do cartão não é a conferência da Uber (achado do revisor, 29/12).
    func testPerKmFromAnotherAppAboveTheCardIsNotTheCheck() throws {
        let clean = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard))
        for top in ["99: ganhe R$ 2 por km hoje", "99: ganhe R$ 2,00 por km hoje", "Promoção R$ 1,50/km", "Est. R$ 3/km"] {
            var reason: String?
            XCTAssertEqual(OfferParser.parse(lines: [top] + Self.realUberMotoCard, rejection: &reason), clean, top)
            XCTAssertNil(reason, top)
            // Tarifa mal lida continua recusada, agora pelo número do próprio cartão.
            var misread = [top] + Self.realUberMotoCard
            misread[try XCTUnwrap(misread.firstIndex(of: "R$ 7,02"))] = "R$ 9,02"
            XCTAssertNil(OfferParser.parse(lines: misread), top)
        }
        // Um R$/km abaixo das pernas também não é o deste cartão. Aqui o da Uber veio acima da tarifa mal lida, e o de
        // baixo fecharia com ela (sondas do revisor).
        let swapped = ["Moto", "Est. de R$1,63/km", "R$ 9,02", "4 min • 1.1 km", "R. Exemplo A, 1, Bairro",
                       "9 minutos • 3.2 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        for below in ["Ganhe R$ 2,10/km", "Est. de R$2,10/km"] {
            XCTAssertNil(OfferParser.parse(lines: swapped + [below]), below)
        }
    }

    /// Aviso de outro app com valor em cima do cartão (29/12). O R$/km da Uber diz qual é a tarifa.
    func testMoneyFromAnotherAppAboveTheCardIsNotTheFare() throws {
        let clean = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard))
        // Com a escala do mapa ("200 m") entre o aviso e o cartão, antes sobravam três distâncias.
        for top in [["Pix recebido", "R$ 50,00"], ["Pix de R$ 50,00", "200 m"], ["R$ 12,00", "R$ 50,00"]] {
            var reason: String?
            let offer = OfferParser.parse(lines: top + Self.realUberMotoCard, rejection: &reason)
            XCTAssertEqual(offer, clean, "\(top)")
            XCTAssertNil(reason, "\(top)")
        }
        // Nenhum valor fecha com o R$/km: continua recusada, com o motivo da primeira tarifa.
        var wrong = ["Pix recebido", "R$ 50,00"] + Self.realUberMotoCard
        wrong[try XCTUnwrap(wrong.firstIndex(of: "R$ 7,02"))] = "R$ 9,02"
        var reason: String?
        XCTAssertNil(OfferParser.parse(lines: wrong, rejection: &reason))
        XCTAssertTrue(try XCTUnwrap(reason).hasPrefix("R$/km da Uber"), reason ?? "")
    }

    /// Aviso com valor perto da tarifa também fecha com o R$/km, por causa do arredondamento do km. Vale o valor logo
    /// acima do "Est." da Uber (achado da conversa com o DeepSeek, 29/12).
    func testCloseMoneyFromAnotherAppIsNotTheFare() throws {
        let legs = ["3 min • 0.8 km", "R. Exemplo A, 1, Bairro", "6 minutos • 2.2 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        for (notice, fare, perKm) in [("Pix recebido de R$ 10,00", "R$ 9,50", "Est. de R$3,17/km"),
                                      ("Pix recebido de R$ 9,90", "R$ 10,20", "Est. de R$3,40/km")] {
            for between in [[], ["Moto"]] {
                let card = ["Moto", fare] + between + [perKm] + legs
                let clean = try XCTUnwrap(OfferParser.parse(lines: card))
                var reason: String?
                XCTAssertEqual(OfferParser.parse(lines: [notice] + card, rejection: &reason), clean, notice)
                XCTAssertNil(reason, notice)
            }
        }
        // Um extra entre a tarifa e o "Est." não toma o lugar dela.
        let extra = try XCTUnwrap(OfferParser.parse(lines: ["R$ 9,50", "+R$ 7,25 incluído", "Est. de R$3,17/km"] + legs))
        XCTAssertEqual(extra.fare, 9.50, accuracy: 0.001)
    }

    /// Dois avisos de outros apps em cima do cartão, um com valor e outro com R$/km (achado do DeepSeek, 29/12).
    func testMoneyAndPerKmFromOtherAppsAboveTheCard() throws {
        let card = ["Moto", "R$ 10,07", "Est. de R$1,44/km", "5 min • 1.6 km", "R. Exemplo A, 1, Bairro",
                    "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        let clean = try XCTUnwrap(OfferParser.parse(lines: card))
        let promo = "99: ganhe R$ 1,50 por km hoje"
        // R$ 10,00 é perto da tarifa e também caberia na faixa da conferência.
        for pix in ["Pix recebido de R$ 50,00", "Pix recebido de R$ 10,00"] {
            for top in [[pix, promo], [promo, pix], [pix, "Est. Exemplo, 10", promo]] {
                var reason: String?
                XCTAssertEqual(OfferParser.parse(lines: top + card, rejection: &reason), clean, "\(top)")
                XCTAssertNil(reason, "\(top)")
                // Tarifa mal lida continua recusada.
                var misread = top + card
                misread[try XCTUnwrap(misread.firstIndex(of: "R$ 10,07"))] = "R$ 16,07"
                if pix.hasSuffix("50,00") { XCTAssertNil(OfferParser.parse(lines: misread), "\(top)") }
            }
        }
        // O "Est." da Uber acima da tarifa é de outro cartão, também quebrado em duas linhas: continua sem leitura.
        for other in [["Est. de R$1,50/km"], ["Est. de", "R$1,50/km"]] {
            XCTAssertNil(OfferParser.parse(lines: ["R$ 50,00"] + other + card), "\(other)")
        }
        // "Est." estragado pelo OCR, ou perdido, ainda é o R$/km de outro cartão (ressalva da revisão de 29/12).
        for other in ["R$1,50/km", "R$ 1,50 / km", "Est, de R$1,50/km", "Est . de R$1,50/km", "Est.: R$1,50/km"] {
            XCTAssertNil(OfferParser.parse(lines: ["R$ 50,00", other] + card), other)
        }
        // "Est." solto, sem o "de", não é rótulo do R$/km.
        XCTAssertEqual(OfferParser.parse(lines: ["R$ 50,00", "Est."] + card), clean)
    }

    /// Aviso de outro app com valor não vira tarifa quando o R$/km da Uber não prova qual é (30/12). Sem isso a corrida de
    /// R$ 10,07, que não vale, saía como R$ 50,00 e VALE. Aqui é melhor não ler do que dar o valor errado.
    func testMoneyFromAnotherAppWithoutProofIsNotRead() throws {
        let legs = ["5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        let unproven = "mais de um valor acima da corrida, sem R$/km da Uber que prove a tarifa"
        for pix in [["Pix de R$ 50,00"], ["Pix recebido", "R$ 50,00"]] {
            var reason: String?
            XCTAssertNil(OfferParser.parse(lines: pix + ["Moto", "R$ 10,07"] + legs, rejection: &reason), "\(pix)")
            XCTAssertEqual(reason, unproven)
            // Sem o aviso em cima, o mesmo cartão continua lido.
            XCTAssertEqual(OfferParser.parse(lines: ["Moto", "R$ 10,07"] + legs)?.fare, 10.07)
            // "Est." legível sem o "/km" ainda é a prova.
            for perKm in ["Est. de R$1,44", "Est de R$1,44/krn"] {
                XCTAssertEqual(OfferParser.parse(lines: pix + ["Moto", "R$ 10,07", perKm] + legs)?.fare, 10.07, "\(pix) \(perKm)")
                XCTAssertNil(OfferParser.parse(lines: pix + ["Moto", perKm] + legs), "tarifa perdida \(pix) \(perKm)")
            }
        }
    }

    /// Achados da revisão de 30/12: aviso com R$/km entre o "Est." e a primeira perna, e distância de aviso entre o Pix e a tarifa.
    func testNoticesInsideTheCardDoNotReplaceTheFare() throws {
        let legs = ["5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        for (value, perKm) in [("R$ 14,00", "R$ 2,00/km"), ("R$ 14,00", "R$ 2/km"), ("R$ 14,00", "de R$ 2,00 por km"),
                               ("R$ 12,00", "R$ 1,70/km"), ("R$ 12,00", "99: ganhe R$ 1,70 por km")] {
            for pix in [["Pix de " + value], ["Pix recebido", value]] {
                XCTAssertEqual(OfferParser.parse(lines: pix + ["Moto", "R$ 10,07", "Est. de R$1,44/km", perKm] + legs)?.fare, 10.07, "\(pix) \(perKm)")
            }
            // Tarifa mal lida: o R$/km do aviso não a salva.
            XCTAssertNil(OfferParser.parse(lines: ["Moto", value, "Est. de R$1,44/km", perKm] + legs), perKm)
        }
        // "Est." estragado: o valor sozinho do aviso não vence o do cartão, nem busca prova acima da tarifa.
        for lines in [["Pix de R$ 14,00", "Moto", "R$ 10,07", "Eat. de R$1,44/km", "R$ 2,00/km"],
                      ["R$ 14,00", "Eat. de R$1,44/km", "R$ 2,00/km"], ["R$ 2,00/km", "R$ 14,00", "R$1,44/km", "R$ 1,50/km"],
                      ["99: ganhe R$ 2,00 por km", "R$ 14,00", "Eat. de R$1,44/km", "99: ganhe R$ 1,50 por km"]] {
            XCTAssertNil(OfferParser.parse(lines: lines + legs), "\(lines)")
        }
        // "Est." de outro cartão fecha com o Pix, e o deste perdeu o rótulo: não sobe para o Pix.
        XCTAssertNil(OfferParser.parse(lines: ["R$ 14,00", "Moto", "R$ 10,07", "R$1,44/km", "Est. de R$2,00/km"] + legs))
        // Dois "Est." diferentes abaixo da tarifa são dois cartões.
        XCTAssertNil(OfferParser.parse(lines: ["R$ 14,00", "Est. de R$1,44/km", "Est. de R$2,00/km"] + legs))
        // Distância de aviso em cima da tarifa não encerra a procura.
        XCTAssertNil(OfferParser.parse(lines: ["Pix de R$ 50,00", "Voce esta a 2 km", "Entrega Food", "R$9,09", "Distância total 5,8 km", "Loja Exemplo", "Aceitar pedido"]))
        XCTAssertNil(OfferParser.parse(lines: ["Pix de R$ 50,00", "Trajeto total 3 km", "R$ 10,07"] + legs))
    }

    /// O que já era lido continua lido: extra com espaço, "Est." sem o "/km" em corrida boa e o mesmo valor duas vezes.
    func testExtrasAndDamagedEstAreNotASecondFare() {
        let legs = ["5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        for perKm in ["Est de R$2,25", "Est, de R$2,25/krn", "Est. de R$2,25/km"] {
            XCTAssertEqual(OfferParser.parse(lines: ["Moto", "R$ 15,75", perKm] + legs)?.fare, 15.75, perKm)
        }
        for extra in ["+R$ 2,00 extra", "+ R$ 2,00 extra"] {
            XCTAssertEqual(OfferParser.parse(lines: ["Entrega Food", "R$9,09", extra, "Distância total 5,8 km", "Loja Exemplo", "Aceitar pedido"])?.fare, 9.09, extra)
            XCTAssertEqual(OfferParser.parse(lines: ["Moto", "R$ 10,07", extra] + legs)?.fare, 10.07, extra)
        }
        XCTAssertEqual(OfferParser.parse(lines: ["R$ 10,07", "Moto", "R$ 10,07"] + legs)?.fare, 10.07)
        XCTAssertEqual(OfferParser.parse(lines: ["R$ 10,07", "5 min • 1.6 km", "R$ 10,07", "12 minutos • 5.4 km"])?.fare, 10.07)
    }

    /// Um aviso com valor e outro com R$/km que fecham entre si não provam nada: vale o "Est." do cartão (30/12).
    func testTwoNoticesThatMatchEachOtherAreNotTheOffer() throws {
        let legs = ["5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        let card = ["Moto", "R$ 10,07", "Est. de R$1,44/km"] + legs
        let clean = try XCTUnwrap(OfferParser.parse(lines: card))
        for (pix, promo) in [("Pix de R$ 10,00", "99: ganhe R$ 1,43 por km"), ("Pix de R$ 12,00", "99: ganhe R$ 1,70 por km"),
                             ("Pix de R$ 14,00", "99: ganhe R$ 2,00 por km")] {
            for top in [[pix, promo], [promo, pix]] {
                XCTAssertEqual(OfferParser.parse(lines: top + card), clean, "\(top)")
                // Tarifa do cartão perdida pelo OCR: o Pix não toma o lugar dela. O de R$ 10,00 cabe no arredondamento do
                // km de R$ 10,07 e não dá para separar, mas a diferença é de centavos.
                if pix.hasSuffix("10,00") { continue }
                XCTAssertNil(OfferParser.parse(lines: top + ["Moto", "Est. de R$1,44/km"] + legs), "\(top)")
            }
            // "Est." do cartão perdido: a promoção não é a prova.
            XCTAssertNil(OfferParser.parse(lines: [pix, promo, "Moto", "R$ 10,07"] + legs), pix)
            XCTAssertNil(OfferParser.parse(lines: [pix, "R$ 1,70/km", "Moto", "R$ 10,07"] + legs), pix)
        }
        // "Est." de outro cartão em cima deste: sem leitura, como antes do valor redondo contar.
        for other in ["Est. R$ 2/km", "Est. de R$2,00/km", "R$2/km"] {
            XCTAssertNil(OfferParser.parse(lines: ["Pix de R$ 14,00", other] + card), other)
        }
    }

    /// R$/km redondo com o rótulo mal lido ou perdido também confere a tarifa (30/12).
    func testWholePerKmWithDamagedLabelStillChecks() throws {
        for perKm in ["Est. de R$2/km", "Est, de R$2/km", "Est . de R$2/km", "Est.: R$ 2/km", "R$2/km", "de R$2 / km"] {
            let card = ["Moto", "R$ 14,00", perKm, "5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km",
                        "R. Exemplo B, 2, Bairro", "Tenho interesse"]
            let clean = try XCTUnwrap(OfferParser.parse(lines: card), perKm)
            XCTAssertEqual(clean.fare, 14, accuracy: 0.001, perKm)
            XCTAssertEqual(clean.platformPerKm, 2, perKm)
            XCTAssertEqual(OfferParser.parse(lines: ["Pix de R$ 50,00"] + card), clean, perKm)
            var misread = card
            misread[1] = "R$ 41,00"
            XCTAssertNil(OfferParser.parse(lines: misread), perKm)
        }
    }

    /// A Uber escreve a tarifa sozinha na linha (154 de 154 cartões, 30/12). Extra de valor parecido não toma o lugar dela.
    func testFareAloneOnTheLineWinsOverMixedText() throws {
        let legs = ["5 min • 1.6 km", "R. Exemplo A, 1, Bairro", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "Tenho interesse"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: ["Moto", "R$ 10,07", "R$ 10,20 extra", "Est. de R$1,44/km"] + legs))
        XCTAssertEqual(offer.fare, 10.07, accuracy: 0.001)
        // Aviso entre o "Est." e a primeira perna também não.
        XCTAssertEqual(OfferParser.parse(lines: ["Moto", "R$ 10,07", "Est. de R$1,44/km", "Pix de R$ 50,00"] + legs)?.fare, 10.07)
    }

    /// Troca de cartão com dois valores na tela: continua sem leitura, mesmo quando a conta de um fecha com o número do
    /// outro (achado da revisão de 29/12).
    func testTwoCardsInTransitionAreStillNotRead() {
        let mixed = ["Moto", "R$ 10,07", "Est. de R$1,44/km", "4 min • 1.6 km", "R. Exemplo A, 1, Bairro",
                     "R$ 8,30", "12 minutos • 5.4 km", "R. Exemplo B, 2, Bairro", "2 min • 0.4 km", "Aceitar"]
        let whole = ["Moto", "R$ 12,00", "Est. de R$1,50/km", "3 min • 2.0 km", "R. Exemplo A, 1, Bairro", "15 min • 6.0 km",
                     "R. Exemplo C, 3, Bairro", "R$ 10,07", "Est. de R$1,48/km", "4 min • 1.4 km", "R. Exemplo B, 2, Bairro",
                     "9 min • 5.4 km", "R. Exemplo D, 4, Bairro", "Aceitar"]
        for lines in [mixed, whole] {
            var reason: String?
            XCTAssertNil(OfferParser.parse(lines: lines, rejection: &reason))
            XCTAssertEqual(reason, "mais de duas distâncias: tela em transição")
        }
        // A perna do primeiro cartão sem os minutos, na mesma linha ou na de cima.
        for leg in [["• 1.6 km"], ["4 min", "1.6 km"]] {
            XCTAssertNil(OfferParser.parse(lines: ["R$ 10,07"] + leg + ["R$ 8,30", "Est. de R$1,44/km", "12 minutos • 5.4 km",
                                                   "R. Exemplo B, 2, Bairro", "2 min • 0.4 km", "Aceitar"]), "\(leg)")
        }
        // Valor solto entre os dois R$/km, sem perna no meio: o número tem de ser o do próprio cartão.
        let borrowed = ["R$ 50,00", "Est. de R$1,50/km", "R$ 10,07", "Est. de R$1,48/km", "4 min • 1.4 km", "R. Exemplo B, 2, Bairro",
                        "9 min • 5.4 km", "R. Exemplo D, 4, Bairro", "Aceitar"]
        XCTAssertNil(OfferParser.parse(lines: borrowed))
    }

    /// Achados Alto 1 e Médio A das revisões de 07/12: o banner do próprio app, inteiro ou quebrado pelo OCR,
    /// não pode virar tarifa nem perna.
    func testOwnNotificationBannerIsIgnored() throws {
        let banner = ["🟢 Vale a pena · busca custa 0,44", "1,63/km total · lucro 5,30 · 32,40/h"]
        let wrapped = ["🟢 Vale a pena · busca custa", "0,44", "1,63/km total · lucro", "5,30 · 32,40/h"]
        for piece in banner + wrapped {
            XCTAssertNil(OfferParser.extractFare([piece]), "banner virou tarifa: \(piece)")
            XCTAssertNil(OfferParser.extractKm(piece), "banner virou distância: \(piece)")
        }
        for top in [banner, wrapped] {
            let offer = try XCTUnwrap(OfferParser.parse(lines: top + Self.realUberMotoCard))
            XCTAssertEqual(offer.fare, 7.02, accuracy: 0.001)
            XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)
        }
    }

    /// Título do aviso novo, como o OCR pode devolver, por cima do cartão. Endereço com "Vale" continua endereço.
    func testVerdictWordIsOwnLineButAStreetIsNot() throws {
        for word in ["🟢 VALE", "VALE", "O VALE", "VALE agora", "🔴 NÃO VALE", "NAO VALE", "🟡 NO LIMITE"] {
            XCTAssertTrue(OfferParser.isOwnLine(word), word)
            let offer = try XCTUnwrap(OfferParser.parse(lines: [word] + Self.realUberMotoCard), word)
            XCTAssertEqual(offer, try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard)), word)
        }
        for street in ["Rua do Vale", "R. Vale, 12", "Vale, 12", "Vale do Ipê", "Rua Cavaleiro"] {
            XCTAssertFalse(OfferParser.isOwnLine(street), street)
        }
    }

    // MARK: - Endereços (pedido de 07/12)

    func testRealCardAddresses() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard))
        XCTAssertEqual(offer.destinationAddress, "R. Exemplo B, 1, Bairro, Rio de Janeiro")
        XCTAssertEqual(offer.pickupAddress, "Rua Exemplo A, Bairro, Rio de Janeiro")
    }

    func testAddressNeverIncludesRatingOrButton() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard))
        for address in [offer.pickupAddress, offer.destinationAddress].compactMap({ $0 }) {
            XCTAssertFalse(address.contains("4,89"))
            XCTAssertFalse(address.lowercased().contains("tenho interesse"))
        }
    }

    func testMissingAddressStaysNil() throws {
        let lines = ["Moto", "R$ 7,02", "Est. de R$1,63/km", "4 min • 1.1 km", "9 minutos • 3.2 km", "Tenho interesse"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertNil(offer.pickupAddress)
        XCTAssertNil(offer.destinationAddress)
        // 99: o rótulo solto "Corrida" não vira endereço.
        let ninetyNine = try XCTUnwrap(OfferParser.parse(lines: ["R$ 9,80", "Embarque", "1,5 km · 4 min",
                                                                 "Corrida", "8,2 km · 18 min"]))
        XCTAssertNil(ninetyNine.pickupAddress)
    }

    func testStreetNamedLikeKeywordIsKept() throws {
        var lines = Self.realUberMotoCard
        lines[lines.firstIndex(of: "R. Exemplo B, 1, Bairro, Rio")!] = "Rua do Embarque"
        lines.remove(at: lines.firstIndex(of: "de Janeiro")!)
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.destinationAddress, "Rua do Embarque")
        // E a rua não empresta rótulo de "embarque" para a perna da viagem (pernas não invertem).
        XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 3.2, accuracy: 0.001)
    }

    /// Revisão do endereço, Médio 2: "de distância" quebrado para a linha de baixo não entra no endereço.
    func testBrokenDistanceSuffixIsNotAddress() throws {
        let lines = ["R$ 12,50", "4 min (1,2 km)", "de distância", "Rua das Laranjeiras, 100",
                     "Viagem de 15 min (6,3 km)", "Av. Atlântica, 1702"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.pickupAddress, "Rua das Laranjeiras, 100")
        XCTAssertEqual(offer.destinationAddress, "Av. Atlântica, 1702")
    }

    /// Médio 3: rótulo da 99 encerra o endereço; o embarque não leva o endereço do destino.
    func testNinetyNineLabelEndsAddress() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: ["R$ 9,80", "Embarque", "1,5 km · 4 min",
                                                            "Corrida", "Av. Atlântica", "8,2 km · 18 min"]))
        XCTAssertNil(offer.pickupAddress)
    }

    /// Baixos 7 e 8: nota mal lida não vira endereço; "de você" continua rótulo.
    func testBrokenRatingAndDeVoce() throws {
        var lines = Self.realUberMotoCard
        lines[lines.firstIndex(of: "4,89 (1478)")!] = "4,89 (1478"
        XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: lines)).pickupAddress,
                       "Rua Exemplo A, Bairro, Rio de Janeiro")
        XCTAssertTrue(OfferParser.looksLikeLabel("de você"))
        XCTAssertTrue(OfferParser.looksLikeLabel("de distância"))
        XCTAssertFalse(OfferParser.looksLikeLabel("Rua do Embarque"))
    }

    #if !canImport(UberMotoCore)   // usam NotificationService, que fica fora do pacote de Core
    /// Baixo 9: "RS" antes de número também sai do texto do banner.
    func testBannerSafeRemovesRS() {
        let safe = NotificationService.bannerSafe("Loja RS 040, Centro")
        XCTAssertNil(OfferParser.extractFare([safe]))
    }

    /// Banner com o destino por cima do cartão não muda tarifa, pernas nem endereço.
    func testBannerWithDestinationOverCard() throws {
        let safe = NotificationService.bannerSafe("Bloco 120 m, R$ Centro")
        XCTAssertFalse(safe.contains("R$"))
        XCTAssertNil(OfferParser.extractKm(safe))
        let banner = ["🟢 Vale a pena · busca custa 0,44", "1,63/km total · lucro 5,30 · 32,40/h",
                      "Destino final: R. Exemplo B, 1, Bairro, Rio de Janeiro"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: banner + Self.realUberMotoCard))
        XCTAssertEqual(offer.fare, 7.02, accuracy: 0.001)
        XCTAssertEqual(offer.destinationAddress, "R. Exemplo B, 1, Bairro, Rio de Janeiro")
    }
    #endif

    // MARK: - Revisão 3 (07/12)

    /// Médio 1: corrida curta com km exibido arredondado não pode cair na conferência.
    /// Real 0,649 + 1,049 km, tela "0.6" e "1.0", tarifa 6,00 -> Uber mostra 3,53/km, nós 3,75.
    func testShortRideWithRoundedKmIsAccepted() throws {
        let lines = ["Moto", "R$ 6,00", "Est. de R$3,53/km", "2 min • 0.6 km", "Rua A, Rio", "4 minutos • 1.0 km"]
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.platformPerKm, 3.53)
    }

    /// Médio 2: endereço com "Embarque" não inverte as pernas.
    func testAddressWithKeywordDoesNotSwapLegs() throws {
        var lines = Self.realUberMotoCard
        let i = lines.firstIndex(of: "R. Exemplo B, 1, Bairro, Rio")!
        lines[i] = "Aeroporto Santos Dumont, Embarque"
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 3.2, accuracy: 0.001)
    }

    /// Médio 3: escala do mapa acima da tarifa, "min" truncado e R$/km quebrado ou com "RS".
    func testMapScaleAboveFareIsIgnored() throws {
        var lines = Self.realUberMotoCard
        lines.insert("200 m", at: 1)
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)
    }

    func testTruncatedMinutesPrefersKm() {
        XCTAssertEqual(OfferParser.extractKm("4 m • 1.1 km"), 1.1)
    }

    func testBrokenOrMisreadPerKmStillChecks() {
        for variant in [["Est. de RS1,63/km"], ["Est. de R$1,63", "/km"]] {
            var lines = Self.realUberMotoCard
            let i = lines.firstIndex(of: "Est. de R$1,63/km")!
            lines.replaceSubrange(i...i, with: variant)
            XCTAssertEqual(OfferParser.parse(lines: lines)?.platformPerKm, 1.63, "\(variant)")
            // E a conferência continua pegando tarifa mal lida.
            lines[lines.firstIndex(of: "R$ 7,02")!] = "R$ 1,02"
            XCTAssertNil(OfferParser.parse(lines: lines), "\(variant)")
        }
    }

    /// Baixo 4: banner sem a barra ("1,63km total") não vira distância.
    func testBannerWithoutSlashIsOwnLine() {
        XCTAssertTrue(OfferParser.isOwnLine("1,63km total · lucro 5,30"))
        // Textos da volta no cartão do app (AnalysisCard).
        XCTAssertTrue(OfferParser.isOwnLine("Com a volta: Não vale"))
        XCTAssertTrue(OfferParser.isOwnLine("Volta para casa: preencha o endereço de casa em Ajustes."))
    }

    func testEarningsPillAndPerKmAreNotFare() throws {
        let lines = ["Ganhos de hoje R$ 145,30", "R$ 1,45/km", "R$ 9,00",
                     "4 min (1,0 km) de distância", "Viagem de 12 min (5,2 km)"]
        XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: lines)).fare, 9.00, accuracy: 0.001)
    }

    func testUppercaseMInAddressIsNotMeters() {
        XCTAssertNil(OfferParser.extractKm("Bloco 120 M, apto 302"))
        XCTAssertEqual(OfferParser.extractKm("3 min (800 m)"), 0.8)
    }

    /// Cartão REAL da 99 Entrega (print de 07/12/2026). Loja e endereços trocados por genéricos.
    /// Acima da tarifa: estados do mapa e o balão com o endereço da loja. Só a distância total.
    static let realNinetyNineFoodCard = [
        "Dominicana", "15:26", "RR", "AP", "AM", "Loja Exemplo", "- Bairro",
        "Av. Exemplo D, 200 - Bairro,", "Rio de Janeiro - RJ, 00000-000,", "Brasil", "RO", "Brazil",
        "MS", "SP", "Argentina", "Semana", "Turbinada", "Entrega Food", "R$9,09",
        "Distância total 5,8 km", "Loja Exemplo - Bairro", "R . Exemplo C, 100, Bairro", "Aceitar pedido",
    ]

    func testTotalDistanceDoesNotIdentifyFood() throws {
        let lines = Self.realNinetyNineFoodCard.filter { $0 != "Entrega Food" }
        let unknown = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertTrue(unknown.pickupUnknown)
        XCTAssertFalse(unknown.isFoodDelivery)
    }

    func testRealNinetyNineFoodCard() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realNinetyNineFoodCard))
        XCTAssertTrue(offer.isFoodDelivery)
        XCTAssertEqual(offer.fare, 9.09, accuracy: 0.001)
        XCTAssertTrue(offer.pickupUnknown)
        XCTAssertEqual(offer.pickupKm, 0)
        XCTAssertEqual(offer.tripKm, 5.8, accuracy: 0.001)     // decimal com VÍRGULA na 99
        XCTAssertNil(offer.tripMin)
        XCTAssertEqual(offer.pickupAddress, "Loja Exemplo - Bairro")
        XCTAssertEqual(offer.destinationAddress, "R . Exemplo C, 100, Bairro")
    }

    func testNinetyNineFoodBulletsAndWrappedAddress() throws {
        var lines = Self.realNinetyNineFoodCard
        let i = try XCTUnwrap(lines.firstIndex(of: "R . Exemplo C, 100, Bairro"))
        lines.replaceSubrange(i...i, with: ["• R . Exemplo C, 100,", "Bairro"])
        lines[i - 1] = "• Loja Exemplo - Bairro"
        let offer = try XCTUnwrap(OfferParser.parse(lines: lines))
        XCTAssertEqual(offer.pickupAddress, "Loja Exemplo - Bairro")
        XCTAssertEqual(offer.destinationAddress, "R . Exemplo C, 100, Bairro")
    }

    func testUberCardIsNotPickupUnknown() throws {
        XCTAssertFalse(try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard)).pickupUnknown)
    }

    /// Quadro REAL do teste no iPhone (07/12 15:55), pego no meio da animação: banner do app por cima e dois
    /// cartões sobrepostos. Endereços trocados por genéricos. Lia busca 5,4 km em vez de 1,6.
    static let realTransitionFrame = [
        "100", "15:55", "agora", "Vale a pena • busca custa 0,64", "1,44/km total — lucro 7,27 • 35,54/h",
        "Destino final: Rua Exemplo E,", "274, Bairro E...", "Bairro do Mapa", "• Moto", "im", "15:58", "a", "m",
        "xemplo F, Bairro, Rio de", "• Moto", "Verificado", "R$ 10,07", "Est. de R$1,44/km", "• 5.4 km",
        "5 min • 1.6 km", "274, Bairro E,", "R. Exemplo F, Bairro, Ro", "Janeiro", "* 4,83 (473)",
        "12 minutos • 5.4 km", "Rua Exemplo E, 274, Bairro E,", "Rio de Janeiro", "esse", "Tenho interesse",
    ]

    /// O mesmo cartão parado, com o selo "Verificado" saindo do OCR antes da nota.
    static let realUberMotoCard2 = [
        "Moto", "R$ 10,07", "Est. de R$1,44/km", "5 min • 1.6 km", "R. Exemplo F, Bairro, Rio de", "Janeiro",
        "Verificado", "* 4,83 (473)", "12 minutos • 5.4 km", "Rua Exemplo E, 274, Bairro E,", "Rio de Janeiro",
        "Tenho interesse",
    ]

    func testTransitionFrameWithThreeLegsIsRejected() {
        var rejection: String?
        XCTAssertNil(OfferParser.parse(lines: Self.realTransitionFrame, rejection: &rejection))
        XCTAssertEqual(rejection, "mais de duas distâncias: tela em transição")
    }

    func testStableCardAndVerifiedBadge() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard2))
        XCTAssertEqual(offer.pickupKm, 1.6, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 5.4, accuracy: 0.001)
        XCTAssertEqual(offer.pickupAddress, "R. Exemplo F, Bairro, Rio de Janeiro")   // sem "Verificado"
        XCTAssertEqual(offer.destinationAddress, "Rua Exemplo E, 274, Bairro E, Rio de Janeiro")
        XCTAssertEqual(try XCTUnwrap(offer.platformPerKm), 1.44, accuracy: 0.001)
    }

    func testSignatureIgnoresLegOrder() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.realUberMotoCard2))
        let swapped = ParsedOffer(fare: 10.07, pickupKm: 5.4, tripKm: 1.6, pickupMin: nil, tripMin: 5)
        let other = ParsedOffer(fare: 10.07, pickupKm: 1.6, tripKm: 5.9, pickupMin: 5, tripMin: 12)
        XCTAssertEqual(offer.signature, swapped.signature)
        XCTAssertNotEqual(offer.signature, other.signature)
    }

    func testNumberFormats() {
        XCTAssertEqual(OfferParser.number("1.234,50"), 1234.5)
        XCTAssertEqual(OfferParser.number("1,2"), 1.2)
        XCTAssertEqual(OfferParser.number("1.2"), 1.2)
        XCTAssertEqual(OfferParser.extractMinutes("1 h 05 min"), 65)
    }
}

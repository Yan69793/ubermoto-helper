import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Avisos de leitura desligada: horários, identificadores e texto.
final class CaptureNoticeTests: XCTestCase {

    func testStoppedNoticeRepeatsTwiceAndThenGoesQuiet() {
        XCTAssertEqual(CaptureNotice.schedule(after: nil).map(\.delay), [nil, 600, 1_200])
        XCTAssertEqual(CaptureNotice.schedule(after: 15).map(\.delay), [15, 615, 1_215],
                       "as repetições contam de quando o aviso sai, e não de quando foi agendado")
        XCTAssertEqual(CaptureNotice.schedule(after: 0).map(\.delay), [1, 601, 1_201], "o iOS recusa espera zero")
    }

    /// Com o mesmo identificador, agendar a repetição apagaria o aviso imediato.
    func testEachNoticeHasItsOwnIdentifierAndAllOfThemCanBeCancelled() {
        let ids = CaptureNotice.schedule(after: nil).map(\.id)
        XCTAssertEqual(ids.first, CaptureNotice.stoppedID)
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertFalse(ids.contains(CaptureNotice.checkID))
        XCTAssertEqual(Set(CaptureNotice.allIDs), Set(ids + [CaptureNotice.checkID]), "o que é agendado tem de ser cancelável")
        XCTAssertEqual(ids, CaptureNotice.schedule(after: 150).map(\.id), "agendar de novo substitui, não empilha")
    }

    /// O banner entra na captura. Inteiro ou cortado em qualquer palavra, não pode virar tarifa, distância nem endereço.
    func testTextIsSafeWhenTheBannerIsCaptured() {
        let texts = [CaptureNotice.stoppedTitle, CaptureNotice.stoppedBody, CaptureNotice.checkTitle, CaptureNotice.checkBody]
        for text in texts {
            XCTAssertFalse(text.contains("R$"), text)
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), text)
            XCTAssertTrue(OfferParser.isOwnLine(text), text)
            let words = text.split(separator: " ").map(String.init)
            // Todo trecho seguido: cobre o banner quebrado em duas, três ou mais linhas.
            for start in words.indices {
                for end in start..<words.count {
                    let piece = words[start...end].joined(separator: " ")
                    XCTAssertNil(OfferParser.extractFare([piece]), piece)
                    XCTAssertNil(OfferParser.extractKm(piece), piece)
                    // Trecho de até três palavras não leva a instrução nem a frase.
                    if end - start >= 3 { XCTAssertTrue(OfferParser.isOwnLine(piece), piece) }
                }
            }
        }
    }

    /// O cartão por baixo do banner continua lido igual.
    func testBannerOverTheCardDoesNotChangeTheOffer() throws {
        let card = OfferParserTests.realUberMotoCard
        let plain = try XCTUnwrap(OfferParser.parse(lines: card))
        for banner in [[CaptureNotice.stoppedTitle, "A leitura das ofertas está desligada.", "Encoste a moto antes de religar."],
                       [CaptureNotice.checkTitle, "A leitura das ofertas está desligada.", "Encoste a moto antes de ligar."]] {
            XCTAssertEqual(OfferParser.parse(lines: banner + card), plain)
            // Banner lido no meio do cartão, logo abaixo da perna, onde o endereço começa.
            let leg = try XCTUnwrap(card.lastIndex { $0.contains("3.2 km") })
            XCTAssertEqual(OfferParser.parse(lines: Array(card[...leg]) + banner + Array(card[(leg + 1)...])), plain)
        }
    }

    /// Pedido de 01/01: repetir "Toque para religar" três vezes convidava a mexer no celular andando.
    func testTextTellsToPullOverAndNeverInvitesToTap() {
        for body in [CaptureNotice.stoppedBody, CaptureNotice.checkBody] {
            XCTAssertTrue(body.contains("Encoste a moto antes de"), body)
            XCTAssertFalse(body.lowercased().contains("toque"), body)
        }
    }
}

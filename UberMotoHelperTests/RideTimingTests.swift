import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Formatos de endereço que o OCR entrega, só com texto sintético.
final class RideTimingTests: XCTestCase {

    func testBairroAcceptsWhatTheOCRGluesToTheCity() {
        for city in ["Rio de Janeiro", "RIO DE JANEIRO", "Rio de Janeiro RJ", "Rio de Janeiro/RJ", "Rio de Janeiro - RJ",
                     "Rio de Janeiro, RJ", "Rio de Janeiro 00000-000", "Rio de Janeiro Iniciar navegação", "Rio de Janeiro, Rio de Janeiro"] {
            XCTAssertEqual(RideTiming.bairro(in: "R. Sintética, 88, Tijuca, \(city)"), "Tijuca", city)
        }
        XCTAssertEqual(RideTiming.bairro(in: "Tijuca, Rio de Janeiro"), "Tijuca", "rua cortada, bairro da lista")
    }

    func testBairroStaysNilInDoubt() {
        for address in ["R. Sintética, 88, Tijuca",                      // sem cidade
                        "R. Sintética, 88, Centro, Niterói",             // outra cidade
                        "R. Sintética, 88, Rio de Janeiro, Rio de Janeiro",
                        "Rio de Janeiro, Rio de Janeiro",
                        "Loja Exemplo, Rio de Janeiro RJ",
                        "Rua Rio de Janeiro, 88",
                        "Rio de Janeiro", ""] {
            XCTAssertNil(RideTiming.bairro(in: address), address)
        }
    }
}

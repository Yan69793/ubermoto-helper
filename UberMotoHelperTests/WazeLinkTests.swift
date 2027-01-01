import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Link universal do Waze (Fase 1, pedido de 12/12). Um destino por link, sempre a partir da posição atual.
final class WazeLinkTests: XCTestCase {
    func testDirectNavigationRequiresAllThreeFields() {
        let requested = "Av. Exemplo, nº 1.200 - Jardim, Município Teste - RJ"
        func matches(_ street: String?, _ number: String?, _ city: String?) -> Bool {
            WazeLink.matches(requested, street: street, number: number, city: city)
        }
        XCTAssertTrue(matches("Avenida Exemplo", "1200", "Municipio Teste"))
        XCTAssertFalse(matches("Avenida Exemplo", "120", "Municipio Teste"))
        XCTAssertFalse(matches("Avenida Exemplo", "1200A", "Municipio Teste"))
        XCTAssertFalse(matches("Avenida Exemplo", nil, "Municipio Teste"))
        XCTAssertFalse(matches("Rua Exemplo", "1200", "Municipio Teste"))
        XCTAssertFalse(matches("Av. Exemplo", "1200", "Jardim"))
        XCTAssertFalse(matches("Av. Exemplo", "1200", nil))
        XCTAssertFalse(WazeLink.matches("Rua Exemplo, 120", street: "R. Exemplo", number: "120", city: "Rio de Janeiro"))
        XCTAssertFalse(WazeLink.matches("Rua Exemplo, 120-A, Cidade", street: "R. Exemplo", number: "120", city: "Cidade"))
        XCTAssertTrue(WazeLink.matches("Rua 7 de Teste, 012, Cidade", street: "R. 7 de Teste", number: "12", city: "Cidade"))
    }

    func testPickupWithoutNumberIsNotPrecise() {
        let text = "R. Exemplo, Bairro, Rio de Janeiro"
        XCTAssertTrue(WazeLink.matchesStreetOnly(text, street: "Rua Exemplo", city: "Rio de Janeiro"))
        XCTAssertFalse(WazeLink.matches(text, street: "Rua Exemplo", number: "5", city: "Rio de Janeiro"))
        XCTAssertFalse(WazeLink.matchesStreetOnly("Rua Exemplo, 123, Rio de Janeiro", street: "Rua Exemplo", city: "Rio de Janeiro"))
    }

    private func query(_ url: URL?) -> [String: String] {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testHouseNumberDetection() {
        for address in ["Avenida Teste, 1200 - Bairro", "Rua Teste, n 45", "Rua Teste, nº 45, Bairro",
                        "Rua Teste 45 - Bairro", "Rua 7 de Teste, 55", "Rua Teste 45 Bairro",
                        "Rua Teste 45-Bairro", "Avenida Teste 1.200 - Bairro"] {
            XCTAssertTrue(WazeLink.hasHouseNumber(address), address)
        }
        for address in ["Avenida Teste - Bairro", "Rua Teste, Bairro, 22000-000", "Rua Teste, Bairro, 22.000-000", "Rua 7 de Teste, Bairro", ""] {
            XCTAssertFalse(WazeLink.hasHouseNumber(address), address)
        }
    }

    func testNavigateBuildsExactLink() {
        let url = WazeLink.navigate(latitude: -22.9068, longitude: -43.1729)
        XCTAssertEqual(url?.absoluteString,
                       "https://waze.com/ul?ll=-22.906800,-43.172900&navigate=yes&vehicle_type=motorcycle")
    }

    func testNavigateWithoutMotorcycleOmitsVehicleType() {
        let url = WazeLink.navigate(latitude: -22.9, longitude: -43.2, motorcycle: false)
        XCTAssertEqual(url?.absoluteString, "https://waze.com/ul?ll=-22.900000,-43.200000&navigate=yes")
    }

    func testCoordinatesRoundToSixDecimalsWithDot() {
        let url = WazeLink.navigate(latitude: -22.12345678, longitude: 43.98765432, motorcycle: false)
        XCTAssertEqual(query(url)["ll"], "-22.123457,43.987654")
    }

    func testTinyNegativeCoordinateDoesNotPrintNegativeZero() {
        let url = WazeLink.navigate(latitude: -0.0000001, longitude: 0, motorcycle: false)
        XCTAssertEqual(query(url)["ll"], "0.000000,0.000000")
    }

    func testNavigateRejectsInvalidCoordinates() {
        XCTAssertNil(WazeLink.navigate(latitude: .nan, longitude: -43))
        XCTAssertNil(WazeLink.navigate(latitude: -22, longitude: .infinity))
        XCTAssertNil(WazeLink.navigate(latitude: 91, longitude: 0))
        XCTAssertNil(WazeLink.navigate(latitude: -91, longitude: 0))
        XCTAssertNil(WazeLink.navigate(latitude: 0, longitude: 181))
        XCTAssertNil(WazeLink.navigate(latitude: 0, longitude: -181))
    }

    func testSearchNeverAutoNavigates() {
        let url = WazeLink.search(address: "Rua Voluntários da Pátria, 100, Botafogo")
        let q = query(url)
        XCTAssertNil(q["navigate"], "busca por texto pode cair no resultado errado, o motorista confirma no Waze")
        XCTAssertEqual(q["q"], "Rua Voluntários da Pátria, 100, Botafogo")
        XCTAssertEqual(q["vehicle_type"], "motorcycle")
    }

    func testSearchEncodesReservedCharactersAndRoundTrips() {
        let address = "Av. Atlântica 1&2 #3 + apto?=x/y"
        let url = WazeLink.search(address: address)
        let raw = url?.absoluteString ?? ""
        XCTAssertFalse(raw.contains(" "))
        XCTAssertFalse(raw.dropFirst("https://waze.com/ul?".count).contains("#"))
        XCTAssertEqual(query(url)["q"], address)
        XCTAssertEqual(query(url).count, 2, "só q e vehicle_type: & e ? do endereço não podem virar parâmetro")
    }

    func testSearchTrimsAndRejectsBlank() {
        XCTAssertNil(WazeLink.search(address: ""))
        XCTAssertNil(WazeLink.search(address: "   \n "))
        XCTAssertEqual(query(WazeLink.search(address: "  Rua A, 1  "))["q"], "Rua A, 1")
    }
}

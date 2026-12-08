import XCTest
@testable import UberMotoHelper

/// Mesmos casos do porte Python (scratchpad/ipp/porte_risco.py, 5 OK em 07/12/2026).
final class RiskZonesTests: XCTestCase {

    // Quadrado de ~1 km em volta de (-22.95, -43.25) e uma área longe para abrir a cobertura.
    private func syntheticIndex() -> RiskZoneIndex {
        let square = [GeoPoint(lat: -22.955, lon: -43.255), GeoPoint(lat: -22.955, lon: -43.245),
                      GeoPoint(lat: -22.945, lon: -43.245), GeoPoint(lat: -22.945, lon: -43.255)]
        let far = [GeoPoint(lat: -23.00, lon: -43.60), GeoPoint(lat: -23.00, lon: -43.59),
                   GeoPoint(lat: -22.99, lon: -43.59), GeoPoint(lat: -22.99, lon: -43.60)]
        return RiskZoneIndex(testZones: [(name: "Quadrado", rings: [square]), (name: "Longe", rings: [far])])
    }

    /// Longitude deslocada `meters` para leste a partir de -43.245, na mesma projeção do índice.
    private func lonEast(of lon: Double, meters: Double) -> Double {
        lon + meters / (111_320.0 * cos(-22.9 * .pi / 180))
    }

    func testInsideSyntheticSquare() {
        XCTAssertEqual(syntheticIndex().classify(GeoPoint(lat: -22.95, lon: -43.25)),
                       .inside(name: "Quadrado", bairro: ""))
    }

    func testNearReportsDistanceToEdge() {
        let level = syntheticIndex().classify(GeoPoint(lat: -22.95, lon: lonEast(of: -43.245, meters: 100)))
        guard case .near(let name, _, let meters) = level else { return XCTFail("esperava perto, veio \(level)") }
        XCTAssertEqual(name, "Quadrado")
        XCTAssertEqual(meters, 100, accuracy: 1)
    }

    func testFarFromEdgeIsClear() {
        XCTAssertEqual(syntheticIndex().classify(GeoPoint(lat: -22.95, lon: lonEast(of: -43.245, meters: 400))),
                       .clear)
    }

    /// Ponto em outra célula da grade de 1 km, mas a 150 m da borda: precisa achar "perto".
    func testNearAcrossGridCellBoundary() {
        let square = [GeoPoint(lat: -22.955, lon: -43.255), GeoPoint(lat: -22.955, lon: -43.245),
                      GeoPoint(lat: -22.945, lon: -43.245), GeoPoint(lat: -22.945, lon: -43.255),
                      GeoPoint(lat: -22.955, lon: -43.255)]   // anel fechado: último vértice repete o primeiro
        let index = RiskZoneIndex(testZones: [(name: "Fechado", rings: [square])])
        for meters in stride(from: 10.0, through: 240.0, by: 10.0) {
            let level = index.classify(GeoPoint(lat: -22.95, lon: lonEast(of: -43.245, meters: meters)))
            guard case .near(_, _, let d) = level else { return XCTFail("\(meters) m deveria ser perto, veio \(level)") }
            XCTAssertEqual(d, meters, accuracy: 1)
        }
    }

    func testOutsideCoverage() {
        XCTAssertEqual(syntheticIndex().classify(GeoPoint(lat: -22.0, lon: -42.0)), .outsideCoverage)
    }

    func testRingContainsHandlesConcaveShape() {
        // "U" aberto para cima: o vão do meio fica fora.
        let u: [Double] = [0, 0, 30, 0, 30, 30, 20, 30, 20, 10, 10, 10, 10, 30, 0, 30]
        XCTAssertTrue(RiskZoneIndex.ringContains(u, 5, 20))
        XCTAssertFalse(RiskZoneIndex.ringContains(u, 15, 20))
        XCTAssertTrue(RiskZoneIndex.ringContains(u, 15, 5))
    }

    // MARK: Rota (fase 2). Mesmos casos do porte Python, 12 OK em 08/12/2026.

    private func squareRing(lonFrom: Double, lonTo: Double) -> [GeoPoint] {
        [GeoPoint(lat: -22.955, lon: lonFrom), GeoPoint(lat: -22.955, lon: lonTo),
         GeoPoint(lat: -22.945, lon: lonTo), GeoPoint(lat: -22.945, lon: lonFrom)]
    }

    func testRouteCrossingTwoZonesKeepsOrderAndDoesNotDuplicate() {
        let index = RiskZoneIndex(testZones: [
            (name: "A", rings: [squareRing(lonFrom: -43.255, lonTo: -43.245)]),
            (name: "B", rings: [squareRing(lonFrom: -43.235, lonTo: -43.225)])])
        let risk = index.routeRisk([GeoPoint(lat: -22.95, lon: -43.27), GeoPoint(lat: -22.95, lon: -43.21)])
        XCTAssertEqual(risk.hits.map(\.name), ["A", "B"])
        XCTAssertTrue(risk.hits.allSatisfy(\.inside))
        XCTAssertTrue(risk.entersAny)
        XCTAssertFalse(risk.isClear)
    }

    func testRouteBesideZoneIsNearWithDistance() throws {
        let lon = lonEast(of: -43.245, meters: 100)
        let risk = syntheticIndex().routeRisk([GeoPoint(lat: -22.97, lon: lon), GeoPoint(lat: -22.93, lon: lon)])
        let hit = try XCTUnwrap(risk.hits.first)
        XCTAssertEqual(risk.hits.count, 1)
        XCTAssertFalse(hit.inside)
        XCTAssertEqual(hit.closestMeters, 100, accuracy: 1)
        XCTAssertFalse(risk.entersAny)
    }

    func testRouteFarFromZonesIsClear() {
        let lon = lonEast(of: -43.245, meters: 400)
        XCTAssertTrue(syntheticIndex().routeRisk([GeoPoint(lat: -22.97, lon: lon),
                                                  GeoPoint(lat: -22.93, lon: lon)]).isClear)
    }

    func testRouteLeavingCoverageCountsOutsideSamples() {
        let risk = syntheticIndex().routeRisk([GeoPoint(lat: -22.95, lon: -43.25), GeoPoint(lat: -22.0, lon: -42.0)])
        XCTAssertEqual(risk.hits.count, 1)
        XCTAssertGreaterThan(risk.samplesOutsideCoverage, 0)
    }

    func testEmptyAndSinglePointRoutes() {
        let index = syntheticIndex()
        XCTAssertEqual(index.routeRisk([]), RiskZoneIndex.RouteRisk())
        XCTAssertTrue(index.routeRisk([GeoPoint(lat: -22.95, lon: -43.25)]).entersAny)   // um ponto dentro
    }

    func testRouteOnBundledBase() throws {
        let index = try XCTUnwrap(RiskZoneIndex.bundled)
        // Do miolo da Rocinha para 200 m ao norte: sai de dentro da área.
        let rocinha = index.routeRisk([GeoPoint(lat: -22.98966, lon: -43.24858),
                                       GeoPoint(lat: -22.98786, lon: -43.24858)])
        XCTAssertTrue(rocinha.hits.contains { $0.name == "Rocinha" && $0.inside })
        // Areia de Copacabana, 1 km de ponta a ponta: sem favela a menos de 250 m.
        XCTAssertTrue(index.routeRisk([GeoPoint(lat: -22.9715, lon: -43.1900),
                                       GeoPoint(lat: -22.9715, lon: -43.1800)]).isClear)
    }

    func testRouteBannerLinesAreOwnLinesAndHaveNoDigits() {
        for line in ["⚠️ Rota passa por área de risco", "Rota passa perto de área de risco",
                     "Há rota alternativa fora das áreas.", "Área de risco: Rocinha e outras"] {
            XCTAssertTrue(OfferParser.isOwnLine(line), line)
            XCTAssertFalse(line.contains { $0.isNumber }, line)
        }
    }

    // MARK: Base embutida (IPP Limite de Favelas 2022)

    func testBundledBaseLoadsAllZones() throws {
        let index = try XCTUnwrap(RiskZoneIndex.bundled, "areas_risco_rio.json não está no pacote do app")
        XCTAssertEqual(index.zones.count, 1072)
    }

    func testBundledBaseKnownPoints() throws {
        let index = try XCTUnwrap(RiskZoneIndex.bundled)
        // Ponto interior da Rocinha, a 281 m da borda (medido no porte Python).
        XCTAssertEqual(index.classify(GeoPoint(lat: -22.98966, lon: -43.24858)),
                       .inside(name: "Rocinha", bairro: "Rocinha"))
        // Areia da praia de Copacabana: nenhuma favela a menos de 250 m.
        XCTAssertEqual(index.classify(GeoPoint(lat: -22.9715, lon: -43.1840)), .clear)
        // Petrópolis: fora da base.
        XCTAssertEqual(index.classify(GeoPoint(lat: -22.505, lon: -43.178)), .outsideCoverage)
    }

    // MARK: Notificação

    func testRiskBannerHasNoDigitsAndIsOwnLine() {
        XCTAssertEqual(NotificationService.withoutDigits("Vila 18 de Maio, R$ 9"), "Vila de Maio,")
        XCTAssertTrue(OfferParser.isOwnLine("⚠️ Destino em área de risco"))
        XCTAssertTrue(OfferParser.isOwnLine("Destino perto de area de risco"))
        XCTAssertTrue(OfferParser.isOwnLine("Endereço aproximado: a Apple só achou o bairro."))
        XCTAssertTrue(OfferParser.isOwnLine("Área de risco: Vila de Maio, Bairro"))
        XCTAssertTrue(OfferParser.isOwnLine("Captura parou"))
        XCTAssertTrue(OfferParser.isOwnLine("A leitura das ofertas está desligada. Toque para religar."))
    }

    func testGeocodingQueryAddsCityOnce() {
        XCTAssertEqual(RiskCheckService.query(for: "Rua Exemplo, 10, Bairro"),
                       "Rua Exemplo, 10, Bairro, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(RiskCheckService.query(for: "Rua Exemplo, Bairro, Rio de Janeiro"),
                       "Rua Exemplo, Bairro, Rio de Janeiro")
    }
}

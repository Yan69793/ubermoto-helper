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

    func testRouteWithoutHitsNeedsConfirmedCoverage() {
        let lon = lonEast(of: -43.245, meters: 400)
        var risk = syntheticIndex().routeRisk([GeoPoint(lat: -22.951, lon: lon),
                                                GeoPoint(lat: -22.949, lon: lon)])
        XCTAssertTrue(risk.isComplete)
        XCTAssertTrue(risk.hits.isEmpty)
        XCTAssertEqual(RouteAssessment.state(for: risk), .indeterminate)
        risk.municipalCoverageVerified = true
        XCTAssertEqual(RouteAssessment.state(for: risk), .clear)
    }

    func testRouteLeavingCoverageCountsOutsideSamples() {
        let risk = syntheticIndex().routeRisk([GeoPoint(lat: -22.95, lon: -43.25), GeoPoint(lat: -22.0, lon: -42.0)])
        XCTAssertEqual(risk.hits.count, 1)
        XCTAssertGreaterThan(risk.samplesOutsideCoverage, 0)
        XCTAssertFalse(risk.isComplete)
        XCTAssertEqual(RouteAssessment.state(for: risk), .touchesArea)
    }

    func testPartialAlternativeCannotBeRecommended() throws {
        let partial = syntheticIndex().routeRisk([GeoPoint(lat: -22.95, lon: -43.24),
                                                   GeoPoint(lat: -22.95, lon: -43.20)])
        XCTAssertTrue(partial.hits.isEmpty)
        XCTAssertGreaterThan(partial.samplesOutsideCoverage, 0)
        XCTAssertFalse(partial.isComplete)
        let primary = RiskZoneIndex.RouteRisk(hits: [hit("Vila")], sampleCount: 1)
        let alt = RouteAssessment.bestAlternative([primary, partial])
        XCTAssertEqual(alt, .indeterminate)
        XCTAssertNil(RouteAssessment.bestAlternative([]))
        let route = RouteAssessment(primary: primary, alternative: alt, approximate: false)
        let banner = try XCTUnwrap(NotificationService.routeBanner(route, excluding: nil))
        XCTAssertEqual(banner.body, "Área mapeada: Vila\nCobertura do trajeto de carro não confirmada. Rota alternativa não verificada.")
    }

    func testEmptyAndSinglePointRoutes() {
        let index = syntheticIndex()
        let empty = index.routeRisk([])
        XCTAssertFalse(empty.isComplete)
        XCTAssertFalse(empty.isClear)
        XCTAssertEqual(RouteAssessment.state(for: empty), .indeterminate)
        XCTAssertTrue(index.routeRisk([GeoPoint(lat: -22.95, lon: -43.25)]).entersAny)   // um ponto dentro
    }

    func testRouteOnBundledBase() throws {
        let index = try XCTUnwrap(RiskZoneIndex.bundled)
        // Do miolo da Rocinha para 200 m ao norte: sai de dentro da área.
        let rocinha = index.routeRisk([GeoPoint(lat: -22.98966, lon: -43.24858),
                                       GeoPoint(lat: -22.98786, lon: -43.24858)])
        XCTAssertTrue(rocinha.hits.contains { $0.name == "Rocinha" && $0.inside })
        // Areia de Copacabana, 1 km de ponta a ponta: sem favela a menos de 250 m.
        let beach = index.routeRisk([GeoPoint(lat: -22.9715, lon: -43.1900),
                                     GeoPoint(lat: -22.9715, lon: -43.1800)])
        XCTAssertTrue(beach.hits.isEmpty)
        XCTAssertEqual(RouteAssessment.state(for: beach), .indeterminate)
    }

    func testInvalidCoordinatesDoNotCrashAndLongSegmentIsCapped() {
        let index = syntheticIndex()
        // NaN: o segmento é pulado, sem trap em Int().
        _ = index.routeRisk([GeoPoint(lat: .nan, lon: .nan), GeoPoint(lat: -22.95, lon: -43.25)])
        _ = index.routeRisk([GeoPoint(lat: -22.95, lon: -43.25), GeoPoint(lat: .infinity, lon: 0)])
        // Segmento de ~10.000 km: o teto de passos segura o laço.
        let risk = index.routeRisk([GeoPoint(lat: -89, lon: -179), GeoPoint(lat: 89, lon: 179)])
        XCTAssertLessThanOrEqual(risk.samplesOutsideCoverage, RiskZoneIndex.maxStepsPerSegment + 1)
    }

    // MARK: Texto do alerta de rota

    private func hit(_ name: String, _ bairro: String = "B", inside: Bool = true) -> RiskZoneIndex.RouteRisk.Hit {
        .init(name: name, bairro: bairro, inside: inside, closestMeters: inside ? 0 : 120)
    }

    private func assessment(_ hits: [RiskZoneIndex.RouteRisk.Hit], alt: Bool? = nil, approx: Bool = false) -> RouteAssessment {
        RouteAssessment(primary: .init(hits: hits, sampleCount: 1, municipalCoverageVerified: true),
                        alternative: alt.map { $0 ? .clear : .touchesArea }, approximate: approx)
    }

    private func assertBanner(_ banner: (title: String, body: String), file: StaticString = #filePath, line: UInt = #line) {
        for text in [banner.title] + banner.body.components(separatedBy: "\n") {
            XCTAssertTrue(OfferParser.isOwnLine(text), "não casa com ownLineMarkers: \(text)", file: file, line: line)
            XCTAssertFalse(text.contains { $0.isNumber }, "tem dígito: \(text)", file: file, line: line)
            XCTAssertFalse(text.contains("R$"), text, file: file, line: line)
        }
    }

    func testRouteBannerTextForInsideAndNear() throws {
        let inside = try XCTUnwrap(NotificationService.routeBanner(assessment([hit("Rocinha")], alt: true, approx: true), excluding: nil))
        XCTAssertEqual(inside.title, "Rota passa por área mapeada")
        XCTAssertEqual(inside.body, "Área mapeada: Rocinha\nHá rota alternativa fora das áreas.\nEndereço aproximado: a Apple só achou o bairro.")
        assertBanner(inside)

        let near = assessment([hit("Rocinha", inside: false)])
        XCTAssertNil(NotificationService.routeBanner(near, excluding: nil))
        let mixed = assessment([hit("Perto", inside: false), hit("Dentro")])
        XCTAssertFalse(try XCTUnwrap(NotificationService.routeBanner(mixed, excluding: nil)).body.contains("Perto"))
    }

    func testRouteBannerWhenAlternativesAlsoTouchAreas() throws {
        // Rota completa: a linha da alternativa fica sozinha e precisa casar com ownLineMarkers por conta própria.
        let banner = try XCTUnwrap(NotificationService.routeBanner(assessment([hit("Rocinha")], alt: false), excluding: nil))
        XCTAssertEqual(banner.body, "Área mapeada: Rocinha\nAs alternativas também passam por área de risco ou perto dela.")
        assertBanner(banner)
    }

    func testRouteBannerSkipsDestinationZoneByNameAndBairro() throws {
        let route = assessment([hit("Vila Alfa", "Bairro X"), hit("Vila Alfa", "Bairro Y")])
        // Só a do bairro X é a do destino: a homônima do bairro Y continua avisando.
        let banner = try XCTUnwrap(NotificationService.routeBanner(route, excluding: (name: "Vila Alfa", bairro: "Bairro X")))
        XCTAssertEqual(banner.body, "Área mapeada: Vila Alfa")
        // As duas excluídas: nada a avisar.
        XCTAssertNil(NotificationService.routeBanner(assessment([hit("Vila Alfa", "Bairro X")]),
                                                     excluding: (name: "Vila Alfa", bairro: "Bairro X")))
        XCTAssertNil(NotificationService.routeBanner(assessment([]), excluding: nil))
    }

    func testRouteBannerNamesAreDigitFreeDeduplicatedAndNeverEmpty() throws {
        // "Vila 1" e "Vila 2" ficam iguais sem dígito: aparece uma vez. Nome só de número some.
        let dup = try XCTUnwrap(NotificationService.routeBanner(assessment([hit("Vila 1"), hit("Vila 2"), hit("123")]), excluding: nil))
        XCTAssertEqual(dup.body, "Área mapeada: Vila")
        // Tudo vazio: texto de reserva, sem "Área mapeada:  e outras".
        let empty = try XCTUnwrap(NotificationService.routeBanner(assessment([hit("1"), hit("22")]), excluding: nil))
        XCTAssertEqual(empty.body, "Área mapeada: comunidade mapeada")
        assertBanner(dup)
        assertBanner(empty)
    }

    func testRouteBannerListsThreeNamesAndMarksTheRest() throws {
        let many = try XCTUnwrap(NotificationService.routeBanner(
            assessment([hit("A a"), hit("B b"), hit("C c"), hit("D d"), hit("E e")]), excluding: nil))
        XCTAssertEqual(many.body, "Área mapeada: A a, B b, C c e outras")
        assertBanner(many)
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
        XCTAssertTrue(OfferParser.isOwnLine("Área mapeada: Vila de Maio, Bairro"))
        XCTAssertTrue(OfferParser.isOwnLine("Captura parou"))
        XCTAssertTrue(OfferParser.isOwnLine("A leitura das ofertas está desligada. Toque para religar."))
    }

    // MARK: Destino sem município confirmado

    func testDestinationWithoutLocalityAndWithoutAreaIsNil() {
        let index = syntheticIndex()
        // Dentro do retângulo da base, mas sem área a 250 m.
        XCTAssertNil(RiskCheckService.destinationLevel(point: GeoPoint(lat: -22.97, lon: -43.40), locality: .unknown, index: index))
        // Fora do retângulo (baía, Niterói, Caxias): também nil, nunca clear.
        XCTAssertNil(RiskCheckService.destinationLevel(point: GeoPoint(lat: -22.0, lon: -42.0), locality: .unknown, index: index))
    }

    func testDestinationWithoutLocalityInsideAreaIsInside() {
        let level = RiskCheckService.destinationLevel(point: GeoPoint(lat: -22.95, lon: -43.25), locality: .unknown, index: syntheticIndex())
        guard case .inside = level else { return XCTFail("esperava inside, veio \(String(describing: level))") }
    }

    func testDestinationWithoutLocalityNearAreaIsNear() {
        let level = RiskCheckService.destinationLevel(
            point: GeoPoint(lat: -22.95, lon: lonEast(of: -43.245, meters: 100)), locality: .unknown, index: syntheticIndex())
        guard case .near = level else { return XCTFail("esperava near, veio \(String(describing: level))") }
    }

    func testDestinationInRioWithoutAreaIsClear() {
        XCTAssertEqual(RiskCheckService.destinationLevel(point: GeoPoint(lat: -22.97, lon: -43.40), locality: .rio, index: syntheticIndex()), .clear)
    }

    func testDestinationInOtherMunicipalityIsOutsideCoverage() {
        // Mesmo com o ponto dentro de uma área do índice, outro município segue como hoje.
        XCTAssertEqual(RiskCheckService.destinationLevel(point: GeoPoint(lat: -22.95, lon: -43.25), locality: .other, index: syntheticIndex()), .outsideCoverage)
    }

    func testLocalityNormalization() {
        XCTAssertEqual(RiskCheckService.locality(from: nil), .unknown)
        XCTAssertEqual(RiskCheckService.locality(from: " RIO  de Janeiro "), .rio)
        XCTAssertEqual(RiskCheckService.locality(from: "Niterói"), .other)
    }

    func testGeocodingQueryAddsCityOnce() {
        XCTAssertEqual(RiskCheckService.query(for: "Rua Exemplo, 10, Bairro"),
                       "Rua Exemplo, 10, Bairro, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(RiskCheckService.query(for: "Rua Exemplo, Bairro, Rio de Janeiro"),
                       "Rua Exemplo, Bairro, Rio de Janeiro")
    }

    // MARK: Filtro de rota e áreas ignoradas (08/12)

    func testRouteFilterDropsNearHitsBeyondRouteRadius() {
        let lon100 = lonEast(of: -43.245, meters: 100)
        let far = syntheticIndex().routeRisk([GeoPoint(lat: -22.97, lon: lon100), GeoPoint(lat: -22.93, lon: lon100)])
        XCTAssertEqual(far.hits.count, 1)
        XCTAssertTrue(far.keepingHits(within: RiskZoneIndex.routeNearMeters).hits.isEmpty)

        let lon30 = lonEast(of: -43.245, meters: 30)
        let close = syntheticIndex().routeRisk([GeoPoint(lat: -22.97, lon: lon30), GeoPoint(lat: -22.93, lon: lon30)])
        XCTAssertEqual(close.keepingHits(within: RiskZoneIndex.routeNearMeters).hits.map(\.name), ["Quadrado"])
    }

    func testRouteFilterKeepsCrossedAreaAndOnlyChangesHits() {
        let crossing = syntheticIndex().routeRisk([GeoPoint(lat: -22.95, lon: -43.27), GeoPoint(lat: -22.95, lon: -43.23)])
        let filtered = crossing.keepingHits(within: RiskZoneIndex.routeNearMeters)
        XCTAssertEqual(filtered.hits.map(\.name), ["Quadrado"])
        XCTAssertTrue(filtered.entersAny)
        XCTAssertEqual(filtered.sampleCount, crossing.sampleCount)
        XCTAssertEqual(filtered.samplesOutsideCoverage, crossing.samplesOutsideCoverage)
    }

    func testIgnoredZoneIsSkippedForPointAndRoute() {
        let index = syntheticIndex()
        let inside = GeoPoint(lat: -22.95, lon: -43.25)
        XCTAssertEqual(index.classify(inside, ignoring: [RiskZoneIndex.zoneKey("QUADRADO")]), .clear)
        XCTAssertEqual(index.classify(inside, ignoring: [RiskZoneIndex.zoneKey("Outra")]), .inside(name: "Quadrado", bairro: ""))
        let route = index.routeRisk([GeoPoint(lat: -22.95, lon: -43.27), GeoPoint(lat: -22.95, lon: -43.23)],
                                    ignoring: ["quadrado"])
        XCTAssertTrue(route.hits.isEmpty)
        XCTAssertNil(RiskCheckService.destinationLevel(point: inside, locality: .unknown, index: index, ignoring: ["quadrado"]))
        XCTAssertEqual(RiskCheckService.destinationLevel(point: inside, locality: .rio, index: index, ignoring: ["quadrado"]), .clear)
    }

    func testHumaitaOnBundledBaseCanBeIgnored() throws {
        let index = try XCTUnwrap(RiskZoneIndex.bundled)
        XCTAssertEqual(index.zoneName(matching: " humaita "), "Humaitá")
        XCTAssertNil(index.zoneName(matching: "Humaitá Inventado"))
        let point = GeoPoint(lat: -22.9589, lon: -43.2022)
        func name(_ level: RiskLevel) -> String? {
            switch level {
            case .inside(let n, _), .near(let n, _, _): return n
            default: return nil
            }
        }
        XCTAssertEqual(name(index.classify(point)), "Humaitá")
        XCTAssertNotEqual(name(index.classify(point, ignoring: [RiskZoneIndex.zoneKey("Humaitá")])), "Humaitá")
    }
}

import Foundation

/// Coordenada geográfica simples, sem depender de CoreLocation (o núcleo roda em teste puro).
struct GeoPoint: Equatable {
    var lat: Double
    var lon: Double
}

/// Resultado da checagem de um ponto contra as áreas mapeadas.
enum RiskLevel: Equatable {
    /// Dentro do contorno de uma área.
    case inside(name: String, bairro: String)
    /// Fora do contorno, a até `RiskZoneIndex.nearMeters` da borda.
    case near(name: String, bairro: String, meters: Double)
    /// Nenhuma área mapeada dentro do raio.
    case clear
    /// Ponto fora do retângulo coberto pela base (a base do IPP é só do município do Rio).
    case outsideCoverage
}

/// Índice das áreas de favela do município do Rio, em projeção local métrica.
///
/// Fonte: IPP/SABREN "Limite de Favelas 2022" (Data.Rio, CC BY 4.0), 1.072 áreas. A geometria foi
/// simplificada fora do app (Douglas-Peucker, 5 m) e só os anéis externos ficaram: furo vira área,
/// erro para o lado conservador. A delimitação vem de ortofoto de 2019 e não diz qual grupo armado
/// controla a área. Mapa de favela não é mapa de perigo, é o melhor proxy público e baixável.
final class RiskZoneIndex {

    /// Até quantos metros da borda conta como "perto".
    static let nearMeters = 250.0
    /// Lado da célula da grade de busca, em metros.
    private static let cellMeters = 1000.0

    // Projeção equiretangular centrada no Rio. Erro de distância abaixo de 1% dentro do município.
    private static let lat0 = -22.9
    private static let kx = 111_320.0 * cos(lat0 * .pi / 180)
    private static let ky = 110_540.0

    struct Zone {
        let name: String
        let bairro: String
        /// Cada anel em pares x,y (metros) achatados: [x0, y0, x1, y1, ...].
        let rings: [[Double]]
        let minX: Double, minY: Double, maxX: Double, maxY: Double
    }

    let zones: [Zone]
    let source: String
    private var grid: [Int64: [Int]] = [:]
    private let coverMinX, coverMinY, coverMaxX, coverMaxY: Double

    // MARK: Carga

    private struct FileZone: Decodable { let n: String; let b: String; let r: [[Double]] }
    private struct File: Decodable { let fonte: String; let z: [FileZone] }

    enum LoadError: Error { case empty }

    /// `data` no formato gerado pelo script de simplificação: {"fonte", "z":[{"n","b","r":[[lon,lat,...]]}]}.
    convenience init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        let zones: [Zone] = file.z.compactMap { z in
            let rings = z.r.compactMap { flat -> [Double]? in
                guard flat.count >= 8, flat.count % 2 == 0 else { return nil }
                var out = [Double](); out.reserveCapacity(flat.count)
                var i = 0
                while i < flat.count {
                    out.append(flat[i] * Self.kx)        // lon -> x
                    out.append(flat[i + 1] * Self.ky)    // lat -> y
                    i += 2
                }
                return out
            }
            return Self.makeZone(name: z.n, bairro: z.b, rings: rings)
        }
        guard !zones.isEmpty else { throw LoadError.empty }
        self.init(zones: zones, source: file.fonte)
    }

    /// Para teste: anéis em graus, cada um [(lat, lon)].
    convenience init(testZones: [(name: String, rings: [[GeoPoint]])]) {
        let zones = testZones.compactMap { t in
            Self.makeZone(name: t.name, bairro: "", rings: t.rings.map { ring in
                ring.flatMap { [$0.lon * Self.kx, $0.lat * Self.ky] }
            })
        }
        self.init(zones: zones, source: "teste")
    }

    private init(zones: [Zone], source: String) {
        self.zones = zones
        self.source = source
        // Cobertura: retângulo de todas as áreas mais 1 km. Aproxima o município; o serviço de
        // geocodificação também confere a cidade devolvida pela Apple.
        coverMinX = (zones.map(\.minX).min() ?? 0) - 1000
        coverMinY = (zones.map(\.minY).min() ?? 0) - 1000
        coverMaxX = (zones.map(\.maxX).max() ?? 0) + 1000
        coverMaxY = (zones.map(\.maxY).max() ?? 0) + 1000
        // Cada área entra em toda célula que a sua caixa, aumentada do raio de "perto", toca.
        let pad = Self.nearMeters
        for (index, zone) in zones.enumerated() {
            let x0 = Self.cell(zone.minX - pad), x1 = Self.cell(zone.maxX + pad)
            let y0 = Self.cell(zone.minY - pad), y1 = Self.cell(zone.maxY + pad)
            for cx in x0...x1 {
                for cy in y0...y1 {
                    grid[Self.key(cx, cy), default: []].append(index)
                }
            }
        }
    }

    private static func makeZone(name: String, bairro: String, rings: [[Double]]) -> Zone? {
        let valid = rings.filter { $0.count >= 8 }
        guard !valid.isEmpty else { return nil }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for ring in valid {
            var i = 0
            while i < ring.count {
                minX = min(minX, ring[i]); maxX = max(maxX, ring[i])
                minY = min(minY, ring[i + 1]); maxY = max(maxY, ring[i + 1])
                i += 2
            }
        }
        return Zone(name: name, bairro: bairro, rings: valid, minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    private static func cell(_ v: Double) -> Int { Int((v / cellMeters).rounded(.down)) }
    private static func key(_ cx: Int, _ cy: Int) -> Int64 { (Int64(cx) << 32) | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: cy))) }

    // MARK: Consulta

    /// Chave de uma área para a lista de ignoradas: nome sem acento e sem caixa.
    static func zoneKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Nome oficial da área cujo nome bate com `text` (sem acento e sem caixa). nil = não existe na base.
    func zoneName(matching text: String) -> String? {
        let key = Self.zoneKey(text)
        guard !key.isEmpty else { return nil }
        return zones.first { Self.zoneKey($0.name) == key }?.name
    }

    /// Classifica um ponto: dentro, perto (com a distância da borda mais próxima), limpo ou fora da cobertura.
    /// `ignoring` = chaves (`zoneKey`) de áreas que o usuário marcou como não sendo de risco.
    func classify(_ point: GeoPoint, ignoring: Set<String> = []) -> RiskLevel {
        let px = point.lon * Self.kx, py = point.lat * Self.ky
        guard px >= coverMinX, px <= coverMaxX, py >= coverMinY, py <= coverMaxY else { return .outsideCoverage }
        guard let candidates = grid[Self.key(Self.cell(px), Self.cell(py))] else { return .clear }

        var nearest: (zone: Zone, meters: Double)?
        for index in candidates {
            let zone = zones[index]
            if !ignoring.isEmpty, ignoring.contains(Self.zoneKey(zone.name)) { continue }
            let inBox = px >= zone.minX && px <= zone.maxX && py >= zone.minY && py <= zone.maxY
            if inBox, zone.rings.contains(where: { Self.ringContains($0, px, py) }) {
                return .inside(name: zone.name, bairro: zone.bairro)
            }
            // Caixa longe demais: pula o cálculo de distância.
            let dx = max(zone.minX - px, 0, px - zone.maxX)
            let dy = max(zone.minY - py, 0, py - zone.maxY)
            guard (dx * dx + dy * dy).squareRoot() <= Self.nearMeters else { continue }
            let d = zone.rings.map { Self.ringDistance($0, px, py) }.min() ?? .infinity
            if d <= Self.nearMeters, d < (nearest?.meters ?? .infinity) { nearest = (zone, d) }
        }
        if let nearest { return .near(name: nearest.zone.name, bairro: nearest.zone.bairro, meters: nearest.meters) }
        return .clear
    }

    /// Ray casting par-ímpar. O anel pode vir fechado (último = primeiro) ou não.
    static func ringContains(_ ring: [Double], _ px: Double, _ py: Double) -> Bool {
        let n = ring.count / 2
        var inside = false
        var j = n - 1
        for i in 0..<n {
            let xi = ring[2 * i], yi = ring[2 * i + 1]
            let xj = ring[2 * j], yj = ring[2 * j + 1]
            if (yi > py) != (yj > py), px < (xj - xi) * (py - yi) / (yj - yi) + xi {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// Menor distância (metros) do ponto a qualquer aresta do anel.
    static func ringDistance(_ ring: [Double], _ px: Double, _ py: Double) -> Double {
        let n = ring.count / 2
        var best = Double.infinity
        var j = n - 1
        for i in 0..<n {
            let ax = ring[2 * j], ay = ring[2 * j + 1]
            let bx = ring[2 * i], by = ring[2 * i + 1]
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2))
            let cx = ax + t * dx - px, cy = ay + t * dy - py
            best = min(best, (cx * cx + cy * cy).squareRoot())
            j = i
        }
        return best
    }

    // MARK: Rota

    /// Áreas tocadas por um trajeto, na ordem em que aparecem ao longo dele.
    struct RouteRisk: Equatable {
        struct Hit: Equatable {
            let name: String
            let bairro: String
            /// true = o trajeto entra no contorno. false = só passa a até `nearMeters` da borda.
            var inside: Bool
            /// Menor distância à borda entre as amostras. 0 quando entra.
            var closestMeters: Double
        }
        var hits: [Hit] = []
        /// Quantos pontos do trajeto caíram fora da cobertura da base (rota que sai do município).
        var samplesOutsideCoverage = 0
        var sampleCount = 0
        var isComplete: Bool { sampleCount > 0 && samplesOutsideCoverage == 0 }
        // O retângulo inclui outros municípios e a baía. A base atual não traz o limite municipal.
        var municipalCoverageVerified = false
        var isClear: Bool { isComplete && municipalCoverageVerified && hits.isEmpty }
        var entersAny: Bool { hits.contains(where: \.inside) }

        /// Só o que importa para a rota: áreas em que o trajeto entra ou passa a até `meters` da borda.
        /// Passar a 200 m de uma área pequena numa avenida não é passar pela área (caso Humaitá, 08/12).
        func keepingHits(within meters: Double) -> RouteRisk {
            var copy = self
            copy.hits = hits.filter { $0.inside || $0.closestMeters <= meters }
            return copy
        }
    }

    /// Distância máxima da borda para uma área entrar no alerta de rota. O destino continua com `nearMeters`.
    static let routeNearMeters = 50.0

    /// Passo da amostragem ao longo do trajeto. Bem abaixo do raio de "perto" (250 m): uma área cruzada
    /// aparece como "perto" no mínimo, mesmo que o passo pule o miolo de uma área estreita.
    static let routeStepMeters = 25.0
    static let maxStepsPerSegment = 4_000

    /// Percorre a polilinha em passos de `routeStepMeters` e classifica cada amostra.
    /// Custo: classify é de microssegundos, então uma rota de 10 km (400 amostras) leva poucos milissegundos.
    func routeRisk(_ path: [GeoPoint], ignoring: Set<String> = []) -> RouteRisk {
        var result = RouteRisk()
        var byKey: [String: Int] = [:]           // chave nome|bairro -> posição em hits (ordem de aparição)

        func take(_ point: GeoPoint) {
            result.sampleCount += 1
            switch classify(point, ignoring: ignoring) {
            case .outsideCoverage:
                result.samplesOutsideCoverage += 1
            case .clear:
                break
            case .inside(let name, let bairro):
                record(name, bairro, inside: true, meters: 0)
            case .near(let name, let bairro, let meters):
                record(name, bairro, inside: false, meters: meters)
            }
        }
        func record(_ name: String, _ bairro: String, inside: Bool, meters: Double) {
            let key = name + "|" + bairro
            if let i = byKey[key] {
                result.hits[i].inside = result.hits[i].inside || inside
                result.hits[i].closestMeters = min(result.hits[i].closestMeters, meters)
            } else {
                byKey[key] = result.hits.count
                result.hits.append(.init(name: name, bairro: bairro, inside: inside, closestMeters: meters))
            }
        }

        guard let first = path.first else { return result }
        take(first)
        for (a, b) in zip(path, path.dropFirst()) {
            let dx = (b.lon - a.lon) * Self.kx, dy = (b.lat - a.lat) * Self.ky
            let length = (dx * dx + dy * dy).squareRoot()
            // Coordenada inválida (NaN, infinito) não vira passo: pula o segmento em vez de dar trap em Int().
            guard length.isFinite else {
                result.samplesOutsideCoverage += 1
                continue
            }
            // Teto de 4.000 passos por segmento (100 km). Segmento de rota real é de dezenas de metros.
            let steps = min(Self.maxStepsPerSegment, max(1, Int((length / Self.routeStepMeters).rounded(.up))))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                take(GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
            }
        }
        return result
    }

    // MARK: Base embutida

    /// Carrega `areas_risco_rio.json` do pacote do app uma vez. nil se o arquivo faltar ou não decodificar.
    static let bundled: RiskZoneIndex? = {
        guard let url = Bundle(for: RiskZoneIndex.self).url(forResource: "areas_risco_rio", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? RiskZoneIndex(data: data)
    }()
}

import Foundation

/// Link universal do Waze para abrir a navegação a partir do app (Fase 1, pedido de 12/12/2026).
///
/// Limites medidos na documentação do Waze (`developers.google.com/waze/deeplinks`, lida em 12/12/2026):
/// um destino por link, a origem é sempre a posição atual, sem parada e sem texto livre na tela.
/// Embarque e destino viram dois links, um de cada vez. O app só monta o link: quem abre é o toque do
/// motorista, o iOS não deixa app em segundo plano abrir outro app.
///
/// HIPÓTESES não testadas no aparelho: `vehicle_type=motorcycle` ser respeitado no Brasil e quantos toques
/// o Waze ainda pede depois de abrir o link.
enum WazeLink {
    /// Um município acrescentado pela busca por região não confirma o endereço original.
    /// Só aceita a sequência rua, número, [bairro,] município, [UF, Brasil].
    static func matches(_ address: String, street: String?, number: String?, city: String?) -> Bool {
        guard let number else { return false }
        return compare(address, street: street, number: number, city: city)
    }

    private static func compare(_ address: String, street: String?, number: String?, city: String?,
                                numberedStreet: Bool = false) -> Bool {
        guard let street, let city else { return false }
        func words(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        func road(_ value: String) -> String {
            var parts = words(value).split(separator: " ").map(String.init)
            guard let first = parts.first, parts.count >= 2 else { return "" }
            parts[0] = ["r": "rua", "av": "avenida", "estr": "estrada", "tv": "travessa"][first] ?? first
            return parts.joined(separator: " ")
        }
        func door(_ value: String) -> Int? {
            let digits = value.replacingOccurrences(of: ".", with: "")
            guard digits.allSatisfy(\.isNumber), let n = Int(digits), n > 0 else { return nil }
            return n
        }
        let suffix: Substring
        if let number {
            let pattern = #"(?i)[,\s]+(?:n[º°o.]?\s*)?([0-9]+(?:\.[0-9]{3})*)\s*[,–-]\s*(.+)$"#
            guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(
                in: address, range: NSRange(address.startIndex..., in: address)),
                  let full = Range(match.range, in: address),
                  let n = Range(match.range(at: 1), in: address),
                  let tail = Range(match.range(at: 2), in: address),
                  let expected = door(String(address[n])), expected == door(number),
                  !road(street).isEmpty, road(String(address[..<full.lowerBound])) == road(street)
            else { return false }
            suffix = address[tail]
        } else {
            guard numberedStreet || !address.contains(where: \.isNumber), let comma = address.firstIndex(of: ","),
                  !road(street).isEmpty, road(String(address[..<comma])) == road(street) else { return false }
            suffix = address[comma...]
        }
        var regions = suffix.split(whereSeparator: { ",–-/".contains($0) }).map { words(String($0)) }
        if regions.last == "brasil" { regions.removeLast() }
        if regions.last == "rj" { regions.removeLast() }
        guard let municipality = regions.last, !municipality.isEmpty,
              regions.count <= 2, regions.allSatisfy({ $0.count > 1 && !$0.contains(where: \.isNumber) })
        else { return false }
        return municipality == words(city)
    }

    /// Uma rua sem número permite apenas visualizar o trajeto aproximado, nunca iniciar a navegação.
    static func matchesStreetOnly(_ address: String, street: String?, city: String?) -> Bool {
        compare(address, street: street, number: nil, city: city)
    }

    /// Como `matchesStreetOnly`, aceitando algarismo no nome da rua ("Rua 24 de Maio"). Número de porta continua recusado.
    static func matchesUnnumbered(_ address: String, street: String?, city: String?) -> Bool {
        compare(address, street: street, number: nil, city: city, numberedStreet: true)
    }

    private static let base = "https://waze.com/ul"

    /// Navegação até uma coordenada. `navigate=yes` pede para iniciar a guiagem sem passar pela busca.
    static func navigate(latitude: Double, longitude: Double, motorcycle: Bool = true) -> URL? {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        var parts = ["ll=\(coordinate(latitude)),\(coordinate(longitude))", "navigate=yes"]
        if motorcycle { parts.append("vehicle_type=motorcycle") }
        return URL(string: base + "?" + parts.joined(separator: "&"))
    }

    /// Busca por texto. Nunca leva `navigate=yes`: o Waze escolhe o primeiro resultado do texto, que pode
    /// ser outro lugar, então o motorista confere o destino antes de iniciar.
    static func search(address: String, motorcycle: Bool = true) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var parts = ["q=\(encode(text))"]
        if motorcycle { parts.append("vehicle_type=motorcycle") }
        return URL(string: base + "?" + parts.joined(separator: "&"))
    }

    /// O endereço da oferta traz número de porta? Se traz e a Apple devolveu só a rua, o ponto pode estar a
    /// quilômetros (avenida comprida), então não serve para guiar direto. Na dúvida diz que sim: o custo é só
    /// abrir o Waze na busca. CEP e nome de rua com data ("7 de") não contam.
    static func hasHouseNumber(_ address: String) -> Bool {
        address.range(of: #"[,\s]\s*(?:n\S{0,2}\s*)?\d[\d.]{0,5}(?!\d|\.\d|-\d{3}|\s+de\b)"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Seis casas, ponto decimal em qualquer idioma do aparelho, sem "-0.000000".
    private static func coordinate(_ value: Double) -> String {
        let rounded = (value * 1_000_000).rounded() / 1_000_000
        return String(format: "%.6f", rounded == 0 ? 0 : rounded)
    }

    /// Só letras, números e `-._~` passam. O resto vira %XX em UTF-8: `&`, `#`, `+` e `?` do endereço não
    /// podem virar parâmetro nem espaço.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

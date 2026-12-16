import Foundation

/// Letra cirílica que parece latina. Há relato no fórum da Apple (thread 851862) de o Vision do iOS 27 devolver
/// essas letras em texto latino. "R$" ou "km" com a letra errada deixaria de ser tarifa ou distância. Não medido
/// neste app: o contador do diagnóstico responde. Só letra entra aqui, nunca algarismo, para não inventar número.
enum Homoglyphs {
    private static let latin: [Character: Character] = [
        "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E", "\u{041D}": "H", "\u{0406}": "I",
        "\u{0408}": "J", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O", "\u{0420}": "P", "\u{0405}": "S",
        "\u{0422}": "T", "\u{0425}": "X", "\u{0423}": "Y", "\u{0430}": "a", "\u{0441}": "c", "\u{0435}": "e",
        "\u{0456}": "i", "\u{0458}": "j", "\u{043A}": "k", "\u{043C}": "m", "\u{043E}": "o", "\u{0440}": "p",
        "\u{0455}": "s", "\u{0442}": "t", "\u{0445}": "x", "\u{0443}": "y",
    ]

    static func fold(_ lines: [String]) -> (lines: [String], replaced: Int) {
        var replaced = 0
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            // Quase toda linha não tem nenhuma.
            guard line.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) else {
                out.append(line)
                continue
            }
            out.append(String(line.map { character -> Character in
                guard let match = latin[character] else { return character }
                replaced += 1
                return match
            }))
        }
        return (out, replaced)
    }
}

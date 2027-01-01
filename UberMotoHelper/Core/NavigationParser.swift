import Foundation

/// O que a tela do Uber diz sobre a corrida, sem ser uma oferta nova.
///
/// Textos REAIS, lidos pelo OCR no iPhone entre 07/12 e 14/12/2026 e conferidos contra as viagens do portal:
///   painel a caminho do embarque: "8 min" / "3,2 km" / "Encontro com <nome>"
///   painel da viagem:             "9 min" / "5,9 km" / "Destino de <nome>"
///   cartão depois do Radar:       "Viagem encontrada" / oferta / "Iniciar navegação"
/// Nos 17 registros com um dos dois primeiros cabeçalhos, nenhum era oferta: o OCR juntava um valor de outra
/// parte da tela com as distâncias do painel. O nome do passageiro nunca sai daqui.
/// Frases como "Próxima viagem", "Cheguei" e as etapas da 99 ainda não foram vistas. Não presumir.
struct NavigationReading: Equatable, Sendable {
    enum Stage: String, Codable, Sendable { case toPickup, toDestination }
    let stage: Stage
    /// Restante informado pela plataforma. nil = o OCR não leu.
    let minutes: Double?
    let km: Double?
}

enum NavigationParser {

    private static let offerButtons = ["aceitar", "tenho interesse", "iniciar navega", "viagem encontrada"]
    private static let header = try! NSRegularExpression(
        pattern: #"^\W{0,3}(encontro com|destino de)\s+\p{L}"#, options: [.caseInsensitive])
    private static let onlyMinutes = try! NSRegularExpression(
        pattern: #"^\D{0,3}(?:(\d{1,2})\s*h\s*)?(\d{1,3})\s*min\.?$"#, options: [.caseInsensitive])
    private static let onlyHours = try! NSRegularExpression(
        pattern: #"^\D{0,3}(\d{1,2})\s*h$"#, options: [.caseInsensitive])
    private static let onlyDistance = try! NSRegularExpression(pattern: #"^\D{0,3}(\d{1,3}(?:[.,]\d)?)\s*(km|m)$"#)
    private static let together = try! NSRegularExpression(
        pattern: #"^\D{0,3}(?:(\d{1,2})\s*h\s*)?(\d{1,3})\s*min\D{1,5}(\d{1,3}(?:[.,]\d)?)\s*(km|m)$"#)

    /// nil = a tela não é o painel de navegação, ou há um cartão de oferta por cima dele.
    static func read(_ raw: [String]) -> NavigationReading? {
        let lines = raw.map { $0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !OfferParser.isOwnLine($0) }
        guard !lines.contains(where: { line in offerButtons.contains { line.lowercased().contains($0) } }),
              let index = lines.lastIndex(where: { groups(header, $0) != nil }),
              let title = groups(header, lines[index])?[1] else { return nil }
        // O painel fica logo acima do cabeçalho. Mais longe que isso já é mapa ou instrução de curva.
        var minutes: Double?
        var km: Double?
        for line in lines[max(0, index - 3)..<index].reversed() {
            if minutes == nil, km == nil, let m = groups(together, line) {
                minutes = (Double(m[1]) ?? 0) * 60 + (Double(m[2]) ?? 0)
                km = distance(m[3], m[4])
            } else if minutes == nil, let m = groups(onlyMinutes, line) {
                minutes = (Double(m[1]) ?? 0) * 60 + (Double(m[2]) ?? 0)
            } else if minutes == nil, let m = groups(onlyHours, line) {
                minutes = (Double(m[1]) ?? 0) * 60
            } else if km == nil, let m = groups(onlyDistance, line) {
                km = distance(m[1], m[2])
            }
        }
        // Sem tempo nem distância, o cabeçalho pode ser um pedaço de endereço ("Destino de ...").
        guard minutes != nil || km != nil else { return nil }
        return NavigationReading(stage: title.lowercased().hasPrefix("encontro") ? .toPickup : .toDestination,
                                 minutes: minutes, km: km)
    }

    /// Oferta recebida durante a navegação: tira o painel que sobra embaixo do botão. A distância dele virava uma
    /// terceira perna e a oferta inteira era descartada. Sem botão seguido de painel, nada muda.
    static func withoutPanelBelowOffer(_ raw: [String]) -> [String] {
        guard let panel = raw.lastIndex(where: { groups(header, $0.trimmingCharacters(in: .whitespaces)) != nil }),
              let button = raw[..<panel].lastIndex(where: { line in
                  ["aceitar", "tenho interesse", "iniciar navega"].contains { line.lowercased().contains($0) }
              }) else { return raw }
        return Array(raw[...button])
    }

    /// Cartão que a Uber mostra depois de escolher o motorista no Radar. Os dois textos precisam aparecer.
    /// Apoio: 2 leituras reais, 1 conferida no portal (a outra é de um dia ainda sem portal).
    static func isAcceptedCard(_ raw: [String]) -> Bool {
        let lines = raw.filter { !OfferParser.isOwnLine($0) }.map { $0.lowercased() }
        return lines.contains { $0.contains("viagem encontrada") } && lines.contains { $0.contains("iniciar navega") }
            && !lines.contains { $0.contains("tenho interesse") || $0.contains("aceitar") }
    }

    /// Basta um dos dois textos. Serve só para calar a volta de uma oferta já avisada, nunca para marcar aceite.
    static func mentionsAccepted(_ raw: [String]) -> Bool {
        let lines = raw.filter { !OfferParser.isOwnLine($0) }.map { $0.lowercased() }
        return lines.contains { $0.contains("viagem encontrada") || $0.contains("iniciar navega") }
            && OfferParser.uberButton(in: raw) == nil
    }

    private static func distance(_ value: String, _ unit: String) -> Double? {
        guard let n = Double(value.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return unit == "m" ? n / 1_000 : n
    }

    private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}

/// Frases curtas de interface que faltam conhecer (próxima viagem, espera, cancelamento, etapas da 99).
/// Só passam palavras desta lista. O resto da linha vira "…", então nome, rua e valor não são gravados.
enum ScreenVocabulary {
    private static let triggers: Set<String> = [
        "próxima", "proxima", "próximo", "proximo", "fila", "aguarde", "aguardando", "cheguei", "chegou", "iniciar", "deslize",
        "finalizar", "concluir", "concluída", "encerrada", "cancelada", "cancelou", "cancelar", "cancelado", "alterado",
        "alterada", "alterou", "atualizado", "retirada", "retirar", "coletar", "coleta", "entregar", "entregue",
        "pedido", "parada", "paradas", "embarque", "desembarque", "encontrada", "aceita", "confirmada",
    ]
    private static let connectors: Set<String> = [
        "a", "o", "ao", "à", "de", "do", "da", "e", "em", "no", "na", "para", "por", "com", "foi", "sua", "seu", "você",
        "viagem", "viagens", "corrida", "destino", "encontro", "passageiro", "cliente", "loja", "navegação", "código",
        "confirmar", "depois", "desta", "atual", "nova", "novo", "usuário", "minutos", "espera", "tempo", "rota", "endereço",
    ]

    static func phrases(in lines: [String]) -> Set<String> {
        var out = Set<String>()
        for line in lines where line.count <= 60 && !OfferParser.isOwnLine(line) {
            let words = line.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard (1...9).contains(words.count), words.contains(where: triggers.contains) else { continue }
            var kept: [String] = []
            for word in words {
                let safe = triggers.contains(word) || connectors.contains(word) ? word : "…"
                if !(safe == "…" && kept.last == "…") { kept.append(safe) }
            }
            out.insert(kept.joined(separator: " "))
        }
        return out
    }
}

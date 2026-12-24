import Foundation

/// Telas da Lalamove, conferidas em prints REAIS de 18/12/2026 (Rio). O texto do OCR do iPhone ainda não foi visto.
///   detalhe:   "Colete agora" / "Aprox. ~3 km de você" / "Agrupado" / "6.7 km" / bairro e rua da coleta
///              / bairro e rua da entrega / "Endereço completo fornecido após a partida" / "LalaGo" / "R$11,74"
///              / "Recebido via crédito" / "Deslize para aceitar o pedido"
///              Outra forma, do mesmo dia: "900 m" no lugar do km, "R$7,00 + 6,00" e, no lugar do botão de deslizar,
///              "8s" / "Vamos começar!" / "Seja o primeiro a começar" / "Começar agora"
///   lista:     "(~3 km) Colete agora" / "Agrupado" / bairro / bairro / "LalaGo" / "R$11,74", um cartão sob o outro
///   registros: "Em andamento" / "1.6 km" / "# <número>" / bairro / bairro / "R$10,80"
/// Ao contrário da Uber, o valor fica EMBAIXO da distância, e nenhuma dessas telas mostra o tempo da entrega.
/// Premissa: o "6.7 km" do detalhe vai da coleta à entrega, sem a busca. Coleta agendada e pedido com mais de duas
/// paradas ainda não foram vistos: não são lidos.
enum LalamoveParser {

    /// Um pedido da lista. Sem o km da entrega não há lucro nem cor: só o custo da coleta e o limite de `hint`.
    struct Card: Equatable, Sendable {
        let pickupKm: Double
        let fare: Double
        let pickupBairro: String?
        let destinationBairro: String?

        func pickupCost(perKm cost: Double) -> Double { pickupKm * cost }

        /// Até quantos km de entrega o pedido ainda paga a meta de R$/km, contando a ida até a coleta. A lista não
        /// mostra essa distância. Zero ou menos: a coleta sozinha já derruba o pedido.
        func maxTripKm(goalPerKm goal: Double) -> Double { fare / max(goal, 0.01) - pickupKm }

        enum Hint: Equatable { case upTo(Double), borderline, tooFar, overLimit }

        /// O que dá para dizer sem o km da entrega, com as mesmas regras de cor da oferta: "tooFar" e "overLimit" só
        /// quando o pedido aberto sairia vermelho com qualquer entrega de 0,5 km ou mais.
        func hint(settings: CostSettings) -> Hint {
            let reasons = settings.limits.reasons(for: ParsedOffer(fare: fare, pickupKm: pickupKm, tripKm: 0))
            if reasons.contains(where: { $0.ceiling == .red }) { return .overLimit }
            let floor = settings.limits.minPerKm
            if maxTripKm(goalPerKm: max(settings.minRevenuePerKm * settings.yellowTolerance, floor)) < 0.5 { return .tooFar }
            let limit = maxTripKm(goalPerKm: max(settings.minRevenuePerKm, floor))
            return limit < 0.5 ? .borderline : .upTo((limit * 10 + 0.000_1).rounded(.down) / 10)   // para baixo: não prometer
        }
    }

    enum Screen: Equatable {
        case offer(ParsedOffer)
        /// Só os cartões lidos por inteiro. Pode vir vazia.
        case list([Card])
        /// Tela da Lalamove sem oferta legível, com o motivo para o diagnóstico.
        case other(String)
    }

    // Antes do número só entra o que a tela mostra: espaço, parêntese e til (ou traço, que é til mal lido). Em "l6.7 km" e
    // "|6.7 km" o primeiro sinal é um 1 mal lido, e ler 6,7 pintaria de verde uma corrida de 16,7. A Lalamove não mostra
    // R$/km para conferir, como a Uber.
    private static let away = try! NSRegularExpression(
        pattern: #"aprox\.?[\s~≈∼˜–—-]{0,4}(?<!\.)(\d{1,3}(?:[.,]\d)?)\s*(km|m)\s+de\s+voc"#, options: [.caseInsensitive])
    private static let cardHeader = try! NSRegularExpression(
        pattern: #"^[\s(~≈∼˜–—=-]{0,4}(\d{1,3}(?:[.,]\d)?)\s*(km|m)\W{0,4}colete\s+agora"#, options: [.caseInsensitive])
    // Cabeçalho quebrado em duas linhas pelo OCR: "(~3 km)" numa e "Colete agora" na seguinte.
    private static let cardKm = try! NSRegularExpression(
        pattern: #"^[\s(~≈∼˜–—=-]{0,4}(\d{1,3}(?:[.,]\d)?)\s*(km|m)\s*[)）]?\s*$"#, options: [.caseInsensitive])
    // "M" maiúsculo fica de fora, como no OfferParser: é de endereço, não de metro.
    private static let onlyKm = try! NSRegularExpression(
        pattern: #"^(\d{1,3}(?:[.,]\d)?)\s*(km|Km|KM|m)$"#)
    private static let currency = try! NSRegularExpression(pattern: #"R\s?\$\s*\d"#, options: [.caseInsensitive])
    // Com centavos. Sem eles, "R$990" pode ser 9,90.
    private static let money = try! NSRegularExpression(
        pattern: #"R\s?\$\s*(\d{1,3}(?:\.\d{3})+,\d{2}|\d+[.,]\d{2})(?!\d)"#, options: [.caseInsensitive])
    private static let extra = try! NSRegularExpression(
        pattern: #"^\s*\+\s*(?:R\s?\$\s*)?(\d{1,3}(?:\.\d{3})+,\d{2}|\d+[.,]\d{2})(?!\d)"#, options: [.caseInsensitive])
    private static let orderNumber = try! NSRegularExpression(pattern: #"#\s*\d{12,}"#)
    private static let country = try! NSRegularExpression(pattern: #"Bras\S{0,3}$"#, options: [.caseInsensitive])
    private static let postalCode = try! NSRegularExpression(pattern: #"^\d{5}-?\d{3}$"#)

    /// nil = não é tela da Lalamove, e as regras da Uber e da 99 seguem como antes.
    static func read(_ raw: [String]) -> Screen? {
        let lines = raw.map(OfferParser.normalize).filter { !$0.isEmpty && !OfferParser.isOwnLine($0) }
        let lower = lines.map { $0.lowercased() }
        // Aviso da Lalamove por cima do cartão da Uber ou da 99: o botão do cartão fica embaixo, e quem manda é ele.
        // Aviso da Uber por cima da Lalamove é o contrário: o botão fica em cima e a tela continua sendo da Lalamove.
        guard let signal = lines.indices.last(where: { isSignal(lines[$0], lower[$0]) }) else { return nil }
        if let button = lines.indices.last(where: { isOtherButton(lower, at: $0) }), button > signal { return nil }
        if let index = lines.firstIndex(where: { groups(away, $0) != nil }),
           lower.contains(where: { $0.contains("colete agora") }) {
            return detail(lines, lower, awayAt: index)
        }
        let headers = headerIndices(lines)
        if !headers.isEmpty { return .list(cards(lines, headers: headers)) }
        return .other("tela da Lalamove sem oferta")
    }

    /// "LalaGo" com espaço é o mesmo serviço: o OCR às vezes separa as duas palavras.
    private static func isLalaGo(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("lalago") || lower.contains("lala go")
    }

    /// Cabeçalho inteiro numa linha, ou o km entre parênteses e "Colete agora" na linha de baixo.
    private static func headerIndices(_ lines: [String]) -> [Int] {
        lines.indices.filter { i in
            groups(cardHeader, lines[i]) != nil
                || (groups(cardKm, lines[i]) != nil && i + 1 < lines.count
                    && lines[i + 1].lowercased().hasPrefix("colete"))
        }
    }

    /// Um sinal basta: a aba é texto miúdo e pode não ser lida. Tela da Lalamove que sobrasse para a regra da Uber
    /// juntaria o valor de um pedido com a distância de outros. O botão de deslizar fica fora: outra plataforma pode ter um.
    private static func isSignal(_ line: String, _ lower: String) -> Bool {
        isLalaGo(line) || ["fazer pedidos", "colete agora"].contains(where: lower.contains)
            || lower == "em andamento" || groups(orderNumber, line) != nil
    }

    /// "aceitar o pedido" logo abaixo de "Deslize para" é o botão da Lalamove quebrado em duas linhas pelo OCR.
    private static func isOtherButton(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if line.hasPrefix("aceitar") { return index == 0 || !lines[index - 1].hasPrefix("deslize para") }
        return ["tenho interesse", "viagem encontrada", "iniciar navega"].contains(where: line.contains)
    }

    /// Número de porta, procurado depois do nome da rua: em "Rua 13, Bairro" o 13 é a rua.
    static func hasDoor(_ address: String) -> Bool {
        guard let comma = address.firstIndex(of: ",") else { return false }
        return WazeLink.hasHouseNumber(String(address[comma...]))
    }

    /// Valor sem "R$" em qualquer posição da linha, inclusive com dígito lido como letra ("6,OO"): pedaço de
    /// "R$7,00 + 6,00" que o OCR separou, ou acréscimo mal lido.
    private static let loose = try! NSRegularExpression(pattern: #"[0-9OoIl|]{1,4}[.,][0-9OoIl|]{2}"#)

    private static func hasMoney(_ line: String) -> Bool { groups(currency, line) != nil }

    private static func isFareLine(_ line: String) -> Bool {
        hasMoney(line) && !OfferParser.isIgnoredFareLine(line, allowingExtra: true)
    }

    /// Valores em reais, com o acréscimo somado ("R$7,00 + 6,00" são 13,00), na mesma linha ou na de baixo.
    /// nil = há um valor ou acréscimo que não deu para ler por inteiro, e então nenhum é confiável.
    private static func fares(in lines: [String]) -> [Double]? {
        var out: [Double] = []
        var afterValue = false
        for (index, line) in lines.enumerated() {
            if isPriceIcon(line), [index - 1, index + 1].contains(where: { lines.indices.contains($0) && hasMoney(lines[$0]) }) {
                continue
            }
            if OfferParser.isIgnoredFareLine(line, allowingExtra: true) {
                afterValue = false
                continue
            }
            var rest = line
            if afterValue && line.hasPrefix("+") {
                // Acréscimo na linha de baixo, com ou sem "R$".
            } else if hasMoney(line) {
                guard let value = take(money, from: &rest) else { return nil }
                out.append(value)
            } else {
                // Linha sem letra e com algarismo ("6 00", "6,0") é valor quebrado, não endereço nem texto da tela.
                let broken = !line.contains(where: { $0.isLetter }) && line.contains(where: { $0.isNumber })
                guard groups(loose, line) == nil, !broken else { return nil }
                afterValue = false
                continue
            }
            while let more = take(extra, from: &rest) { out[out.count - 1] += more }
            // Sobrou algarismo, "+" ou valor solto: é um acréscimo mal lido, e o total sairia menor.
            guard !rest.contains(where: { $0.isNumber || $0 == "+" }), groups(loose, rest) == nil else { return nil }
            afterValue = true
        }
        return out.allSatisfy(OfferParser.fareRange.contains) ? out : nil
    }

    /// O "i" de informação e a seta de tarifa alta, ao lado do valor, saem do OCR como "1" sozinho (22/12/2026).
    /// Só encostado no valor, e só o 1: outro algarismo solto pode ser pedaço de valor.
    private static func isPriceIcon(_ line: String) -> Bool { ["1", "①"].contains(line) }

    /// Primeiro valor que casa. `text` fica só com o que vem depois dele.
    private static func take(_ regex: NSRegularExpression, from text: inout String) -> Double? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let full = Range(match.range, in: text), let digits = Range(match.range(at: 1), in: text),
              let value = OfferParser.number(String(text[digits])) else { return nil }
        text = String(text[full.upperBound...])
        return value
    }

    // MARK: - Detalhe

    private static func detail(_ lines: [String], _ lower: [String], awayAt: Int) -> Screen {
        // O botão fica fixo embaixo. Sem ele, o pedido já foi aceito ou a tela está em transição.
        let screen = lower.joined(separator: " ").replacingOccurrences(of: "ç", with: "c")
        guard ["deslize para aceitar", "comecar agora"].contains(where: screen.contains) else {
            return .other("pedido da Lalamove sem o botão de aceite")
        }
        guard let near = groups(away, lines[awayAt]), let pickupKm = km(near[1], near[2]) else {
            return .other("pedido da Lalamove sem a distância da coleta")
        }
        // Um valor só, e abaixo do km da entrega. Dois valores diferentes: melhor não ler do que ler errado.
        let trips = lines.indices.compactMap { i -> (Int, [String])? in
            guard i > awayAt, let g = groups(onlyKm, lines[i]) else { return nil }
            return (i, g)
        }
        // Escala de mapa em metros ("200 m") não derruba um km de entrega lido; dois km, ou dois metros, derrubam.
        let kmTrips = trips.filter { $0.1[2].lowercased() == "km" }
        let chosen = kmTrips.isEmpty ? trips : kmTrips
        guard chosen.count == 1, let trip = chosen.first,
              let tripKm = km(trip.1[1], trip.1[2]), tripKm > 0 else {
            return .other("pedido da Lalamove sem o km da entrega")
        }
        let tripAt = trip.0
        let below = Array(lines[(tripAt + 1)...])
        guard let values = fares(in: below), let fare = values.first,
              values.allSatisfy({ abs($0 - fare) < 0.005 }) else {
            return .other("pedido da Lalamove sem valor único")
        }
        let end = below.firstIndex { line in
            let text = line.lowercased()
            return text.contains("completo fornecido") || isLalaGo(line) || isFareLine(line)
        }
        let stops = addresses(Array(below[..<(end ?? below.count)]))
        var offer = ParsedOffer(fare: fare, pickupKm: pickupKm, tripKm: tripKm)
        offer.isLalamove = true
        // Pedido agrupado com três ou mais paradas: a primeira é a coleta e a última o destino final.
        if stops.count >= 2 {
            offer.pickupAddress = stops.first
            offer.destinationAddress = stops.last
        }
        return .offer(offer)
    }

    /// Cada parada é o bairro numa linha e o endereço nas seguintes, até "Brasil". Qualquer desvio devolve vazio.
    private static func addresses(_ block: [String]) -> [String] {
        var out: [String] = [], current: [String] = [], headings = 0
        for line in block {
            if current.isEmpty, !line.contains(",") {
                if line.filter(\.isLetter).count >= 3 { headings += 1 }     // menos que isso é ícone lido como letra
                continue
            }
            current.append(line)
            if groups(country, line) != nil {
                guard headings == 1 else { return [] }
                out.append(unmasked(current.joined(separator: " ")))
                current = []
                headings = 0
            } else if current.count == 4 { return [] }
        }
        return current.isEmpty && headings == 0 ? out : []
    }

    /// Tira o número e o CEP que a Lalamove esconde com asteriscos. Fica a rua, sem porta.
    /// "Rua Exemplo, *** - Bairro, Rio de Janeiro - RJ, Brasil" -> "Rua Exemplo, Bairro, Rio de Janeiro, RJ, Brasil"
    static func unmasked(_ address: String) -> String {
        address.replacingOccurrences(of: " - ", with: ",").components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { part in
                !part.contains("*") && part.contains(where: { $0.isLetter || $0.isNumber })
                    && !(part.count >= 3 && Set(part.lowercased()).count == 1) && groups(postalCode, part) == nil
            }
            .joined(separator: ", ")
    }

    // MARK: - Lista

    /// Cada cartão vai do seu cabeçalho até o próximo e tem um "LalaGo" e um valor. Cortado pela borda, ou com dois
    /// de qualquer um (cabeçalho do seguinte não lido, ou de um tipo ainda não visto), fica de fora:
    /// o valor de um pedido nunca se junta com a distância de outro.
    private static func cards(_ lines: [String], headers: [Int]) -> [Card] {
        headers.enumerated().compactMap { (position, start) -> Card? in
            let end = position + 1 < headers.count ? headers[position + 1] : lines.count
            let body = Array(lines[(start + 1)..<end]).filter { !$0.lowercased().hasPrefix("colete agora") }
            let services = body.indices.filter { isLalaGo(body[$0]) }
            guard let values = fares(in: body), values.count == 1, services.count == 1,
                  let fareAt = body.firstIndex(where: isFareLine), fareAt > services[0],
                  let header = groups(cardHeader, lines[start]) ?? groups(cardKm, lines[start]),
                  let away = km(header[1], header[2]) else { return nil }
            let names = body[..<services[0]].map(withoutBullet).filter { line in
                line.filter(\.isLetter).count >= 3 && !line.contains(where: \.isNumber)
                    && !["normal", "agrupado", "prioridade"].contains(line.lowercased())
            }
            // Entre o serviço e o valor cabe só o recado do cliente. Mais que isso é outro cartão sem cabeçalho.
            let between = body[(services[0] + 1)..<fareAt].filter { $0.filter(\.isLetter).count >= 3 }
            guard between.count <= 1 else { return nil }
            // Agrupado com três ou mais paradas: o primeiro bairro é a coleta e o último o destino.
            let known = names.count >= 2
            return Card(pickupKm: away, fare: values[0], pickupBairro: known ? names.first : nil,
                        destinationBairro: known ? names.last : nil)
        }
    }

    /// A bolinha da parada vem na frente do bairro como "•" ou "O" ("• Lagoa", "O Copacabana").
    private static func withoutBullet(_ line: String) -> String {
        let name = line.drop { !$0.isLetter && !$0.isNumber }
        return String(name.hasPrefix("O ") ? name.dropFirst(2) : name)
    }

    // MARK: - Apoio

    /// Em metros só com três algarismos inteiros ("900 m"). "6.7 m" e "67 m" são "6.7 km" mal lido, e "10 m" pode ser
    /// "10 km": coleta a menos de 100 m fica sem leitura, porque a conta errada seria pior.
    private static func km(_ value: String, _ unit: String) -> Double? {
        guard let n = OfferParser.number(value) else { return nil }
        let meters = unit.lowercased() == "m"
        if meters, value.count != 3 || n < 100 || !value.allSatisfy(\.isNumber) { return nil }
        let result = meters ? n / 1_000 : n
        return OfferParser.kmRange.contains(result) ? result : nil
    }

    private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}

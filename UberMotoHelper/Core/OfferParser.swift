import Foundation

/// Oferta extraída do texto do OCR. Só depende de Foundation, então roda em teste unitário sem captura.
struct ParsedOffer: Equatable {
    var fare: Double              // tarifa em R$
    var pickupKm: Double          // km até o passageiro (deadhead, não pago)
    var tripKm: Double            // km da viagem paga
    var pickupMin: Double?        // minutos até o passageiro
    var tripMin: Double?          // minutos da viagem
    var platformPerKm: Double? = nil   // "Est. de R$1,63/km" que a própria Uber mostra, quando lido
    var pickupAddress: String? = nil   // onde buscar o passageiro
    var destinationAddress: String? = nil   // para onde levar. O Uber esconde depois do aceite; o app guarda.
    /// A plataforma só mostrou a distância total (cartão da 99 Entrega, print de 07/12). Aí pickupKm = 0 e
    /// tripKm = total: o custo de TODO o trajeto entra no cálculo, mas a busca não aparece separada.
    var pickupUnknown: Bool = false
    var isFoodDelivery = false
    /// Nota do passageiro no cartão ("4,89 (1478)"). Só entra na cor. Não vira campo do banco nem da exportação.
    var passengerRating: Double? = nil
    /// Pedido da Lalamove (`LalamoveParser`). A busca vem arredondada ("~3 km") e o endereço sem número.
    var isLalamove = false

    /// Assinatura para não notificar a mesma oferta várias vezes enquanto o cartão fica na tela.
    /// Tarifa + km TOTAL, sem separar as pernas: um quadro mal lido que troca busca e viagem
    /// (teste real de 07/12, busca 5,4 em vez de 1,6) cai na mesma assinatura e não vira segunda oferta.
    var signature: String {
        // Na Lalamove a busca muda enquanto a moto anda, com o mesmo pedido aberto: fica fora da assinatura.
        isLalamove ? String(format: "lalamove %.2f|%.1f", fare, tripKm) : String(format: "%.2f|%.1f", fare, pickupKm + tripKm)
    }

    /// Mesma tarifa, busca e viagem. Serve para reconhecer o mesmo cartão relido, inclusive com a rua mal lida.
    func sameNumbers(as other: ParsedOffer) -> Bool {
        abs(fare - other.fare) < 0.005 && abs(pickupKm - other.pickupKm) <= 0.15 && abs(tripKm - other.tripKm) <= 0.15
    }

    /// Mesma corrida: os números e também a rua e o número do destino. É o que autoriza guardar um endereço.
    func isSameRide(as other: ParsedOffer) -> Bool {
        sameNumbers(as: other) && Self.sameStreet(destinationAddress, other.destinationAddress)
    }

    /// O mesmo cartão relido, com no máximo uma letra trocada a cada cinco em cada palavra da rua.
    func isReread(of other: ParsedOffer) -> Bool {
        sameNumbers(as: other) && Self.similarStreet(destinationAddress, other.destinationAddress)
    }

    private static let streetKinds: Set<String> = ["r", "rua", "av", "avenida", "estr", "estrada", "tv", "trav", "travessa",
                                                   "pc", "pca", "praca", "al", "alameda", "rod", "rodovia"]

    /// Destino não lido não prova diferença. Rua ou número diferente prova.
    static func sameStreet(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return true }
        let x = streetAndNumber(a), y = streetAndNumber(b)
        guard x.street == y.street else { return false }
        guard let m = x.number, let n = y.number else { return true }
        return m == n
    }

    /// Como `sameStreet`, tolerando letra mal lida. Palavra curta e número precisam ser iguais.
    static func similarStreet(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, !sameStreet(a, b) else { return true }
        let x = streetAndNumber(a), y = streetAndNumber(b)
        guard x.number == y.number, x.street.count == y.street.count else { return false }
        return zip(x.street, y.street).allSatisfy { distance(Array($0), Array($1)) <= min($0.count, $1.count) / 5 }
    }

    private static func streetAndNumber(_ text: String) -> (street: [String], number: String?) {
        func words(_ part: Substring) -> [String] {
            part.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) }
        }
        let parts = text.split(separator: ",", maxSplits: 1)
        let street = parts.isEmpty ? [] : words(parts[0]).filter { !streetKinds.contains($0) }
        let rest = parts.count > 1 ? words(parts[1]) : []
        return (street, rest.first(where: { word in word.allSatisfy { $0.isNumber } }))
    }

    /// Distância de edição.
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var diagonal = row[0]
            row[0] = i + 1
            for j in 0..<b.count {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}

/// Parser PT-BR do cartão de oferta do Uber Driver e da 99.
///
/// Uber Moto, formato REAL conferido em print de 07/12/2026 (Rio):
///   "Moto" / "R$ 7,02" / "Est. de R$1,63/km" / "4 min • 1.1 km" / endereço / "4,89 (1478)"
///   / "9 minutos • 3.2 km" / endereço / "Tenho interesse"
///   Primeira perna = até o passageiro, segunda = viagem, sem palavra-chave. Decimal com PONTO.
///   O R$/km da Uber é tarifa ÷ (busca + viagem): 7,02 ÷ 4,3 = 1,63. Serve de conferência do OCR
///   (faixa pela precisão exibida, ver platformPerKmRange). Fórmula apoiada num único print.
/// 99 Entrega (99Food), formato REAL conferido em print de 07/12/2026 (Rio):
///   "Entrega Food" / "R$9,09" / "Distância total 5,8 km" / nome da loja / endereço do cliente / "Aceitar pedido"
///   Só a distância total, sem tempo e sem separar a busca. Acima da tarifa fica o balão do mapa com o endereço
///   da loja (ignorado, como todo o mapa). O total JÁ INCLUI o trecho até a loja (confirmado pelo Yan em 07/12),
///   então custo = total × custo/km cobre o trajeto inteiro, sem somar busca de novo.
/// 99 Moto (passageiro): formato ainda HIPÓTESE ("1,5 km · 4 min" após "Embarque"). Afinar com print real.
enum OfferParser {

    /// Faixa aceitável para o R$/km que a Uber mostra, derivada da PRECISÃO do que está na tela, não de um %.
    /// Cada perna aparece com uma casa (1.1 km), então o km real do total pode ser até 0,1 menor (arredondamento)
    /// ou até 0,2 maior (se a Uber truncar as duas pernas). O R$/km vem com duas casas (±0,005).
    /// Uma faixa fixa em % rejeitava corrida curta boa (achado Médio 1 da revisão 3).
    static func platformPerKmRange(fare: Double, displayedKm: Double) -> ClosedRange<Double> {
        let low = fare / (displayedKm + 0.2) - 0.005
        let high = fare / max(displayedKm - 0.1, 0.05) + 0.005
        return low...high
    }

    // Faixas de sanidade. Fora delas o número é tratado como erro de OCR.
    static let fareRange = 2.0...1_000.0
    static let kmRange = 0.0...200.0
    static let minRange = 0.0...300.0

    private static let pickupKeywords = ["distância", "distancia", "de você", "de voce", "até o passageiro",
                                         "ate o passageiro", "embarque", "buscar", "retirada", "away"]
    // "chegada" ficou de fora: no cartão costuma ser a previsão de chegada ao destino, não ao embarque.
    private static let tripKeywords = ["viagem", "corrida", "destino", "trip", "percurso"]
    private static let ignoredFareKeywords = ["+r$", "incluí", "inclui", "gorjeta", "promo", "bônus", "bonus", "taxa",
                                              "ganhos", "hoje", "semana", "saldo", "/km", "/h", "por km", "por hora",
                                              "est."]   // "Est. de R$1,63/km" quebrado de linha não vira tarifa

    /// Linha com palavra que não é tarifa ("Taxa", "Gorjeta", "Est. de R$/km"...). Na Lalamove, "+R$" pode ser
    /// acréscimo da própria tarifa ("R$7,00 +R$6,00"), e aí não invalida a linha.
    static func isIgnoredFareLine(_ line: String, allowingExtra: Bool = false) -> Bool {
        let lower = line.lowercased()
        return ignoredFareKeywords.contains { keyword in
            !(allowingExtra && keyword == "+r$") && lower.contains(keyword)
        }
    }

    // R$ 12,50 | R$12.50 | R$ 1.234,50 | R$ 15
    private static let fareRegex = try! NSRegularExpression(
        pattern: #"R\s?\$\s*(\d{1,3}(?:\.\d{3})+,\d{1,2}|\d+[.,]\d{1,2}|\d+)"#, options: [.caseInsensitive])
    // Só o valor na linha, como a Uber escreve a tarifa.
    private static let bareFareRegex = try! NSRegularExpression(
        pattern: #"^\W*R\s?\$\s*\d[\d.,]*\W*$"#, options: [.caseInsensitive])
    // 1,2 km | 1.2km | 800 m. Sem caseInsensitive de propósito: "M" maiúsculo é de endereço ("Bloco 120 M"),
    // não de metro.
    private static let distanceRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:[.,]\d+)?)\s*(km|Km|KM|m)\b"#)

    /// Linhas que o PRÓPRIO app escreve (notificação e telas). Se a captura pegar o banner ou o app em
    /// primeiro plano, essas linhas não podem virar oferta. Precisa casar com NotificationService e AnalysisCard.
    /// Defesa em profundidade: a notificação já não leva "R$" nem distância em km (ver NotificationService),
    /// então pedaço de banner quebrado pelo OCR não vira tarifa nem perna. Estes marcadores pegam o resto.
    /// "km total" sem a barra: se o OCR perder o "/" de "1,63/km total", a linha ainda é reconhecida.
    static let ownLineMarkers = ["ubermoto helper", "parcial por km", "mediana food", "área mapeada", "area mapeada", "líquido/h", "liquido/h", "tempo de carro", "km total", "lucro", "custo até o passageiro", "custo até a coleta",
                                 "· até o passageiro", "km sem receber", "+ viagem",
                                 "vale a pena", "no limite", "não compensa", "busca custa", "busca não informada",
                                 "destino final:", "área de risco", "area de risco", "endereço aproximado",
                                 "endereco aproximado", "captura parou", "leitura das ofertas", "leitura desligada",
                                 "está desligada", "encoste a moto", "moto antes de", "de religar", "antes de ligar",
                                 "leitura travada", "leitor de texto", "parou de responder", "abra de novo",
                                 "rota passa", "rota alternativa", "trajeto de carro",
                                 "volta para casa", "com a volta", "assinatura do app", "renove pelo sideloadly", "do seu limite", "do seu mínimo", "na sua lista de", "bairro do destino", "corridas guardadas", "endereços guardados", "destino final da"]

    static func isOwnLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return isVerdictWord(lower) || ownLineMarkers.contains(where: lower.contains)
    }

    /// "VALE" ou "NÃO VALE" sozinho, o título do aviso. Só a linha inteira: "Rua do Vale" é endereço de verdade.
    /// O marcador colorido pode sair do OCR como "O", e a hora do banner ("agora") pode vir grudada.
    private static func isVerdictWord(_ lower: String) -> Bool {
        var words = lower.split { !$0.isLetter }.map(String.init)
        if words.first == "o" { words.removeFirst() }
        if words.last == "agora" { words.removeLast() }
        return !lower.contains(where: \.isNumber) && [["vale"], ["não", "vale"], ["nao", "vale"]].contains(words)
    }
    // 4 min | 15min | 1 h 05 min
    private static let hourMinRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*h\s*(\d+)\s*min"#, options: [.caseInsensitive])
    private static let minRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*min"#, options: [.caseInsensitive])

    /// Linhas já ordenadas de cima para baixo (o OCRService entrega assim).
    static func parse(lines rawLines: [String]) -> ParsedOffer? {
        var rejection: String?
        return parse(lines: rawLines, rejection: &rejection)
    }

    /// Mesma coisa, com o motivo da rejeição para o texto de depuração do app.
    static func parse(lines rawLines: [String], rejection: inout String?) -> ParsedOffer? {
        // Na Lalamove o valor fica embaixo da distância. Pelas regras da Uber, uma lista com três pedidos juntava o
        // valor do primeiro com a distância dos outros dois.
        switch LalamoveParser.read(rawLines) {
        case .offer(let offer)?: return offer
        case .list?: rejection = "lista da Lalamove"; return nil
        case .other(let reason)?: rejection = reason; return nil
        case nil: break
        }
        // Painel de navegação do Uber: tem duas distâncias, e um valor solto em outra parte da tela (aviso de outro
        // app) virava tarifa. 17 registros falsos no iPhone entre 07/12 e 14/12/2026, nenhum virou viagem.
        guard NavigationParser.read(rawLines) == nil else { rejection = "tela de navegação"; return nil }
        let lines = joinBrokenPerKm(NavigationParser.withoutPanelBelowOffer(rawLines).map(normalize).filter { !$0.isEmpty && !isOwnLine($0) })
        let fares = fareCandidates(lines)
        guard let first = fares.first else { rejection = "sem tarifa"; return nil }
        // Só disputam a tarifa os valores acima da primeira perna. No cartão da Uber há um só (154 de 154, 30/12), e o
        // segundo vem de aviso de outro app ("Pix de R$ 50,00") ou de outro cartão na troca de tela.
        let legStart = lines[(first.1 + 1)...].firstIndex(where: isLeg) ?? lines.endIndex
        let head = fares.filter { $0.1 < legStart }
        // Tarifa sozinha na linha já no meio das distâncias: a primeira distância era de um aviso ("Voce esta a 2 km"), e o
        // valor de cima também.
        let lastLeg = lines.lastIndex(where: isLeg) ?? legStart
        let isSplit = fares.contains { $0.1 > legStart && $0.1 < lastLeg && $0.0 != first.0 && isAlone($0, lines) }
        guard isSplit || head.contains(where: { $0.0 != first.0 }) else {
            return parse(lines: lines, fare: first.0, fareIndex: first.1, rejection: &rejection)
        }

        // Com dois valores, só o R$/km da Uber prova qual é a tarifa. Primeiro o valor sozinho na linha, como a Uber
        // escreve, e o mais perto do "Est.": "Pix de R$ 10,00" em cima de R$ 9,50 também cabe na faixa da conferência.
        // Tarifa sozinha na linha abaixo desse R$/km é a deste cartão, e o número é de outro: não prova nada.
        if !isSplit, let shown = cardPerKm(lines, in: (first.1 + 1)..<legStart),
           !head.contains(where: { $0.1 > shown.line && (isAlone($0, lines) || shown.label == .none) }) {
            let above = head.filter { $0.1 < shown.line }.reversed()
            // Se a tarifa sozinha mais perto não fecha, o número é de outro cartão: não sobe para o valor de cima.
            let nearest = above.first { isAlone($0, lines) }.map { [$0] } ?? Array(above)
            for candidate in nearest {
                if let proven = provenOffer(lines, candidate, below: first.1) { return proven }
            }
        }
        // Sem prova é melhor não ler: o Pix de R$ 50,00 saía como VALE numa corrida de R$ 10,07 (30/12). O próximo
        // quadro sem o aviso lê certo.
        _ = parse(lines: lines, fare: first.0, fareIndex: first.1, rejection: &rejection)
        if rejection == nil { rejection = "mais de um valor acima da corrida, sem R$/km da Uber que prove a tarifa" }
        return nil
    }

    private static func isAlone(_ fare: (Double, Int), _ lines: [String]) -> Bool {
        !matches(bareFareRegex, in: lines[fare.1]).isEmpty
    }

    /// Linha de perna do cartão. Os minutos podem faltar ("• 5.4 km", quadro real de 07/12). Só metros é a escala do mapa.
    private static func isLeg(_ line: String) -> Bool {
        extractKm(line) != nil && (extractMinutes(line) != nil || line.lowercased().contains("km"))
    }

    /// A oferta com o valor `other`, só quando o R$/km da Uber prova que é a tarifa.
    private static func provenOffer(_ lines: [String], _ other: (Double, Int), below firstIndex: Int) -> ParsedOffer? {
        // Perna acima do valor quer dizer dois cartões na troca de tela: a tarifa de um fecharia com o número do outro.
        if lines[firstIndex..<other.1].contains(where: isLeg) { return nil }
        // E o R$/km tem de ser o deste cartão, entre a tarifa e a primeira perna dela.
        var ignored: String?
        // Acima dele, outro "Est." da Uber é de outro cartão. Promoção de outro app ("ganhe R$ 1,50 por km") não é.
        guard let own = ownPerKm(lines, after: other.1),
              !lines[..<other.1].contains(where: { !matches(uberPerKmLabel, in: $0).isEmpty && extractPlatformPerKm([$0]) != own }),
              let proven = parse(lines: lines, fare: other.0, fareIndex: other.1, rejection: &ignored),
              proven.platformPerKm == own else { return nil }
        return proven
    }

    /// A oferta com a tarifa já escolhida. `lines` limpas, `fareIndex` = linha da tarifa.
    private static func parse(lines: [String], fare: Double, fareIndex: Int, rejection: inout String?) -> ParsedOffer? {
        // Cada linha com distância vira um segmento. O tempo pode estar na mesma linha ou na linha vizinha.
        // Só depois da tarifa: acima dela ficam mapa e barra de status ("200 m" da escala não é perna).
        var segments: [Segment] = []
        for (index, line) in lines.enumerated() where index > fareIndex {
            guard let km = extractKm(line) else { continue }
            var min = extractMinutes(line)
            if min == nil, index > 0, extractKm(lines[index - 1]) == nil { min = extractMinutes(lines[index - 1]) }
            let previous = index > 0 ? lines[index - 1] : ""
            let next = index + 1 < lines.count ? lines[index + 1] : ""
            segments.append(Segment(km: km, min: min, kind: classify(line, previous: previous, next: next), line: index))
        }
        // 99 Entrega: uma linha só, "Distância total 5,8 km". Abaixo dela, loja e depois o cliente.
        if segments.count == 1, let only = segments.first, only.kind == .total {
            var result = ParsedOffer(fare: fare, pickupKm: 0, tripKm: only.km, pickupMin: nil, tripMin: only.min,
                                     pickupUnknown: true)
            result.isFoodDelivery = lines.contains {
                $0.range(of: #"\b(?:99\s*food|entrega\s+food)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
            let stops = totalOnlyStops(after: only.line, in: lines)
            result.pickupAddress = stops.first
            result.destinationAddress = stops.count > 1 ? stops.dropFirst().prefix(2).joined(separator: " ") : nil
            return result
        }
        guard segments.count >= 2 else { rejection = "menos de duas distâncias abaixo da tarifa"; return nil }

        // Palavra-chave manda. Sem ela, vale a ordem da tela: primeiro o embarque, depois a viagem.
        let legs = segments.filter { $0.kind != .total }
        // Cartão tem no máximo duas pernas. Três ou mais = quadro pego no meio da animação, com dois cartões
        // sobrepostos (teste real de 07/12: "• 5.4 km" solto antes de "5 min • 1.6 km" trocou busca e viagem).
        // O próximo quadro estável lê certo, então aqui é melhor não ler.
        guard legs.count <= 2 else { rejection = "mais de duas distâncias: tela em transição"; return nil }
        let total = segments.first { $0.kind == .total }
        guard let pickup = legs.first(where: { $0.kind == .pickup }) ?? legs.first(where: { $0.kind != .trip })
                ?? legs.first else { return nil }
        let remaining = legs.filter { $0.line != pickup.line }
        let segmentLines = Set(segments.map(\.line))

        var offer: ParsedOffer?
        var destinationLeg: Segment?
        if let trip = remaining.first(where: { $0.kind == .trip }) ?? remaining.first {
            offer = ParsedOffer(fare: fare, pickupKm: pickup.km, tripKm: trip.km,
                                pickupMin: pickup.min, tripMin: trip.min)
            destinationLeg = trip
        } else if let total, total.km > pickup.km {
            // A Uber informa que o "total" já inclui o trecho até o embarque. Viagem = total − embarque,
            // para não contar o deadhead duas vezes.
            var tripMin: Double?
            if let t = total.min, let p = pickup.min, t > p { tripMin = t - p }
            offer = ParsedOffer(fare: fare, pickupKm: pickup.km, tripKm: total.km - pickup.km,
                                pickupMin: pickup.min, tripMin: tripMin)
            destinationLeg = total
        }
        guard var result = offer else { rejection = "pernas não identificadas"; return nil }

        // Endereços: no cartão real do Uber Moto ficam logo abaixo da linha de cada perna.
        result.pickupAddress = address(after: pickup.line, in: lines, stopAt: segmentLines)
        if let destinationLeg {
            result.destinationAddress = address(after: destinationLeg.line, in: lines, stopAt: segmentLines)
        }

        result.passengerRating = rating(in: lines, after: fareIndex)

        // Conferência cruzada com o R$/km da Uber. Se não bate, algum número foi mal lido.
        // Se há R$/km abaixo da tarifa e eles se contradizem, também não: são dois cartões, ou um aviso em cima do "Est.".
        let below = (fareIndex + 1)..<(lines[(fareIndex + 1)...].firstIndex { extractKm($0) != nil } ?? lines.endIndex)
        guard cardPerKm(lines, in: below) != nil || extractPlatformPerKm(Array(lines[below])) == nil else {
            rejection = "R$/km diferentes abaixo da tarifa: tela em transição"
            return nil
        }
        // O deste cartão primeiro: um "R$ 1,50/km" de outro app em cima do cartão derrubava oferta boa (29/12).
        if let shown = ownPerKm(lines, after: fareIndex) ?? extractPlatformPerKm(lines) {
            let range = platformPerKmRange(fare: result.fare, displayedKm: result.pickupKm + result.tripKm)
            guard range.contains(shown) else {
                rejection = String(format: "R$/km da Uber %.2f fora da faixa %.2f a %.2f (tarifa ou km mal lidos)",
                                   shown, range.lowerBound, range.upperBound)
                return nil
            }
            result.platformPerKm = shown
        }
        return result
    }

    // MARK: - Endereços

    /// Botões e textos de ação que encerram o bloco de endereço.
    /// "verificado" é o selo do passageiro, na mesma faixa da nota. O OCR às vezes o entrega antes da nota
    /// e ele grudava no endereço ("..., Rio de Janeiro Verificado", teste real de 07/12).
    private static let stopWords = ["tenho interesse", "aceitar", "recusar", "aceite", "selecionar", "confirmar",
                                    "verificado", "iniciar navega"]
    // Nota do passageiro: "4,89 (1478)" ou "★ 4,92".
    private static let ratingRegex = try! NSRegularExpression(pattern: #"^[★*☆]?\s*\d[.,]\d{1,2}(\s*\(\d+\))?$"#)

    // Número solto não basta: pede estrela, contagem entre parênteses ou duas casas.
    private static let passengerRatingRegex = try! NSRegularExpression(
        pattern: #"^(?:[★*☆]\s*([1-5][.,]\d{1,2})|([1-5][.,]\d{1,2})\s*\(\d+\)?|([1-5][.,]\d{2}))(?:\s*\(\d+\)?)?$"#)

    /// nil = não lida. Nota mal lida não é corrigida: no máximo tira o verde da oferta.
    static func rating(in lines: [String], after fareIndex: Int) -> Double? {
        for line in lines.dropFirst(fareIndex + 1) {
            guard let match = matches(passengerRatingRegex, in: line).first,
                  let text = match.dropFirst().first(where: { !$0.isEmpty }),
                  let value = number(text), value <= 5 else { continue }
            return value
        }
        return nil
    }

    /// Junta até 3 linhas de endereço depois da linha da perna, parando na próxima perna, num botão ou na nota.
    /// "R. Exemplo B, 1, Bairro, Rio" + "de Janeiro" -> "R. Exemplo B, 1, Bairro, Rio de Janeiro".
    /// Sem linha útil devolve nil: nada de inventar endereço.
    static func address(after legLine: Int, in lines: [String], stopAt segmentLines: Set<Int>) -> String? {
        var parts: [String] = []
        var index = legLine + 1
        while index < lines.count, parts.count < 3 {
            defer { index += 1 }
            let line = lines[index]
            let lower = line.lowercased()
            if segmentLines.contains(index) || stopWords.contains(where: lower.contains) { break }
            if !matches(ratingRegex, in: line).isEmpty { break }
            // Linha sem letra nenhuma é nota mal lida ("4,89 (1478", "5"), não endereço.
            if line.rangeOfCharacter(from: .letters) == nil { break }
            if looksLikeLabel(line) {
                // "de distância" logo abaixo da perna é a continuação dela (OCR quebrou a linha): pula.
                // Rótulo solto ("Corrida", "Embarque") abre a seção seguinte da 99: o endereço acabou.
                if lower.hasPrefix("de "), parts.isEmpty { continue }
                break
            }
            parts.append(line)
        }
        let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

    // Marcador de parada que o OCR pode ler como caractere ("• Loja Exemplo...").
    private static let leadingBullet = try! NSRegularExpression(pattern: #"^[•·●○◦]\s*"#)

    /// Cartão só com distância total (99 Entrega): linhas até o botão, na ordem da tela.
    /// A primeira é a loja (busca). As seguintes são o cliente (destino), que pode quebrar em duas linhas.
    /// Com uma linha só, ela fica como busca e o destino fica nil: melhor não ler do que ler errado.
    static func totalOnlyStops(after totalLine: Int, in lines: [String]) -> [String] {
        var stops: [String] = []
        var index = totalLine + 1
        while index < lines.count, stops.count < 3 {
            defer { index += 1 }
            var line = lines[index]
            let lower = line.lowercased()
            if stopWords.contains(where: lower.contains) || !matches(ratingRegex, in: line).isEmpty { break }
            if line.rangeOfCharacter(from: .letters) == nil { break }
            line = leadingBullet.stringByReplacingMatches(
                in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            if !line.isEmpty { stops.append(line) }
        }
        return stops
    }

    /// OCR às vezes quebra "Est. de R$1,63" e "/km" em duas linhas. Junta para a conferência não sumir.
    static func joinBrokenPerKm(_ lines: [String]) -> [String] {
        var out: [String] = []
        for line in lines {
            let lower = line.lowercased()
            if let last = out.last, lower.hasPrefix("/km") || lower.hasPrefix("/ km") || lower.hasPrefix("por km") {
                out[out.count - 1] = last + line
            } else {
                out.append(line)
            }
        }
        return out
    }

    // "Est. de R$1,63/km" | "R$ 1,63 / km" | "R$1,63 por km"
    private static let perKmRegex = try! NSRegularExpression(
        pattern: #"R\s?\$\s*(\d+[.,]\d{1,2})\s*(?:/\s*km|por\s+km)"#, options: [.caseInsensitive])

    // "Est. de R$2/km": valor redondo vem sem casas (cartão real de 28/12: R$ 17,61 em 8,8 km). Com zero só na
    // segunda casa a Uber mantém as duas ("R$2,40/km", 10 cartões reais), então "R$2" é 2,00 e a faixa de ±0,005
    // vale. Só com o rótulo "Est." da Uber: "ganhe R$ 2 por km" de outro app em cima do cartão não é a conferência.
    // O rótulo aceita os mesmos erros de `uberPerKmLabel`, ou o valor sozinho na linha quando ele sumiu.
    private static let wholePerKmRegex = try! NSRegularExpression(
        pattern: #"(?:\best\s*[.,:]*\s*(?:de\s*)?|^\s*(?:de\s+)?(?=R\s?\$\s*\d+\s*(?:/\s*km|por\s+km)\s*$))R\s?\$\s*(\d+)\s*(?:/\s*km|por\s+km)"#,
        options: [.caseInsensitive])

    // O R$/km da Uber: com o rótulo "Est." (o OCR troca ou perde o ponto), só o começo da linha quebrada ("Est. de"),
    // ou o valor sozinho na linha, quando o rótulo sumiu. "Est." solto e "Est. Exemplo, 10" (endereço) não contam.
    private static let uberPerKmLabel = try! NSRegularExpression(
        pattern: #"^\s*est\s*[.,:]*\s*de\s*$|\best\s*[.,:]*\s*(?:de\s*)?R\s?\$|^\s*(?:de\s+)?R\s?\$\s*\d+(?:[.,]\d{1,2})?\s*(?:/\s*km|por\s+km)\s*$"#,
        options: [.caseInsensitive])

    private static let estLabel = try! NSRegularExpression(
        pattern: #"\best\s*[.,:]*\s*(?:de\s*)?R\s?\$"#, options: [.caseInsensitive])
    // "Est. de R$1,44" com o "/km" perdido ou estragado ("/krn"). Pede o "Est. de" e as duas casas.
    private static let estWithoutKmRegex = try! NSRegularExpression(
        pattern: #"\best\s*[.,:]*\s*de\s*R\s?\$\s*(\d+[.,]\d{2})(?!\d)"#, options: [.caseInsensitive])

    /// O R$/km deste cartão: a Uber o escreve entre a tarifa e a primeira perna. Mais abaixo já pode ser de outro
    /// cartão ou de promoção, que faria passar tarifa mal lida (achado do revisor, 29/12).
    private static func ownPerKm(_ lines: [String], after fareIndex: Int) -> Double? {
        let end = lines[(fareIndex + 1)...].firstIndex { extractKm($0) != nil } ?? lines.endIndex
        return cardPerKm(lines, in: (fareIndex + 1)..<end)?.value
    }

    private enum PerKmLabel: Int { case none, alone, est }

    /// O R$/km da Uber numa faixa de linhas. O "Est." vale mais que o valor sozinho na linha, e este mais que um texto
    /// ("99: ganhe R$ 1,70 por km"), que só conta porque o OCR pode estragar o "Est.". Avisos que fechavam entre si, um com
    /// valor e outro com R$/km, viravam VALE (30/12). Sem o "Est." legível, dois números diferentes não provam nada: nil.
    private static func cardPerKm(_ lines: [String], in range: Range<Int>) -> (value: Double, line: Int, label: PerKmLabel)? {
        let shown = range.compactMap { index -> (value: Double, line: Int, label: PerKmLabel)? in
            guard let value = extractPlatformPerKm([lines[index]]) else { return nil }
            let label: PerKmLabel = !matches(estLabel, in: lines[index]).isEmpty ? .est
                : !matches(uberPerKmLabel, in: lines[index]).isEmpty ? .alone : .none
            return (value, index, label)
        }
        guard let best = shown.max(by: { $0.label.rawValue < $1.label.rawValue })?.label else { return nil }
        let same = best == .est ? shown.filter { $0.label == .est } : shown
        return same.allSatisfy { $0.value == same[0].value } ? same[0] : nil
    }

    static func extractPlatformPerKm(_ lines: [String]) -> Double? {
        for line in lines {
            let found = matches(perKmRegex, in: line).first ?? matches(wholePerKmRegex, in: line).first
                ?? matches(estWithoutKmRegex, in: line).first
            if let m = found, let v = number(m[1]), v > 0, v < 50 { return v }
        }
        return nil
    }

    // MARK: - Extração

    private enum Kind { case pickup, trip, total, unknown }

    private struct Segment {
        let km: Double
        let min: Double?
        let kind: Kind
        let line: Int      // índice da linha da perna, para achar o endereço logo abaixo
    }

    /// Prioridade: a própria linha, depois a de cima (rótulo da 99: "Embarque" / "Corrida"),
    /// depois a de baixo (OCR às vezes quebra "de distância" do Uber para a linha seguinte).
    /// Linha vizinha só empresta rótulo se parecer rótulo: curta, sem vírgula e sem número.
    /// Assim um endereço como "Aeroporto Santos Dumont, Embarque" não inverte as pernas (achado Médio 2).
    private static func classify(_ line: String, previous: String, next: String) -> Kind {
        if line.lowercased().contains("total") { return .total }
        for candidate in [line, previous, next] where candidate == line || looksLikeLabel(candidate) {
            let text = candidate.lowercased()
            if tripKeywords.contains(where: text.contains) { return .trip }
            if pickupKeywords.contains(where: text.contains) { return .pickup }
        }
        return .unknown
    }

    /// Vizinho só é rótulo se for SÓ a palavra-chave ("Embarque", "Corrida", "de distância").
    /// Versão anterior aceitava qualquer linha curta sem vírgula, e "Rua do Embarque" logo abaixo da viagem
    /// invertia as pernas (achado no teste de endereços de 07/12).
    static func looksLikeLabel(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        let keywords = pickupKeywords + tripKeywords
        // Testa com e sem o "de ": "de você" é palavra-chave inteira, "de distância" vira "distância".
        return keywords.contains(t) || (t.hasPrefix("de ") && keywords.contains(String(t.dropFirst(3))))
    }

    private static let centsRegex = try! NSRegularExpression(pattern: #"(?<![\d.,])(\d+[.,]\d{2})(?![\d])"#)

    /// A tarifa ainda aparece nas linhas, com ou sem o "R$"? Serve para saber se o cartão saiu da tela.
    static func mentions(fare: Double, in lines: [String]) -> Bool {
        lines.map(normalize).contains { line in
            (matches(fareRegex, in: line) + matches(centsRegex, in: line)).contains { match in
                number(match[1]).map { abs($0 - fare) < 0.006 } ?? false
            }
        }
    }

    /// Há sinal de cartão de oferta, mesmo sem tarifa legível: o botão ou o R$/km da Uber.
    /// Duas tarifas legíveis são uma lista, e aí o botão pode ser de outra oferta.
    static func showsOfferCard(_ lines: [String]) -> Bool {
        guard Set(fareCandidates(lines).map(\.0)).count < 2 else { return false }
        return lines.contains { line in
            let lower = line.lowercased(), letters = lower.filter(\.isLetter)
            return letters == "aceitar" || letters == "aceitarpedido" || letters.contains("tenhointeresse") || lower.contains("/km")
        }
    }

    static func extractFare(_ lines: [String]) -> Double? { extractFareWithIndex(lines)?.0 }

    static func extractFareWithIndex(_ lines: [String]) -> (Double, Int)? { fareCandidates(lines).first }

    /// Um valor por linha, de cima para baixo, com o índice da linha.
    private static func fareCandidates(_ lines: [String]) -> [(Double, Int)] {
        var found: [(Double, Int)] = []
        for (index, line) in lines.enumerated() {
            let lower = line.lowercased()
            if ignoredFareKeywords.contains(where: lower.contains) { continue }
            // "+ R$ 2,00" com espaço é extra, e "Est de R$2,25" sem o "/km" é o R$/km. Nenhum disputa com a tarifa.
            if lower.drop(while: \.isWhitespace).hasPrefix("+") || extractPlatformPerKm([line]) != nil { continue }
            for match in matches(fareRegex, in: line) {
                if let value = number(match[1]), fareRange.contains(value) { found.append((value, index)); break }
            }
        }
        return found
    }

    /// Prefere a unidade km: em "4 m • 1.1 km" (OCR cortou o "min"), o "4 m" não pode virar 0,004 km.
    static func extractKm(_ line: String) -> Double? {
        // Ignora valores em R$ para "R$ 5,00 m" não virar distância.
        let cleaned = fareRegex.stringByReplacingMatches(
            in: line, range: NSRange(line.startIndex..., in: line), withTemplate: " ")
        var meters: Double?
        for match in matches(distanceRegex, in: cleaned) {
            guard let value = number(match[1]) else { continue }
            if match[2] == "m" {
                if meters == nil, kmRange.contains(value / 1_000) { meters = value / 1_000 }
            } else if kmRange.contains(value) {
                return value
            }
        }
        return meters
    }

    /// Botão do cartão do Uber. No Radar é "Tenho interesse", na oferta "Exclusivo" é "Aceitar".
    enum UberButton: Equatable, Sendable { case interest, accept }

    /// "Aceitar" só com a linha inteira: "Aceitar pedido" é da 99 e "Deslize para aceitar o pedido" é da Lalamove.
    /// nil = não lido, ou os dois na tela: na troca de cartão não dá para saber de qual oferta é cada um.
    static func uberButton(in lines: [String]) -> UberButton? {
        let labels = lines.map { $0.lowercased().filter(\.isLetter) }      // o OCR às vezes junta "Tenhointeresse"
        let interest = labels.contains { $0.contains("tenhointeresse") }, accept = labels.contains("aceitar")
        return interest == accept ? nil : interest ? .interest : .accept
    }

    /// Linha que o cálculo usa: tarifa, distância ou minutos.
    static func carriesOfferNumber(_ line: String) -> Bool {
        let text = normalize(line)
        return !matches(fareRegex, in: text).isEmpty || extractKm(text) != nil || extractMinutes(text) != nil
    }

    static func extractMinutes(_ line: String) -> Double? {
        if let m = matches(hourMinRegex, in: line).first, let h = Double(m[1]), let mm = Double(m[2]) {
            return h * 60 + mm
        }
        if let m = matches(minRegex, in: line).first, let v = Double(m[1]), minRange.contains(v) { return v }
        return nil
    }

    /// "1.234,50" -> 1234.5 | "1,2" -> 1.2 | "1.2" -> 1.2
    static func number(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.contains(",") {
            s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        }
        return Double(s)
    }

    // OCR lê o cifrão como "S": "RS 7,02", "RS7,02", "Est. de RS1,63/km".
    private static let misreadCurrency = try! NSRegularExpression(pattern: #"\bRS\s?(?=\d)"#)

    static func normalize(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        return misreadCurrency
            .stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "R\\$ ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [[String]] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { result in
            (0..<result.numberOfRanges).map { i in
                Range(result.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}

import Foundation

/// Dia lido na tela. O ano só aparece em "Detalhes da viagem"; a lista mostra "qui., 10 de dez.".
struct TripDay: Equatable, Hashable, Sendable {
    var year: Int?
    var month: Int
    var day: Int
    /// 1 = domingo ... 7 = sábado (`Calendar.weekday`). nil = a tela não mostrou.
    var weekday: Int?
}

/// Viagem concluída lida de um print do "Histórico de ganhos" ou de "Detalhes da viagem" do Uber Driver.
/// Distância e tempo são só do trecho com passageiro: o histórico não mostra a busca nem a espera.
struct ParsedTrip: Equatable, Sendable {
    var fare: Double
    var vehicle: String = ""          // "Moto", "Moto Prioridade". Vazio = não lido.
    var durationSec: Int?
    var km: Double?
    var surge: Double?                // parcela de preço dinâmico ("R$ 4,00 Preço dinâmico")
    var hour: Int
    var minute: Int
    var day: TripDay?                 // nil = o cabeçalho do dia não estava no print
    /// Só o bairro. O endereço completo é do passageiro e não é guardado.
    var originBairro: String?
    var destinationBairro: String?

    init(fare: Double, hour: Int, minute: Int) {
        self.fare = fare
        self.hour = hour
        self.minute = minute
    }

    /// Completa campos vazios com os de outra leitura da mesma viagem (print repetido, lista e detalhe).
    mutating func fillGaps(from other: ParsedTrip) {
        if vehicle.isEmpty { vehicle = other.vehicle }
        durationSec = durationSec ?? other.durationSec
        km = km ?? other.km
        surge = surge ?? other.surge
        day = day ?? other.day
        originBairro = originBairro ?? other.originBairro
        destinationBairro = destinationBairro ?? other.destinationBairro
    }
}

/// Texto reconhecido com posição normalizada (0 a 1). `y` é o centro vertical medido de CIMA para baixo.
struct OCRBox: Equatable, Sendable {
    var text: String
    var x: Double
    var y: Double
    var height: Double
}

struct TripParseResult: Equatable, Sendable {
    var trips: [ParsedTrip] = []
    /// Cartões com "Cancelado" ou R$ 0,00. Não entram no histórico.
    var cancelled = 0
    /// Cartões com tarifa e distância, mas sem horário legível. Sem horário não há data.
    var unreadable = 0
    var isDetail = false
}

struct ResolvedTrip: Equatable, Sendable {
    var trip: ParsedTrip
    var date: Date
    /// true = o print não mostrava o dia e foi usado o dia escolhido na revisão.
    var assumedDay: Bool
}

/// Identidade da viagem: minuto + tarifa. Um motorista não faz duas corridas no mesmo minuto com a mesma tarifa,
/// e o km fica de fora porque o OCR pode não ler a distância num dos prints.
enum TripKey {
    static func make(date: Date, fare: Double) -> String {
        "\(Int((date.timeIntervalSince1970 / 60).rounded(.down)))|\(Int((fare * 100).rounded()))"
    }
}

/// Números de uma viagem para o resumo. Separado do modelo SwiftData para testar no pacote de Core.
struct TripFigure: Equatable, Sendable {
    var date: Date
    var fare: Double
    var km: Double?
    var durationSec: Int?
    var surge: Double?
}

struct TripSummary: Equatable, Sendable {
    var count = 0
    var gross = 0.0
    var kmTotal = 0.0
    /// Ganho ÷ km com passageiro, só das viagens com km lido. nil = nenhuma tem km.
    var revenuePerKm: Double?
    var paidHours = 0.0
    /// Ganho ÷ horas com passageiro, só das viagens com tempo lido. Não conta busca nem espera.
    var grossPerPaidHour: Double?
    var surgeTotal = 0.0
    var days = 0

    struct Day: Equatable, Sendable {
        var start: Date
        var count: Int
        var gross: Double
    }
}

/// Parser dos prints do Uber Driver. Formato REAL conferido em 5 prints de 11/12/2026 (Rio):
///
/// "Histórico de ganhos" (lista, mais nova em cima):
///   "R$ 23,65" [Aumentou] "18:37" / "Moto · 15 min 51 segundos · 9.60 km" / "R$ 4,00 Preço dinâmico" / mapa
///   / endereço de origem / endereço de destino. Cabeçalho do dia entre cartões: "qui., 10 de dez.", acima
///   dos cartões daquele dia. Cancelada: "R$ 0,00" / "Moto · Cancelado pelo usuário".
/// "Detalhes da viagem":
///   "Moto • 11 de dez. de 2026 • 20:15" / "R$ 12,29" / "Preço antecipado: R$ 12,29" / mapa
///   / "Duração" "Distância" / "3 min 38 segundos" "1.50 km" / origem / destino / "Pontos ganhos: 2 pontos".
/// Endereço: "Rua X, Bairro - Rio de Janeiro - RJ, 22271-020, Brasil", quebrado em 1 a 3 linhas.
/// Os textos de teste são transcritos dos prints, não saída do Vision: afinar com leitura real quando houver.
enum TripParser {

    // MARK: Expressões

    // R$ 23,65 | R$ 1.234,50. "RS" cobre o $ lido como S.
    private static let moneyRegex = try! NSRegularExpression(
        pattern: #"R[\$S]\s*(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})"#)
    // Cartão começa com a tarifa. Até 3 caracteres antes cobrem o ícone do passageiro lido como letra.
    private static let fareStartRegex = try! NSRegularExpression(pattern: #"^\S{0,3}\s*R[\$S]\s*\d"#)
    /// Hora em que começa o dia de ganhos da Uber. Antes dela, a lista mostra a viagem sob o dia anterior.
    static let earningsDayStartHour = 4

    private static let timeRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)([01]?\d|2[0-3]):([0-5]\d)(?!\d)"#)
    private static let pureTimeRegex = try! NSRegularExpression(pattern: #"^([01]?\d|2[0-3]):([0-5]\d)$"#)
    private static let kmRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:[.,]\d+)?)\s*km\b"#, options: [.caseInsensitive])
    private static let hourRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*h(?:oras?)?\b"#, options: [.caseInsensitive])
    private static let minRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*min\w*"#, options: [.caseInsensitive])
    private static let secRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*s(?:eg\w*)?\b"#, options: [.caseInsensitive])
    // "qui., 10 de dez." Sem âncora no fim: se o total do dia vier na mesma linha, o cabeçalho não se perde.
    private static let dayHeaderRegex = try! NSRegularExpression(
        pattern: #"^(seg|ter|qua|qui|sex|s[aá]b|dom)\w*\.?,?\s+(\d{1,2})\s+de\s+([a-zç]{3,9})\.?(?=\s|$)"#,
        options: [.caseInsensitive])
    // "11 de dez. de 2026"
    private static let fullDayRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})\s+de\s+([a-zç]{3,9})\.?\s+de\s+(\d{4})"#, options: [.caseInsensitive])
    // "Nome, Bairro - Cidade - UF, 00000-000, Brasil"
    private static let addressWithBairro = try! NSRegularExpression(
        pattern: #"^(.+?),\s*(.+?)\s+-\s+(.+?)\s+-\s+([A-Z]{2}),\s*\d{5}-?\d{3},?\s*Bras\S{0,3}$"#)
    // "Lugar - Cidade - UF, 00000-000, Brasil" (nome de lugar sem rua, sem bairro separado)
    private static let addressPlain = try! NSRegularExpression(
        pattern: #"^(.+?)\s+-\s+(.+?)\s+-\s+([A-Z]{2}),\s*\d{5}-?\d{3},?\s*Bras\S{0,3}$"#)
    private static let endsWithBrasil = try! NSRegularExpression(pattern: #"Bras\S{0,3}$"#)

    private static let months = ["jan": 1, "fev": 2, "mar": 3, "abr": 4, "mai": 5, "jun": 6,
                                 "jul": 7, "ago": 8, "set": 9, "out": 10, "nov": 11, "dez": 12]
    private static let weekdays = ["dom": 1, "seg": 2, "ter": 3, "qua": 4, "qui": 5, "sex": 6, "sab": 7, "sáb": 7]

    // MARK: Linhas

    /// Junta caixas da mesma linha da tela (centro a menos de meia altura) e ordena da esquerda para a direita.
    /// Assim "R$ 23,65", "Aumentou" e "18:37" viram uma linha só e o horário não cai no cartão de cima.
    static func rows(from boxes: [OCRBox]) -> [String] {
        let sorted = boxes
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.y < $1.y }
        var rows: [[OCRBox]] = []
        for box in sorted {
            if let first = rows.last?.first, abs(box.y - first.y) <= 0.5 * min(box.height, first.height) {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.map { $0.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }
    }

    // MARK: Entrada

    static func parse(lines rawLines: [String]) -> TripParseResult {
        let lines = mergeSplitSurge(rawLines.map(normalize).filter { !$0.isEmpty })
        if lines.contains(where: { $0.range(of: "detalhes da viagem", options: .caseInsensitive) != nil }) {
            return parseDetail(lines)
        }
        return parseList(lines)
    }

    // MARK: Lista

    private struct Card {
        var day: TripDay?
        var lines: [String]
        var time: (hour: Int, minute: Int)?
    }

    private static func parseList(_ lines: [String]) -> TripParseResult {
        var result = TripParseResult()
        var cards: [Card] = []
        var day: TripDay?
        var strayTime: (hour: Int, minute: Int)?

        for line in lines {
            // O cabeçalho fica acima dos cartões daquele dia: vale para os cartões seguintes.
            if let header = dayHeader(in: line) {
                day = header
                continue
            }
            if isFareStart(line) {
                var card = Card(day: day, lines: [line], time: findTime(in: line))
                if card.time == nil { card.time = strayTime }
                strayTime = nil
                cards.append(card)
                continue
            }
            // Antes do primeiro cartão só há barra de status (relógio) e o cartão cortado de cima: ignora.
            guard !cards.isEmpty else { continue }
            if let t = pureTime(line) {
                // Horário solto com o cartão atual já datado = horário do próximo cartão lido antes da tarifa.
                if cards[cards.count - 1].time == nil { cards[cards.count - 1].time = t } else { strayTime = t }
                continue
            }
            cards[cards.count - 1].lines.append(line)
        }

        for card in cards {
            let body = card.lines
            if body.contains(where: { $0.range(of: "cancelad", options: .caseInsensitive) != nil }) {
                result.cancelled += 1
                continue
            }
            guard let fare = firstMoney(in: body[0]) else { continue }
            if fare <= 0 { result.cancelled += 1; continue }
            // Sem linha de distância ou tempo não é cartão de viagem (total do período, por exemplo).
            guard let metaIndex = (1..<body.count).first(where: {
                kilometers(in: body[$0]) != nil || durationSeconds(in: body[$0]) != nil
            }) else { continue }
            guard let time = card.time else { result.unreadable += 1; continue }

            let meta = body[metaIndex]
            var trip = ParsedTrip(fare: fare, hour: time.hour, minute: time.minute)
            trip.vehicle = vehicle(in: meta)
            trip.durationSec = durationSeconds(in: meta)
            trip.km = kilometers(in: meta)
            trip.surge = body.dropFirst().lazy.compactMap { surgeAmount(in: $0) }.first
            trip.day = card.day
            let stops = addressBairros(in: Array(body[(metaIndex + 1)...]))
            trip.originBairro = stops.first ?? nil
            trip.destinationBairro = stops.count > 1 ? stops[1] : nil
            result.trips.append(trip)
        }
        return result
    }

    // MARK: Detalhe

    private static func parseDetail(_ lines: [String]) -> TripParseResult {
        var result = TripParseResult()
        result.isDetail = true
        guard let headerIndex = lines.firstIndex(where: { fullDay(in: $0) != nil }),
              let day = fullDay(in: lines[headerIndex]),
              let time = findTime(in: lines[headerIndex]) else {
            result.unreadable = 1
            return result
        }
        let fare = lines.lazy.filter(isFareStart).compactMap(firstMoney).first
            ?? lines.lazy.filter { $0.range(of: "antecipado", options: .caseInsensitive) != nil }
                .compactMap(firstMoney).first
        guard let fare else { result.unreadable = 1; return result }
        if fare <= 0 { result.cancelled = 1; return result }

        let others = lines.indices.filter { $0 != headerIndex }.map { lines[$0] }
        var trip = ParsedTrip(fare: fare, hour: time.hour, minute: time.minute)
        trip.vehicle = vehicle(in: lines[headerIndex])
        trip.day = day
        trip.durationSec = others.lazy.compactMap(durationSeconds).first
        trip.km = others.lazy.compactMap(kilometers).first
        let stops = addressBairros(in: Array(lines[(headerIndex + 1)...]))
        trip.originBairro = stops.first ?? nil
        trip.destinationBairro = stops.count > 1 ? stops[1] : nil
        result.trips = [trip]
        return result
    }

    // MARK: Data

    /// Dá data a cada viagem e junta repetidas (mesmo minuto e tarifa), completando campos vazios.
    /// Viagem sem dia no print usa `fallbackDay`. Sem ano, vale o ano de `reference` ou o anterior: o que bater
    /// com o dia da semana do cabeçalho e não cair no futuro.
    static func resolve(_ trips: [ParsedTrip], fallbackDay: Date, reference: Date,
                        calendar: Calendar) -> (trips: [ResolvedTrip], unresolved: Int) {
        let fallback = calendar.dateComponents([.year, .month, .day], from: fallbackDay)
        var byKey: [String: ResolvedTrip] = [:]
        var order: [String] = []
        var unresolved = 0
        // Cartão que aparece num print com cabeçalho e no seguinte sem ele: hora + tarifa iguais herdam o dia lido.
        // Km e tempo entram na chave: hora e tarifa iguais em dias diferentes não fundem viagens distintas.
        func slot(_ t: ParsedTrip) -> String {
            "\(t.hour)|\(t.minute)|\(Int((t.fare * 100).rounded()))|\(t.km.map { Int(($0 * 100).rounded()) } ?? -1)|\(t.durationSec ?? -1)"
        }
        var daysBySlot: [String: Set<TripDay>] = [:]
        for t in trips { if let d = t.day { daysBySlot[slot(t), default: []].insert(d) } }
        for trip in trips {
            let inherited = trip.day == nil ? daysBySlot[slot(trip)].flatMap { $0.count == 1 ? $0.first : nil } : nil
            let assumed = trip.day == nil && inherited == nil
            let day = trip.day ?? inherited
                ?? TripDay(year: fallback.year, month: fallback.month ?? 1, day: fallback.day ?? 1)
            guard var date = date(hour: trip.hour, minute: trip.minute, day: day,
                                  reference: reference, calendar: calendar) else {
                unresolved += 1
                continue
            }
            // O cabeçalho da lista ("sex., 11 de dez.", sem ano) é o dia de ganhos da Uber, que vai até as 4h:
            // viagem de 0:00 a 3:59 sob ele é do dia seguinte no calendário (print de 12/12/2026 06:29: 0:48 sob
            // "sex., 11 de dez.", portal com sáb. 12/12 00:48). Detalhe (com ano) e dia escolhido ficam como estão.
            // O corte das 4h vem do relatório semanal da Uber (seg. 04:00 a seg. 04:00); falta print entre 3h e 6h.
            if day.year == nil, trip.hour < Self.earningsDayStartHour,
               let next = calendar.date(byAdding: .day, value: 1, to: date) {
                date = next
            }
            let key = TripKey.make(date: date, fare: trip.fare)
            if var existing = byKey[key] {
                existing.trip.fillGaps(from: trip)
                existing.assumedDay = existing.assumedDay && assumed
                byKey[key] = existing
            } else {
                byKey[key] = ResolvedTrip(trip: trip, date: date, assumedDay: assumed)
                order.append(key)
            }
        }
        return (order.compactMap { byKey[$0] }, unresolved)
    }

    private static func date(hour: Int, minute: Int, day: TripDay, reference: Date, calendar: Calendar) -> Date? {
        let referenceYear = calendar.component(.year, from: reference)
        let years = day.year.map { [$0] } ?? [referenceYear, referenceYear - 1]
        let limit = reference.addingTimeInterval(36 * 3_600)
        for year in years {
            var c = DateComponents()
            c.year = year; c.month = day.month; c.day = day.day; c.hour = hour; c.minute = minute
            guard let d = calendar.date(from: c) else { continue }
            // Calendar aceita 31/11 e devolve 01/12: confere a volta.
            let back = calendar.dateComponents([.year, .month, .day], from: d)
            guard back.year == year, back.month == day.month, back.day == day.day else { continue }
            if day.year == nil && d > limit { continue }
            if let weekday = day.weekday, calendar.component(.weekday, from: d) != weekday { continue }
            return d
        }
        return nil
    }

    // MARK: Resumo

    static func summary(_ trips: [TripFigure], calendar: Calendar) -> TripSummary {
        var s = TripSummary()
        guard !trips.isEmpty else { return s }
        s.count = trips.count
        s.gross = trips.map(\.fare).reduce(0, +)
        let withKm = trips.filter { ($0.km ?? 0) > 0 }
        s.kmTotal = withKm.compactMap(\.km).reduce(0, +)
        if s.kmTotal > 0 { s.revenuePerKm = withKm.map(\.fare).reduce(0, +) / s.kmTotal }
        let withTime = trips.filter { ($0.durationSec ?? 0) > 0 }
        s.paidHours = Double(withTime.compactMap(\.durationSec).reduce(0, +)) / 3_600
        if s.paidHours > 0 { s.grossPerPaidHour = withTime.map(\.fare).reduce(0, +) / s.paidHours }
        s.surgeTotal = trips.compactMap(\.surge).reduce(0, +)
        s.days = Set(trips.map { calendar.startOfDay(for: $0.date) }).count
        return s
    }

    /// Total por dia, do mais recente para o mais antigo.
    static func byDay(_ trips: [TripFigure], calendar: Calendar) -> [TripSummary.Day] {
        Dictionary(grouping: trips) { calendar.startOfDay(for: $0.date) }
            .map { TripSummary.Day(start: $0.key, count: $0.value.count, gross: $0.value.map(\.fare).reduce(0, +)) }
            .sorted { $0.start > $1.start }
    }

    // MARK: Peças

    private static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        for dot in ["•", "∙", "●", "⋅"] { t = t.replacingOccurrences(of: dot, with: "·") }
        return t.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
    }

    /// "R$ 4,00" sozinho seguido de "Preço dinâmico" = uma linha só de preço dinâmico, não tarifa de cartão.
    private static func mergeSplitSurge(_ lines: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if i + 1 < lines.count, isOnlyMoney(line), isSurgeLabel(lines[i + 1]) {
                out.append(line + " " + lines[i + 1])
                i += 2
            } else {
                out.append(line)
                i += 1
            }
        }
        return out
    }

    private static func isOnlyMoney(_ line: String) -> Bool {
        guard let m = match(moneyRegex, line) else { return false }
        return m.range.location == 0 && m.range.length == (line as NSString).length
    }

    private static func isSurgeLabel(_ line: String) -> Bool {
        line.range(of: #"din.?mic"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isFareStart(_ line: String) -> Bool {
        guard match(fareStartRegex, line) != nil else { return false }
        return !isSurgeLabel(line) && line.range(of: "antecipado", options: .caseInsensitive) == nil
    }

    private static func firstMoney(in line: String) -> Double? {
        guard let m = match(moneyRegex, line), let whole = group(m, 1, line), let cents = group(m, 2, line),
              let value = Double(whole.replacingOccurrences(of: ".", with: "") + "." + cents) else { return nil }
        return value
    }

    private static func surgeAmount(in line: String) -> Double? {
        isSurgeLabel(line) ? firstMoney(in: line) : nil
    }

    private static func findTime(in line: String) -> (hour: Int, minute: Int)? {
        guard let m = match(timeRegex, line), let h = group(m, 1, line).flatMap(Int.init),
              let mm = group(m, 2, line).flatMap(Int.init) else { return nil }
        return (h, mm)
    }

    private static func pureTime(_ line: String) -> (hour: Int, minute: Int)? {
        match(pureTimeRegex, line) == nil ? nil : findTime(in: line)
    }

    static func kilometers(in line: String) -> Double? {
        guard let m = match(kmRegex, line), let raw = group(m, 1, line),
              let km = Double(raw.replacingOccurrences(of: ",", with: ".")), (0...300).contains(km) else { return nil }
        return km
    }

    /// "15 min 51 segundos" = 951. "1 h 05 min" = 3.900. nil = a linha não tem tempo.
    static func durationSeconds(in line: String) -> Int? {
        func value(_ re: NSRegularExpression) -> Int? {
            match(re, line).flatMap { group($0, 1, line) }.flatMap(Int.init)
        }
        let h = value(hourRegex), m = value(minRegex), s = value(secRegex)
        guard h != nil || m != nil || s != nil else { return nil }
        let total = (h ?? 0) * 3_600 + (m ?? 0) * 60 + (s ?? 0)
        return total > 0 && total < 6 * 3_600 ? total : nil
    }

    /// Texto antes do primeiro algarismo: "Moto Prioridade · 4 min..." vira "Moto Prioridade".
    private static func vehicle(in line: String) -> String {
        let prefix = String(line.prefix { !$0.isNumber })
        let trimmed = prefix.trimmingCharacters(in: CharacterSet(charactersIn: " ·.-|"))
        return trimmed.count <= 30 && trimmed.first?.isLetter == true ? trimmed : ""
    }

    private static func dayHeader(in line: String) -> TripDay? {
        guard let m = match(dayHeaderRegex, line),
              let wd = group(m, 1, line)?.lowercased(),
              let day = group(m, 2, line).flatMap(Int.init),
              let monthName = group(m, 3, line),
              let month = monthNumber(monthName) else { return nil }
        return TripDay(year: nil, month: month, day: day, weekday: weekdays[wd])
    }

    private static func fullDay(in line: String) -> TripDay? {
        guard let m = match(fullDayRegex, line),
              let day = group(m, 1, line).flatMap(Int.init),
              let monthName = group(m, 2, line),
              let month = monthNumber(monthName),
              let year = group(m, 3, line).flatMap(Int.init) else { return nil }
        return TripDay(year: year, month: month, day: day, weekday: nil)
    }

    private static func monthNumber(_ name: String) -> Int? {
        months[String(name.lowercased().prefix(3))]
    }

    /// Bairro de cada endereço, na ordem da tela (origem, destino). Elemento nil = endereço achado sem bairro
    /// (nome de lugar). Cada endereço termina numa linha com "Brasil" e é montado de baixo para cima, com o
    /// menor número de linhas (até 3) que fecha o formato. Nunca atravessa o fim de outro endereço.
    static func addressBairros(in lines: [String]) -> [String?] {
        var found: [String?] = []
        var floor = 0
        for j in lines.indices where j >= floor && match(endsWithBrasil, lines[j]) != nil {
            guard let assembled = assemble(lines, endingAt: j, floor: floor) else { continue }
            found.append(assembled.bairro)
            floor = j + 1
        }
        return found
    }

    private static func assemble(_ lines: [String], endingAt j: Int, floor: Int) -> (start: Int, bairro: String?)? {
        func joined(_ k: Int) -> String? {
            let start = j - k + 1
            guard start >= floor else { return nil }
            // Linha acima que já fecha outro endereço é limite.
            if (start..<j).contains(where: { match(endsWithBrasil, lines[$0]) != nil }) { return nil }
            return lines[start...j].joined(separator: " ")
        }
        for k in 1...3 {
            guard let text = joined(k) else { break }
            if let m = match(addressWithBairro, text), let raw = group(m, 2, text) {
                var bairro = raw.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                // "R. X, 120 - Copacabana, Rio de Janeiro - RJ": o grupo 2 é o número e o bairro vem antes da cidade.
                if bairro.allSatisfy({ $0.isNumber || $0 == " " }), let city = group(m, 3, text),
                   let first = city.split(separator: ",").first, city.contains(",") {
                    bairro = first.trimmingCharacters(in: .whitespaces)
                }
                let valid = (2...40).contains(bairro.count) && bairro.contains(where: \.isLetter)
                return (j - k + 1, valid ? bairro : nil)
            }
        }
        for k in 1...3 {
            guard let text = joined(k) else { break }
            if match(addressPlain, text) != nil { return (j - k + 1, nil) }
        }
        return nil
    }

    // MARK: Regex

    private static func match(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
        guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
        return String(s[r])
    }
}

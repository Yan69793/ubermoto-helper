import Foundation

/// O que a captura reporta para a telemetria (pesquisa de 10/12/2026, ideias 1 e 2).
/// Só contagem e tempo. Nada de endereço, tarifa ou texto lido.
enum CaptureEvent: Equatable, Sendable {
    case monitoring(seconds: Double, dischargePoints: Double?)
    /// Quadros entregues pelo SCStream desde o último lote, por status, antes de qualquer filtro.
    case frames(complete: Int, idle: Int, other: Int, longestGapAny: Double, longestGapComplete: Double)
    /// Formato do buffer no começo da sessão. Serve para decidir a pendência do padding da luminância.
    case bufferFormat(String)
    case ocrRun
    case ocrFailure
    /// Tempo do Vision numa leitura, sem a espera por vaga.
    case ocrDuration(seconds: Double, level: String)
    /// Só domínio e código do erro do Vision.
    case ocrError(String)
    /// Letras cirílicas trocadas por latinas numa leitura.
    case homoglyphs(Int)
    /// Estado térmico e Pouca Energia do iPhone durante o intervalo monitorado.
    case device(seconds: Double, thermal: String, lowPower: Bool)
    /// Reserva do OCR: a leitura caiu do `.accurate` para o `.fast` (timeout, erro, vazio, accurate ainda
    /// travado), foi adiada pelo aquecimento, achou oferta só pelo `.fast` (não avisada) ou o leitor travou.
    case ocrFallback(String)
    /// Tela lida que não virou oferta, com o motivo do parser (nil quando o parser não disse).
    case rejection(String?)
    /// Oferta avisada. `latency` = do quadro chegar até a oferta sair.
    case offerDelivered(latency: Double, minNumberConfidence: Double?)
    /// Leitura válida barrada pela deduplicação de 60 s.
    case offerRepeated
    case consensus(OfferConsensus.Outcome)
    case streamDrop
    case resumeAttempt
    /// A captura voltou depois de uma queda. `automatic` = pelo religamento, sem o seletor.
    /// `blindSeconds` conta a partir do desbloqueio (ou da queda, se o aparelho já estava desbloqueado),
    /// para o tempo com a tela bloqueada não virar falha da captura.
    case captureBack(blindSeconds: Double, automatic: Bool)
    /// Volta de uma queda sem bloqueio nem desbloqueio observado, num iPhone em que o aviso de bloqueio
    /// nunca chegou (provavelmente sem senha). Pode ter sido tela bloqueada, então não soma no tempo cego.
    case captureBackUnverified(seconds: Double, automatic: Bool)
    /// A queda terminou sem a captura voltar: Parar, seletor cancelado ou app encerrado.
    case dropAbandoned
    /// Erro do sistema numa queda, num religamento ou numa subida pelo seletor. Só domínio e código
    /// (`CaptureFailure.label`): sem ele a telemetria dizia que o religamento falhava, mas não por quê.
    /// `lowPower` = Modo de Pouca Energia ligado na hora. nil = não lido.
    case captureError(moment: CaptureFailure.Moment, label: String, background: Bool, lowPower: Bool? = nil)
    /// O que a tela do Uber disse sobre a corrida e o que o app fez com isso. Texto fixo do app.
    case ride(String)
    /// Frase de interface já filtrada por `ScreenVocabulary`. Nunca leva nome, rua nem valor.
    case screenPhrase(String)
    /// O banco recusou uma gravação. Texto fixo do app mais domínio e código do erro.
    case saveFailure(String)
    /// Botão "Perdi uma oferta": apareceu oferta e o app não avisou.
    case missedByUser
    /// Consulta ao mapa da Apple (geocodificação ou rota). `outcome` vem de `MapLookupOutcome`: "ok",
    /// "sem resultado", "cancelada" ou "erro <domínio> <código>[ <nome>]". Nunca leva o endereço nem a
    /// mensagem do erro (que pode repetir o texto pedido). `background` = app em segundo plano quando o
    /// pedido SAIU, não quando voltou.
    case mapLookup(kind: String, outcome: String, background: Bool)
}

/// Contadores de um dia de captura. Fica só no aparelho e sai por exportação manual.
struct CaptureMetrics: Codable, Equatable, Sendable {

    enum Counter: String, CaseIterable {
        case monitoredSeconds, batterySeconds, batteryPoints, lowPowerSeconds
        case ocrSeconds, ocrTimed, homoglyphs
        case frameComplete, frameIdle, frameOther
        case ocrRun, ocrFailure
        case offerDelivered, offerRepeated, missedByUser
        case consensusFirst, consensusConfirmed, consensusConflict
        case streamDrop, resumeAttempt, captureBackAuto, captureBackManual
        case blindSecondsAuto, blindSecondsManual, backAfterLongBreak, dropAbandoned
        case backUnverified, secondsUnverified
    }

    enum Maximum: String, CaseIterable {
        case lastOfferTimestamp
        case longestGapAny, longestGapComplete, longestBlind
    }

    /// Volta depois de mais que isso, com o aparelho desbloqueado, é tratada como pausa do motorista
    /// (almoço, fim do turno) e não soma no tempo cego. Fica em contador próprio.
    static let longBreak: TimeInterval = 1_800
    /// Frases diferentes por dia. O arquivo não cresce sem limite.
    static let maxPhrases = 80

    enum Group: String, CaseIterable {
        case rejection = "rejeicao"
        case latency = "latencia"
        case confidence = "confianca"
        case consensusDelay = "confirmacao"
        case buffer = "buffer"
        case maps = "mapa"
        case ocrFallback = "reserva"
        case ocrDuration = "leitura"
        case ocrError = "erroleitura"
        case thermal = "calor"
        case captureError = "captura"
        case ride = "corrida"
        case screenPhrase = "frase"
        case saveFailure = "gravacao"

        var title: String {
            switch self {
            case .ride: return "Corrida lida na tela"
            case .screenPhrase: return "Frases de tela ainda sem uso"
            case .saveFailure: return "Falhas ao gravar no histórico"
            case .maps: return "Consultas de mapa"
            case .captureError: return "Erros da captura"
            case .ocrFallback: return "Reserva do OCR (modo rápido não avisa oferta)"
            case .ocrDuration: return "Duração da leitura"
            case .ocrError: return "Erros da leitura"
            case .thermal: return "Segundos em cada estado térmico"
            case .rejection: return "Telas sem oferta"
            // Do quadro que virou oferta até ela sair do processador. Não inclui leituras anteriores
            // do mesmo cartão nem a notificação, então é menor que o tempo desde o cartão aparecer.
            case .latency: return "Processamento do quadro até a oferta"
            case .confidence: return "Confiança do OCR nos números"
            // Otimista: o banner da própria notificação muda a tela e antecipa a releitura.
            case .consensusDelay: return "Segunda leitura (otimista, com o banner na tela)"
            case .buffer: return "Formato do quadro"
            }
        }
    }

    /// "2026-12-10", no fuso do aparelho.
    var day: String
    private(set) var counters: [String: Double] = [:]
    private(set) var maxima: [String: Double] = [:]
    /// Hora de cada queda do dia, com o rótulo do erro. Opcional: arquivo de versão anterior não tem o campo.
    private(set) var dropTimes: [String]?
    /// Fica com as mais novas.
    static let maxDropTimes = 50

    init(day: String) { self.day = day }

    func value(_ counter: Counter) -> Double { counters[counter.rawValue] ?? 0 }
    func value(_ maximum: Maximum) -> Double { maxima[maximum.rawValue] ?? 0 }

    /// Entradas de um grupo, da mais frequente para a menos.
    func entries(_ group: Group) -> [(key: String, count: Int)] {
        let prefix = group.rawValue + "."
        return counters
            .filter { $0.key.hasPrefix(prefix) }
            .map { (key: String($0.key.dropFirst(prefix.count)), count: Int($0.value)) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.key < $1.key }
    }

    /// Quedas do dia. `streamDrop` só conta a que o app tenta religar. A encerrada pelo sistema (tela apagada, bloqueada
    /// ou parada pelo controle) ficava só na lista de horas: em 28/12 a tela dizia zero com quatro quedas.
    var dropCount: Int { max(Int(value(.streamDrop)), dropTimes?.count ?? 0) }

    /// Bateria gasta entre duas leituras. O iPhone informa a carga em degraus, e o mesmo degrau não pode contar duas vezes.
    /// HIPÓTESE: é o que explica consumo impossível como os 134 pontos por hora de 22/12. Tirar e pôr o carregador zera a
    /// referência e não está coberto.
    /// `lowest` = menor carga vista desde a última pausa, nil sem leitura anterior ou no carregador.
    static func discharge(lowest: Double?, charge: Double?) -> (points: Double?, lowest: Double?) {
        guard let charge else { return (nil, nil) }
        guard let lowest else { return (nil, charge) }
        return (max(0, lowest - charge) * 100, min(lowest, charge))
    }

    var batteryPointsPerHour: Double? {
        let duration = value(.batterySeconds)
        guard duration >= 900 else { return nil }
        return value(.batteryPoints) * 3600 / duration
    }

    /// Média do Vision por leitura. nil = nenhuma medida ainda.
    var averageReadingSeconds: Double? {
        value(.ocrTimed) > 0 ? value(.ocrSeconds) / value(.ocrTimed) : nil
    }

    mutating func record(_ event: CaptureEvent, now: Date = .now) {
        switch event {
        case let .monitoring(seconds, discharge):
            guard seconds > 0, seconds <= 15 else { return }
            add(.monitoredSeconds, seconds)
            if let discharge, (0...100).contains(discharge) {
                add(.batterySeconds, seconds)
                add(.batteryPoints, discharge)
            }
        case let .frames(complete, idle, other, gapAny, gapComplete):
            add(.frameComplete, Double(complete))
            add(.frameIdle, Double(idle))
            add(.frameOther, Double(other))
            raise(.longestGapAny, to: gapAny)
            raise(.longestGapComplete, to: gapComplete)
        case .bufferFormat(let description):
            add(.buffer, key: description)
        case .ocrRun:
            add(.ocrRun)
        case .ocrFailure:
            add(.ocrFailure)
        case let .ocrDuration(seconds, level):
            guard seconds >= 0 else { return }
            add(.ocrSeconds, seconds)
            add(.ocrTimed)
            add(.ocrDuration, key: (level == "fast" ? "rápido " : "preciso ") + Self.bucket(reading: seconds))
        case .ocrError(let label):
            add(.ocrError, key: label)
        case .homoglyphs(let count):
            add(.homoglyphs, Double(count))
        case let .device(seconds, thermal, lowPower):
            guard seconds > 0, seconds <= 15 else { return }
            add(.thermal, key: thermal, seconds)
            if lowPower { add(.lowPowerSeconds, seconds) }
        case .ocrFallback(let reason):
            add(.ocrFallback, key: reason)
        case .rejection(let reason):
            add(.rejection, key: Self.rejectionKey(reason))
        case let .offerDelivered(latency, confidence):
            raise(.lastOfferTimestamp, to: now.timeIntervalSince1970)
            add(.offerDelivered)
            add(.latency, key: Self.bucket(seconds: latency))
            if let confidence { add(.confidence, key: Self.bucket(confidence: confidence)) }
        case .offerRepeated:
            add(.offerRepeated)
        case .consensus(let outcome):
            switch outcome {
            case .first:
                add(.consensusFirst)
            case .conflict:
                add(.consensusFirst)
                add(.consensusConflict)
            case .confirmed(let delay):
                add(.consensusConfirmed)
                add(.consensusDelay, key: Self.bucket(seconds: delay))
            case .repeated:
                break
            }
        case .streamDrop:
            add(.streamDrop)
        case .resumeAttempt:
            add(.resumeAttempt)
        case let .captureBack(blindSeconds, automatic):
            add(automatic ? .captureBackAuto : .captureBackManual)
            let seconds = Swift.max(0, blindSeconds)
            if seconds > Self.longBreak {
                add(.backAfterLongBreak)
            } else {
                add(automatic ? .blindSecondsAuto : .blindSecondsManual, seconds)
                raise(.longestBlind, to: seconds)
            }
        case let .captureBackUnverified(seconds, automatic):
            add(automatic ? .captureBackAuto : .captureBackManual)
            add(.backUnverified)
            add(.secondsUnverified, Swift.max(0, seconds))
        case .dropAbandoned:
            add(.dropAbandoned)
        case let .captureError(moment, label, background, lowPower):
            let place = background ? "fundo" : "frente"
            add(.captureError, key: "\(moment.rawValue) \(label) (\(place))")
            // Aqui passa toda queda, inclusive a encerrada pelo sistema, que não conta como `streamDrop`.
            if moment == .drop {
                let time = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
                let clock = String(format: "%02d:%02d:%02d", time.hour ?? 0, time.minute ?? 0, time.second ?? 0)
                let power = lowPower.map { $0 ? ", Pouca Energia ligada" : ", Pouca Energia desligada" } ?? ""
                keep(dropTimes: (dropTimes ?? []) + ["\(clock) \(label) (\(place)\(power))"])
            }
        case .ride(let what):
            add(.ride, key: what)
        case .screenPhrase(let phrase):
            let known = counters[Group.screenPhrase.rawValue + "." + phrase] != nil
            if known || entries(.screenPhrase).count < Self.maxPhrases { add(.screenPhrase, key: phrase) }
        case .saveFailure(let what):
            add(.saveFailure, key: what)
        case .missedByUser:
            add(.missedByUser)
        case let .mapLookup(kind, outcome, background):
            add(.maps, key: "\(kind) \(outcome) (\(background ? "fundo" : "frente"))")
        }
    }

    /// Soma os contadores e fica com o maior de cada máximo. O dia é o do receptor.
    func merging(_ other: CaptureMetrics) -> CaptureMetrics {
        var out = self
        for (key, amount) in other.counters { out.counters[key, default: 0] += amount }
        for (key, amount) in other.maxima { out.maxima[key] = Swift.max(out.maxima[key] ?? 0, amount) }
        out.keep(dropTimes: (dropTimes ?? []) + (other.dropTimes ?? []))
        return out
    }

    // MARK: - Chaves

    /// Motivo do parser sem os números (que são da oferta) e sem cifrão nem unidade.
    static func rejectionKey(_ reason: String?) -> String {
        guard let reason else { return "sem motivo" }
        let head = String(reason.prefix { !$0.isNumber })
            .replacingOccurrences(of: "R$/km", with: "valor por distância")
            .trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? "sem motivo" : head
    }

    static func bucket(seconds: Double) -> String {
        switch seconds {
        case ..<1: return "ate 1 s"
        case ..<2: return "ate 2 s"
        case ..<4: return "ate 4 s"
        case ..<8: return "ate 8 s"
        default: return "mais de 8 s"
        }
    }

    static func bucket(reading seconds: Double) -> String {
        switch seconds {
        case ..<0.15: return "ate 0,15 s"
        case ..<0.3: return "ate 0,3 s"
        case ..<0.6: return "ate 0,6 s"
        case ..<1.2: return "ate 1,2 s"
        default: return "mais de 1,2 s"
        }
    }

    static func bucket(confidence: Double) -> String {
        switch confidence {
        case 0.9...: return "90 ou mais"
        case 0.7...: return "70 a 89"
        case 0.5...: return "50 a 69"
        default: return "abaixo de 50"
        }
    }

    // MARK: - Resumo para a tela

    /// Linhas para o grupo "Diagnóstico da captura". Sem cifrão e sem unidade de distância.
    var summaryLines: [String] {
        func count(_ counter: Counter) -> String { String(Int(value(counter))) }
        func seconds(_ amount: Double) -> String { String(format: "%.0f s", amount) }
        let average = averageReadingSeconds.map { String(format: ", média de %.2f s", $0) } ?? ""
        var lines = [
            "Dia \(day)",
            "Quadros: \(count(.frameComplete)) novos, \(count(.frameIdle)) parados, \(count(.frameOther)) outros",
            "Maior silêncio: \(seconds(value(.longestGapAny))) sem quadro algum, \(seconds(value(.longestGapComplete))) sem quadro novo",
            "Leituras: \(count(.ocrRun)), com falha \(count(.ocrFailure))\(average), letras trocadas \(count(.homoglyphs))",
            "Ofertas: \(count(.offerDelivered)) entregues ao cálculo, \(count(.offerRepeated)) releituras, \(count(.missedByUser)) perdidas",
            "Consenso em sombra: \(count(.consensusFirst)) assinaturas, \(count(.consensusConfirmed)) confirmadas, \(count(.consensusConflict)) conflitos (conflito não é erro)",
            "Quedas: \(dropCount), tentativas \(count(.resumeAttempt)), voltas sozinho \(count(.captureBackAuto)), voltas pelo seletor \(count(.captureBackManual)), sem volta \(count(.dropAbandoned)) (contadas ao reabrir o app)",
            "Tempo cego desde o desbloqueio: \(seconds(value(.blindSecondsAuto))) até voltar sozinho, \(seconds(value(.blindSecondsManual))) até voltar pelo seletor, maior \(seconds(value(.longestBlind)))",
            "Voltas depois de pausa de mais de 30 min (fora do tempo cego): \(count(.backAfterLongBreak))",
            "Voltas não verificadas (mais de 1 min, ou bloqueio sem desbloqueio visto): \(count(.backUnverified)), \(seconds(value(.secondsUnverified)))",
        ]
        if let dropTimes { lines.append("Hora das quedas: " + dropTimes.joined(separator: ", ")) }
        for group in Group.allCases {
            let items = entries(group)
            guard !items.isEmpty else { continue }
            lines.append(group.title + ": " + items.map { "\($0.key) (\($0.count))" }.joined(separator: ", "))
        }
        return lines
    }

    // MARK: - Interno

    private mutating func keep(dropTimes all: [String]) {
        dropTimes = all.isEmpty ? nil : Array(all.suffix(Self.maxDropTimes))
    }

    private mutating func add(_ counter: Counter, _ amount: Double = 1) {
        counters[counter.rawValue, default: 0] += amount
    }

    private mutating func add(_ group: Group, key: String, _ amount: Double = 1) {
        counters[group.rawValue + "." + key, default: 0] += amount
    }

    private mutating func raise(_ maximum: Maximum, to amount: Double) {
        maxima[maximum.rawValue] = Swift.max(maxima[maximum.rawValue] ?? 0, amount)
    }
}

/// Rótulo do resultado de uma consulta ao mapa, só com domínio e código do erro.
/// Fica em Core para ser testável sem MapKit.
enum MapLookupOutcome {
    static let ok = "ok"
    static let noResult = "sem resultado"
    static let cancelled = "cancelada"

    /// Cancelamento é do próprio app (oferta nova cancela a checagem anterior), não falha da Apple:
    /// contar como erro inflaria justamente o número que diz se o mapa funciona em segundo plano.
    static func isCancellation(domain: String, code: Int) -> Bool {
        (domain == NSURLErrorDomain && code == NSURLErrorCancelled)
            || domain == "Swift.CancellationError"
    }

    /// Códigos de `MKError` (MapKit). Fixos na API pública, repetidos aqui para não depender de MapKit.
    static let mapKitNames: [Int: String] = [
        1: "desconhecido",
        2: "falha no servidor",
        3: "limite de consultas",
        4: "endereco nao achado",
        5: "rota nao achada",
        6: "resposta ilegivel",
    ]

    private static let safeDomainCharacters =
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ._")

    static func label(domain: String, code: Int) -> String {
        if isCancellation(domain: domain, code: code) { return cancelled }
        // Domínio só com letras ASCII, ponto e sublinhado, e curto: vira chave do contador e aparece
        // na tela, então nenhum número (tarifa, distância, número da casa) passa por aqui.
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: domain.unicodeScalars.filter { safeDomainCharacters.contains($0) }.prefix(40))
        let safeDomain = String(scalars)
        var text = "erro \(safeDomain.isEmpty ? "?" : safeDomain) \(code)"
        if domain == "MKErrorDomain", let name = mapKitNames[code] { text += " " + name }
        return text
    }

    /// Endereço que a Apple diz não existir: vale guardar a falta por um tempo e não perguntar de novo.
    static func isNotFound(domain: String, code: Int) -> Bool {
        domain == "MKErrorDomain" && code == 4
    }
}

/// Lembra por pouco tempo as chaves que a Apple disse não achar, para a mesma oferta relida (destino,
/// rota e volta pedem o mesmo endereço em sequência) não gastar outra consulta e o limite de pedidos.
/// Falha de rede ou de servidor não entra: essas a próxima oferta tenta de novo.
///
/// O tempo é monotônico e conta o aparelho dormindo (`ContinuousClock`): relógio do aparelho ajustado
/// para trás não estica a janela, e 10 min de tela apagada contam como 10 min. (`systemUptime` para
/// durante o sono e esticava a janela; achado do CodeRabbit no #3.) Toda consulta tira as chaves vencidas: endereço não fica
/// em memória depois dos 5 min só porque nenhuma outra falta chegou.
struct RecentMisses {
    let ttl: TimeInterval
    let limit: Int
    private(set) var entries: [String: TimeInterval] = [:]

    init(ttl: TimeInterval = 300, limit: Int = 50) {
        self.ttl = ttl
        self.limit = limit
    }

    private static let origin = ContinuousClock.now

    /// Segundos desde a primeira leitura deste relógio no processo, contando o sono do aparelho.
    static func uptime() -> TimeInterval {
        let elapsed = origin.duration(to: ContinuousClock.now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Também tira as vencidas.
    mutating func contains(_ key: String, now: TimeInterval = RecentMisses.uptime()) -> Bool {
        prune(now)
        return entries[key] != nil
    }

    mutating func insert(_ key: String, now: TimeInterval = RecentMisses.uptime()) {
        prune(now)
        entries[key] = now
        while entries.count > limit, let oldest = entries.min(by: { $0.value < $1.value })?.key {
            entries[oldest] = nil
        }
    }

    /// Vencida = passou do prazo, ou gravada "no futuro" (não acontece com relógio monotônico; defesa barata).
    private mutating func prune(_ now: TimeInterval) {
        entries = entries.filter { now - $0.value >= 0 && now - $0.value < ttl }
    }
}

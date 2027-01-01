import Foundation

/// Ofertas já avisadas, para o mesmo cartão relido não avisar duas vezes e a oferta que voltou avisar de novo.
///
/// Até 30/12/2026 a mesma tarifa com o mesmo km ficava calada por 60 s, mesmo depois de sair da tela. O motorista
/// desistia de uma, a Uber mandava de novo e ela aparecia sem aviso, como se o app tivesse parado de ler.
struct RecentOffers {

    enum Verdict: Equatable {
        case deliver, repeated
        /// A corrida do Radar voltou como "Exclusivo".
        case turnedIntoAccept
        /// Saiu da tela e apareceu de novo.
        case returned
    }

    /// Por quanto tempo o mesmo cartão parado na tela fica calado.
    var window: TimeInterval = 60
    /// Leituras seguidas sem sinal da oferta para dizer que ela saiu. Uma só pode ser quadro no meio da animação.
    var minMissing = 2
    /// PREMISSA: tempo mínimo entre dois avisos da mesma oferta, para lista que pisca não repetir sem parar.
    var minGap: TimeInterval = 10

    private struct Seen {
        var at: Date
        var button: OfferParser.UberButton?
        let fare: Double
        let km: Double
        var missing = 0
    }
    private var seen: [String: Seen] = [:]

    /// Leitura válida. `counts` = false em quadro atrasado, que não prova o que está na tela agora.
    /// `accepted` = cartão da corrida já aceita: repete os números da oferta aceita e não é uma chamada nova.
    mutating func observe(_ offer: ParsedOffer, lines: [String], button: OfferParser.UberButton?, accepted: Bool,
                          counts: Bool, at now: Date) -> Verdict {
        seen = seen.filter { now.timeIntervalSince($0.value.at) < window }
        let key = offer.signature
        if counts { markMissing(lines, shown: offer) }
        guard var known = seen[key] else {
            seen[key] = Seen(at: now, button: button, fare: offer.fare, km: offer.pickupKm + offer.tripKm)
            return .deliver
        }
        defer { seen[key] = known }
        // O pedido da Lalamove fica aberto o tempo que o motorista quiser. Enquanto está na tela, é o mesmo aviso.
        guard !offer.isLalamove else {
            known.at = now
            return .repeated
        }
        // Visto na tela em 23/12/2026. Uma vez só: depois de "Aceitar", o botão guardado não volta atrás.
        let turned = known.button == .interest && button == .accept
        if known.button != .accept { known.button = button ?? known.button }
        if turned {
            known.at = now
            known.missing = 0
            return .turnedIntoAccept
        }
        guard counts else { return .repeated }
        let gone = known.missing >= minMissing && !accepted
        // Cedo demais: guarda a ausência, e a próxima leitura do cartão decide.
        if gone, now.timeIntervalSince(known.at) < minGap { return .repeated }
        known.missing = 0
        guard gone else { return .repeated }
        known.at = now
        known.button = button
        return .returned
    }

    /// Leitura sem oferta válida. Só conta como ausência quando nada nela sugere que o cartão continua lá: linha do
    /// próprio app é a Central ou um aviso por cima da Uber, e botão ou R$/km é cartão com a tarifa mal lida.
    /// Outro app por cima (Waze) ainda conta, e a volta dele repete o aviso, no máximo um a cada `minGap`.
    mutating func missed(lines: [String]) {
        guard !lines.contains(where: OfferParser.isOwnLine), !OfferParser.showsOfferCard(lines) else { return }
        markMissing(lines, shown: nil)
    }

    /// Saída já provada não se apaga com pedaço de cartão: a volta costuma começar por ele. Só o aviso a zera.
    private mutating func markMissing(_ lines: [String], shown: ParsedOffer?) {
        guard !lines.isEmpty else { return }       // leitura vazia não diz nada
        for (key, known) in seen where key != shown?.signature && known.missing < minMissing {
            // Mesma distância com outra tarifa pode ser o mesmo cartão com um dígito trocado.
            if let shown, abs(shown.pickupKm + shown.tripKm - known.km) < 0.05 { continue }
            seen[key]?.missing = OfferParser.mentions(fare: known.fare, in: lines) ? 0 : known.missing + 1
        }
    }
}

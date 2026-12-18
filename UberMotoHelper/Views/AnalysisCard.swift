import SwiftUI

extension Verdict {
    var color: Color {
        switch self {
        case .green: .green
        case .yellow: .yellow
        case .red: .red
        }
    }
}

/// Cartão do resultado. Hierarquia: custo até o passageiro > R$/km total > lucro > resto.
struct AnalysisCard: View {
    let analysis: OfferAnalysis
    var date: Date?
    var risk: RiskAssessment? = nil
    var riskUnverified = false
    var route: MonitorController.RouteStatus = .idle
    var returnTrip: MonitorController.ReturnStatus = .idle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(analysis.verdict.color).frame(width: 14, height: 14)
                Text(analysis.grossPerHour == nil ? "Parcial por km, " + analysis.verdict.label : analysis.verdict.label).font(.headline)
                Spacer()
                Text(analysis.offer.fare.brl).font(.title2.bold()).monospacedDigit()
            }

            ForEach(analysis.reasons, id: \.self) { reason in
                Label(reason.label, systemImage: reason == .preferredDestination ? "star.fill" : "hand.raised.fill")
                    .font(.subheadline.weight(.semibold))
            }

            // Logo abaixo do veredito: é a segunda decisão da oferta (pedido de 08/12, "o alerta tem que ser maior").
            if returnTrip != .idle { returnRow }

            if analysis.offer.pickupUnknown {
                // 99 Entrega: só a distância total. O custo de todo o trajeto vira o número central.
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custo do trajeto total").font(.caption).foregroundStyle(.secondary)
                    Text(analysis.totalCost.brl)
                        .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("A plataforma não separou a busca. Conta feita sobre \(analysis.totalKm.br()) km.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(analysis.offer.isLalamove ? "Custo até a coleta" : "Custo até o passageiro").font(.caption).foregroundStyle(.secondary)
                    Text(analysis.pickupCost.brl)
                        .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    Text((analysis.offer.isLalamove ? "Aprox. " : "") + "\(analysis.offer.pickupKm.br()) km sem receber"
                         + (analysis.offer.pickupMin.map { " · \(Int($0)) min" } ?? ""))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }

            if analysis.offer.destinationAddress != nil || analysis.offer.pickupAddress != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let destination = analysis.offer.destinationAddress {
                        Label(destination, systemImage: "flag.checkered").font(.subheadline.weight(.semibold))
                    }
                    if let pickup = analysis.offer.pickupAddress {
                        Label(pickup, systemImage: "person.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if analysis.offer.destinationAddress != nil, risk != nil || riskUnverified {
                riskRow
            }
            if route != .idle { routeRow }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    metric("R$/km total", analysis.revenuePerKm.brl)
                    metric("Lucro estimado", analysis.profit.brl)
                }
                GridRow {
                    metric("Bruto/h", analysis.grossPerHour?.brl ?? "sem tempo")
                    metric("Distância paga", analysis.offer.pickupUnknown
                           ? "não informada" : "\(Int((analysis.paidDistanceShare * 100).rounded()))%")
                }
                GridRow {
                    metric("Km total", "\(analysis.totalKm.br()) km")
                    metric("Custo total", analysis.totalCost.brl)
                }
            }

            if let net = analysis.profitPerHour {
                LabeledContent("Lucro estimado por hora", value: net.brl).bold()
            } else {
                Text("Sem duração total. A meta por hora ficou fora da cor.").font(.caption)
                if let reference = FoodHistory.estimate(analysis.offer) { Text(reference).bold() }
                if analysis.offer.isFoodDelivery {
                    Text("99 Food pode mostrar só o nome da loja. Sem os dois endereços confirmados e a consulta de trajeto ativa, não há tempo da Apple.").font(.caption2)
                }
                if case .done(let result) = route, let minutes = result.drivingMinutes {
                    Text("Tempo de carro estimado pela Apple do embarque ao destino, \(minutes.rounded(.up).br(0)) min. Não inclui busca ou espera.").font(.caption)
                }
            }

            if let chained = analysis.chained { chainedRow(chained) }
            if let trip = analysis.offer.tripMin, let factor = RideTiming.factor(RideTiming.load(), at: .now) {
                Text("Nas suas \(factor.count) corridas perto deste horário, a viagem levou \(factor.ratio.br(2)) vez o informado. Aqui daria \((trip * factor.ratio).br(0)) min.")
                    .font(.caption)
            }

            if let date {
                Text(date.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(analysis.verdict.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(analysis.verdict.color, lineWidth: 2))
    }

    private func range(_ r: ClosedRange<Double>) -> String {
        r.upperBound - r.lowerBound < 0.01 ? r.lowerBound.brl : "\(r.lowerBound.brl) a \(r.upperBound.brl)"
    }

    /// Recebida com outra viagem em andamento. Faixa porque a Uber não diz se a busca já conta o resto da atual.
    private func chainedRow(_ c: ChainedRide) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Durante outra viagem").font(.headline)
            LabeledContent("Lucro que ela acrescenta", value: c.addedProfit.brl)
            if let added = c.addedPerHour { LabeledContent("Lucro/h dela", value: range(added)) }
            if let both = c.combinedProfit { LabeledContent("Lucro das duas", value: both.brl) }
            if let both = c.combinedPerHour { LabeledContent("Lucro/h das duas", value: range(both)) }
            if let end = c.minutesToFinish {
                LabeledContent("Até terminar tudo", value: "\(end.lowerBound.br(0)) a \(end.upperBound.br(0)) min")
            }
            Text("Em faixa, porque a Uber não informa se a busca já conta o resto da viagem atual. Sem espera.").font(.caption2)
        }
        .font(.subheadline)
    }

    @ViewBuilder private var riskRow: some View {
        let approx = risk?.approximate == true ? " Endereço aproximado, sem número confirmado." : ""
        switch risk?.level {
        case .inside(let name, let bairro)?:
            Label("Destino dentro de área mapeada: \(place(name, bairro)).\(approx)",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.red)
        case .near(let name, let bairro, let meters)?:
            Label("Destino perto de área mapeada: \(place(name, bairro)), a \(Int(meters.rounded())) m.\(approx)",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
        case .clear?:
            Label("Nenhuma favela mapeada a menos de \(Int(RiskZoneIndex.nearMeters)) m do destino.\(approx)",
                  systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
        case .outsideCoverage?:
            Label("Destino fora da área coberta pelo mapa (só município do Rio).", systemImage: "map")
                .font(.caption).foregroundStyle(.secondary)
        case nil:
            Label("Área mapeada não verificada (sem rede, endereço sem confirmação ou consulta interrompida).", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Trajeto de carro busca -> destino. A moto pode cortar caminho que o carro não corta.
    @ViewBuilder private var routeRow: some View {
        switch route {
        case .idle:
            EmptyView()
        case .checking:
            Label("Conferindo o trajeto de carro até o destino…", systemImage: "arrow.triangle.turn.up.right.diamond")
                .font(.caption).foregroundStyle(.secondary)
        case .noPickup:
            Label("Trajeto não verificado: a oferta não traz o endereço de busca.", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        case .unverified:
            Label("Trajeto não verificado (sem rede, endereço sem confirmação, consulta interrompida ou fora do município do Rio).",
                  systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        case .done(let a):
            let hits = a.primary.hits
            let approx = a.approximate ? " Endereço aproximado: a Apple só achou o bairro." : ""
            if a.approximate {
                Text(a.primary.entersAny ? "Embarque aproximado. A rota simulada cruza área mapeada. Trajeto real não confirmado." : "Embarque sem número confirmado. Trajeto real não verificado.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if a.state == .indeterminate {
                Label(RouteAssessment.unverifiedText + approx, systemImage: "questionmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if a.state == .clear {
                Label("Trajeto de carro sem área mapeada a menos de \(Int(RiskZoneIndex.routeNearMeters)) m.\(approx) A moto pode cortar caminho.",
                      systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label(a.primary.entersAny ? "Trajeto de carro passa por área mapeada:"
                                               : "Trajeto de carro passa perto de área mapeada:",
                          systemImage: a.primary.entersAny ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(a.primary.entersAny ? Color.red : Color.secondary)
                    ForEach(Array(hits.prefix(4).enumerated()), id: \.offset) { _, hit in
                        Text("• " + place(hit.name, hit.bairro) + (hit.inside ? "" : ", a \(Int(hit.closestMeters.rounded())) m"))
                            .font(.caption)
                    }
                    if hits.count > 4 { Text("e outras \(hits.count - 4)").font(.caption).foregroundStyle(.secondary) }
                    let notes = (a.notes + approx).trimmingCharacters(in: .whitespaces)
                    if !notes.isEmpty { Text(notes).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
    }

    /// A oferta contando a volta vazia até casa. Rota de carro da Apple, a moto pode fazer menos.
    @ViewBuilder private var returnRow: some View {
        switch returnTrip {
        case .idle:
            EmptyView()
        case .noHome:
            Label("Volta para casa: preencha o endereço de casa em Ajustes.", systemImage: "house")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        case .checking:
            Label("Calculando a volta para casa…", systemImage: "house")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        case .unverified:
            Label("Volta para casa não calculada (sem rede, endereço sem confirmação ou consulta interrompida).", systemImage: "questionmark.circle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        case .done(let r):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "house.fill")
                    Text("Com a volta: \(r.verdict.label)")
                }
                // Amarelo sobre fundo claro não se lê no sol. A cor já está no fundo e na borda.
                .font(.title2.bold()).foregroundStyle(r.verdict == .yellow ? Color.primary : r.verdict.color)
                Text("\(r.revenuePerKm.brl)/km")
                    .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        metric("Volta vazia", "\(r.km.br()) km" + (r.minutes.map { " · \(Int($0.rounded())) min" } ?? ""))
                        metric("Custo da volta", r.cost.brl)
                    }
                    GridRow {
                        metric("R$/km com volta", r.revenuePerKm.brl)
                        metric("Lucro com volta", r.profit.brl)
                    }
                }
                Text("Conta a volta inteira sem passageiro. Rota de carro, a moto pode fazer menos.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(r.verdict.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(r.verdict.color, lineWidth: 2))
        }
    }

    private func place(_ name: String, _ bairro: String) -> String {
        bairro.isEmpty || bairro == name ? name : "\(name), \(bairro)"
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.semibold)).monospacedDigit()
        }
    }
}

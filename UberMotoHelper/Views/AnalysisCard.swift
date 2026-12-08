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
    /// nil = oferta sem registro (teste manual): o botão não aparece.
    var accepted: Bool? = nil
    var onToggleAccepted: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(analysis.verdict.color).frame(width: 14, height: 14)
                Text(analysis.verdict.label).font(.headline)
                Spacer()
                Text(analysis.offer.fare.brl).font(.title2.bold()).monospacedDigit()
            }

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
                    Text("Custo até o passageiro").font(.caption).foregroundStyle(.secondary)
                    Text(analysis.pickupCost.brl)
                        .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("\(analysis.offer.pickupKm.br()) km sem receber"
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

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    metric("R$/km total", analysis.revenuePerKm.brl)
                    metric("Lucro estimado", analysis.profit.brl)
                }
                GridRow {
                    metric("R$/hora", analysis.grossPerHour?.brl ?? "sem tempo")
                    metric("Distância paga", analysis.offer.pickupUnknown
                           ? "não informada" : "\(Int((analysis.paidDistanceShare * 100).rounded()))%")
                }
                GridRow {
                    metric("Km total", "\(analysis.totalKm.br()) km")
                    metric("Custo total", analysis.totalCost.brl)
                }
            }

            if let accepted, let onToggleAccepted {
                Button(action: onToggleAccepted) {
                    Label(accepted ? "Aceita (toque para desmarcar)" : "Aceitei esta corrida",
                          systemImage: accepted ? "checkmark.circle.fill" : "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(accepted ? .green : .accentColor)
            }

            if let date {
                Text(date.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(analysis.verdict.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(analysis.verdict.color, lineWidth: 2))
    }

    @ViewBuilder private var riskRow: some View {
        let approx = risk?.approximate == true ? " Endereço aproximado: a Apple só achou o bairro." : ""
        switch risk?.level {
        case .inside(let name, let bairro)?:
            Label("Destino dentro de área de risco: \(place(name, bairro)).\(approx)",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.red)
        case .near(let name, let bairro, let meters)?:
            Label("Destino perto de área de risco: \(place(name, bairro)), a \(Int(meters.rounded())) m.\(approx)",
                  systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
        case .clear?:
            Label("Nenhuma favela mapeada a menos de \(Int(RiskZoneIndex.nearMeters)) m do destino.\(approx)",
                  systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
        case .outsideCoverage?:
            Label("Destino fora da área coberta pelo mapa (só município do Rio).", systemImage: "map")
                .font(.caption).foregroundStyle(.secondary)
        case nil:
            Label("Área de risco não verificada (sem rede ou endereço não achado).", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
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

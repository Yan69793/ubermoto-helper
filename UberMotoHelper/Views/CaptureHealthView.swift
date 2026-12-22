import SwiftUI

struct CaptureHealthView: View {
    @Environment(MonitorController.self) private var monitor

    private var stateLabel: String {
        switch monitor.state {
        case .running: "Ativa, leitura pausada nesta tela"
        case .picking: "Aguardando autorização"
        case .idle: "Desligada"
        case .failed: "Interrompida"
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let metrics = MetricsStore.shared.today()
            List {
                Section("Hoje") {
                    LabeledContent("Captura", value: stateLabel)
                    LabeledContent("Tempo observado", value: duration(metrics.value(.monitoredSeconds)))
                    LabeledContent("Ofertas lidas", value: count(metrics, .offerDelivered))
                    if metrics.value(.lastOfferTimestamp) > 0 {
                        LabeledContent("Última oferta") {
                            Text(Date(timeIntervalSince1970: metrics.value(.lastOfferTimestamp)), style: .time)
                        }
                    }
                    LabeledContent("Perdas informadas", value: count(metrics, .missedByUser))
                    LabeledContent("Bateria do iPhone", value: metrics.batteryPointsPerHour.map {
                        String(format: "%.1f pontos/h", $0)
                    } ?? "Sem amostra suficiente")
                    Text("Conta intervalos de até 15 s entre lotes de quadros em segundo plano. O consumo inclui todos os apps e exige 15 min de amostras fora do carregador.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Continuidade") {
                    LabeledContent("Quedas", value: count(metrics, .streamDrop))
                    LabeledContent("Tentativas automáticas", value: count(metrics, .resumeAttempt))
                    LabeledContent("Voltas automáticas", value: count(metrics, .captureBackAuto))
                    LabeledContent("Voltas pelo seletor", value: count(metrics, .captureBackManual))
                    LabeledContent("Sem captura até voltar", value: duration(metrics.value(.blindSecondsAuto) + metrics.value(.blindSecondsManual)))
                    LabeledContent("Intervalos não verificados", value: duration(metrics.value(.secondsUnverified)))
                    LabeledContent("Maior pausa entre quadros", value: duration(metrics.value(.longestGapAny)))
                }
                Section("Leitura") {
                    LabeledContent("Tentativas de OCR", value: count(metrics, .ocrRun))
                    LabeledContent("Falhas de OCR", value: count(metrics, .ocrFailure))
                    LabeledContent("Tempo médio do OCR", value: metrics.averageReadingSeconds.map {
                        String(format: "%.2f s", $0)
                    } ?? "Sem amostra")
                    Text("Tempo entre o quadro e o cálculo, sem incluir a entrega do aviso pelo iOS.")
                        .font(.footnote).foregroundStyle(.secondary)
                    entries(metrics, .latency)
                }
                if !metrics.entries(.thermal).isEmpty {
                    Section("Temperatura do iPhone, em segundos") {
                        entries(metrics, .thermal)
                        LabeledContent("Com Pouca Energia", value: duration(metrics.value(.lowPowerSeconds)))
                    }
                }
                if !metrics.entries(.ocrError).isEmpty {
                    Section("Erros da leitura") { entries(metrics, .ocrError) }
                }
                if let times = metrics.dropTimes {
                    Section("Hora das quedas") {
                        ForEach(Array(times.reversed().enumerated()), id: \.offset) { Text($0.element) }
                    }
                }
                if !metrics.entries(.captureError).isEmpty {
                    Section("Erros da captura") { entries(metrics, .captureError) }
                }
            }
        }
        .navigationTitle("Saúde da captura")
    }

    private func entries(_ metrics: CaptureMetrics, _ group: CaptureMetrics.Group) -> some View {
        ForEach(metrics.entries(group), id: \.key) { item in
            LabeledContent(item.key, value: String(item.count))
        }
    }

    private func count(_ metrics: CaptureMetrics, _ counter: CaptureMetrics.Counter) -> String {
        String(Int(metrics.value(counter)))
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }
}

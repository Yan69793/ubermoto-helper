import SwiftUI

struct MotoCostsView: View {
    @AppStorage(SettingsKeys.costPerKm) private var applied = 0.40
    @AppStorage("nmax.gas") private var gas = 6.52
    @AppStorage("nmax.efficiency") private var efficiency = 0.0
    @AppStorage("nmax.service") private var service = 0.0
    @AppStorage("nmax.rubber") private var tires = 0.0
    @AppStorage("nmax.parts") private var parts = 0.0
    @AppStorage("nmax.insurance") private var insurance = 0.0
    @AppStorage("nmax.tax") private var tax = 0.0
    @AppStorage("nmax.depreciation") private var depreciation = 0.0
    @AppStorage("nmax.km") private var km = 0.0
    @AppStorage("nmax.log") private var log = ""
    @AppStorage("nmax.next") private var next = 0.0

    private func input(_ title: String, _ binding: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: binding, format: .number.precision(.fractionLength(0...3)))
                .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 115)
        }
    }

    var body: some View {
        Form {
            Section("Combustível") {
                input("Gasolina por litro", $gas)
                input("Consumo medido em km/l", $efficiency)
                Link("Referência inicial da ANP, Rio, 6 a 12/12/2026, R$ 6,52/l",
                     destination: URL(string: "https://www.gov.br/anp/pt-br/assuntos/precos-e-defesa-da-concorrencia/precos/arq-sintese-semanal/2026/sintese-precos-50-2026.pdf")!)
            }
            Section("Mesmo período de 12 meses") {
                input("Quilômetros rodados", $km)
                input("Revisões e óleo", $service)
                input("Pneus", $tires)
                input("Freios, transmissão e outros", $parts)
                input("Seguro", $insurance)
                input("IPVA e licenciamento", $tax)
                input("Desvalorização", $depreciation)
                Text("Informe gastos em reais, sem repetir peças já incluídas nas revisões. Zero exclui a despesa.").font(.caption)
            }
            Section("Custo por km") {
                LabeledContent("Em uso nas ofertas", value: applied.brl)
                if let result = MotoCost.calculate(gas: gas, efficiency: efficiency, km: km,
                                                   wear: [service, tires, parts], fixed: [insurance, tax, depreciation]) {
                    use("Variável", result.variable)
                    use("Com despesas anuais", result.full)
                    if [service, tires, parts, insurance, tax, depreciation].contains(0) {
                        Text("Parcial. Há despesas zeradas.").foregroundStyle(.orange)
                    }
                } else {
                    Text("Preencha consumo, preço e quilometragem positivos. Não use despesas negativas.")
                }
            }
            Section("Manutenção") {
                Link("Conferir revisões na Yamaha", destination: URL(string: "https://www.yamaha-motor.com.br/servicos")!)
                input("Próxima revisão no km", $next)
                Text("Histórico de serviços, data e odômetro").font(.caption)
                TextEditor(text: $log).frame(minHeight: 100)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Minha NMAX")
    }

    private func use(_ title: String, _ value: Double) -> some View {
        let rounded = (value * 100).rounded() / 100
        return Button("Usar \(title.lowercased()), \(rounded.brl)/km") { applied = rounded }
            .disabled(!(0.01...10).contains(rounded))
    }
}

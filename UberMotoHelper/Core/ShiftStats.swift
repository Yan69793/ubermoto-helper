import Foundation

struct WorkShift: Codable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date?
    var initialKm: Double?
    var finalKm: Double?
    var costPerKm: Double

    func contains(_ date: Date, now: Date) -> Bool {
        date >= start && date < (end ?? now)
    }

    func overlaps(_ other: WorkShift) -> Bool {
        start < (other.end ?? .distantFuture) && other.start < (end ?? .distantFuture)
    }

    var distance: Double? {
        guard let initialKm, let finalKm, initialKm >= 0, finalKm >= initialKm else { return nil }
        return finalKm - initialKm
    }

    func net(for stats: ShiftStats) -> Double? {
        guard stats.count > 0, let distance, distance > 0, distance >= stats.knownKm else { return nil }
        return stats.gross - distance * costPerKm
    }
}

/// O que o salvamento fez com o turno em andamento. Corrigir ou registrar turno antigo não conta.
enum ShiftChange: Equatable {
    case opened, closed

    init?(before: [WorkShift], saved: WorkShift) {
        let wasActive = before.first { $0.id == saved.id }?.end == nil && before.contains { $0.id == saved.id }
        if saved.end == nil, !wasActive { self = .opened }
        else if saved.end != nil, wasActive { self = .closed }
        else { return nil }
    }
}

struct ShiftStats {
    struct Sample {
        let trip: TripFigure
        let origin: String?
        let destination: String?
        let assumedDay: Bool
    }

    struct Group: Identifiable {
        var id: String
        var stats: ShiftStats
    }

    enum Dimension: String, CaseIterable {
        case origin = "Origem", destination = "Destino", hour = "Hora", weekday = "Dia"
    }

    let count: Int
    let gross: Double
    let assumed: Int
    let knownKm: Double
    let kmCount: Int
    let timedCount: Int
    let paidSeconds: Double
    let completeCount: Int
    let marginPerPaidHour: Double?

    init(_ samples: [Sample], cost: Double) {
        let trips = samples.map(\.trip)
        count = trips.count
        gross = trips.reduce(0) { $0 + $1.fare }
        assumed = samples.filter(\.assumedDay).count
        let distances = trips.compactMap(\.km).filter { $0 > 0 }
        knownKm = distances.reduce(0, +)
        kmCount = distances.count
        let times = trips.compactMap(\.durationSec).filter { $0 > 0 }
        timedCount = times.count
        paidSeconds = Double(times.reduce(0, +))
        var margin = 0.0, seconds = 0.0, n = 0
        for trip in trips {
            guard let km = trip.km, km > 0, let duration = trip.durationSec, duration > 0 else { continue }
            margin += trip.fare - km * cost
            seconds += Double(duration)
            n += 1
        }
        completeCount = n
        marginPerPaidHour = seconds > 0 ? margin * 3600 / seconds : nil
    }

    static func key(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    static func grouped(_ samples: [Sample], by dimension: Dimension, cost: Double, calendar: Calendar) -> [Group] {
        var buckets = [String: [Sample]]()
        for sample in samples {
            let label: String?
            switch dimension {
            case .origin: label = sample.origin
            case .destination: label = sample.destination
            case .hour: label = String(format: "%02dh", calendar.component(.hour, from: sample.trip.date))
            case .weekday: label = calendar.weekdaySymbols[calendar.component(.weekday, from: sample.trip.date) - 1]
            }
            guard let label, !key(label).isEmpty else { continue }
            let name = dimension == .origin || dimension == .destination ? (centers[key(label)]?.name ?? key(label)) : label
            buckets[name, default: []].append(sample)
        }
        return buckets.map { Group(id: $0.key, stats: ShiftStats($0.value, cost: cost)) }
            .sorted { lhs, rhs in
                if lhs.stats.count != rhs.stats.count { return lhs.stats.count > rhs.stats.count }
                return lhs.id < rhs.id
            }
    }

    struct Center {
        let name: String
        let latitude: Double
        let longitude: Double
    }

    // Prefeitura da Cidade do Rio de Janeiro, 15/12/2026. Centroides, não locais de viagens.
    // https://services1.arcgis.com/OlP4dGNtIcnD3RYf/arcgis/rest/services/db_MI_Bairros/FeatureServer/0/query?where=1%3D1&outFields=NOME&returnCentroid=true&returnGeometry=false&outSR=4326&f=json
    static let centers: [String: Center] = {
        var result = [String: Center]()
        for row in coordinates.split(separator: "\n") {
            let parts = row.split(separator: "|")
            guard parts.count == 3, let lat = Double(parts[1]), let lon = Double(parts[2]) else { continue }
            let name = String(parts[0])
            result[key(name)] = Center(name: name, latitude: lat, longitude: lon)
        }
        return result
    }()

    private static let coordinates = """
    Abolição|-22.88584|-43.29947
    Acari|-22.82221|-43.34119
    Alto da Boa Vista|-22.96067|-43.26082
    Anchieta|-22.82385|-43.39956
    Andaraí|-22.92915|-43.25341
    Anil|-22.95699|-43.33873
    Bancários|-22.79222|-43.18123
    Bangu|-22.85830|-43.48518
    Barra da Tijuca|-22.99852|-43.37304
    Barra de Guaratiba|-23.03867|-43.55050
    Barros Filho|-22.83475|-43.36397
    Benfica|-22.89241|-43.24048
    Bento Ribeiro|-22.86728|-43.36087
    Bonsucesso|-22.86583|-43.25396
    Botafogo|-22.95217|-43.18614
    Brás de Pina|-22.83110|-43.29736
    Cachambi|-22.88991|-43.27399
    Cacuia|-22.82210|-43.18387
    Caju|-22.87907|-43.22058
    Camorim|-22.97124|-43.43097
    Campinho|-22.88510|-43.34749
    Campo Grande|-22.89185|-43.55256
    Campo dos Afonsos|-22.87826|-43.38335
    Cascadura|-22.88500|-43.33034
    Catete|-22.92677|-43.18006
    Catumbi|-22.91983|-43.19713
    Cavalcanti|-22.87050|-43.31689
    Centro|-22.90625|-43.17863
    Cidade Nova|-22.91006|-43.20168
    Cidade Universitária|-22.85430|-43.22825
    Cidade de Deus|-22.94798|-43.36285
    Cocotá|-22.80417|-43.18073
    Coelho Neto|-22.83244|-43.35068
    Colégio|-22.83991|-43.33637
    Complexo do Alemão|-22.86137|-43.27366
    Copacabana|-22.97079|-43.18758
    Cordovil|-22.81889|-43.29247
    Cosme Velho|-22.94180|-43.20166
    Cosmos|-22.90813|-43.61290
    Costa Barros|-22.82494|-43.37026
    Curicica|-22.95228|-43.38724
    Del Castilho|-22.87954|-43.27188
    Deodoro|-22.85171|-43.38653
    Encantado|-22.89722|-43.30409
    Engenheiro Leal|-22.87431|-43.32524
    Engenho Novo|-22.90900|-43.26866
    Engenho da Rainha|-22.86318|-43.29424
    Engenho de Dentro|-22.90163|-43.29590
    Estácio|-22.91649|-43.20416
    Flamengo|-22.93451|-43.17411
    Freguesia (Ilha)|-22.78470|-43.16865
    Freguesia (Jacarepaguá)|-22.93177|-43.33857
    Galeão|-22.80782|-43.23639
    Gamboa|-22.89713|-43.19327
    Gardênia Azul|-22.95924|-43.35105
    Gericinó|-22.84311|-43.47792
    Glória|-22.91921|-43.17359
    Grajaú|-22.92934|-43.27019
    Grumari|-23.04677|-43.53096
    Guadalupe|-22.83906|-43.37537
    Guaratiba|-22.99210|-43.58944
    Gávea|-22.97983|-43.23884
    Higienópolis|-22.87368|-43.26215
    Honório Gurgel|-22.84751|-43.35698
    Humaitá|-22.95510|-43.20093
    Inhaúma|-22.87188|-43.28200
    Inhoaíba|-22.91172|-43.59400
    Ipanema|-23.01180|-43.19601
    Irajá|-22.83489|-43.32648
    Itanhangá|-22.98593|-43.31022
    Jabour|-22.88098|-43.49326
    Jacarepaguá|-22.94430|-43.38076
    Jacarezinho|-22.88724|-43.25738
    Jacaré|-22.89302|-43.25750
    Jardim América|-22.81005|-43.32353
    Jardim Botânico|-22.96430|-43.22357
    Jardim Carioca|-22.80559|-43.19317
    Jardim Guanabara|-22.81293|-43.20205
    Jardim Sulacap|-22.89578|-43.39394
    Joá|-23.00791|-43.28707
    Lagoa|-22.97155|-43.20936
    Lapa|-22.91349|-43.18097
    Laranjeiras|-22.93548|-43.18842
    Leblon|-22.98398|-43.22581
    Leme|-22.96222|-43.16511
    Lins de Vasconcelos|-22.91419|-43.28518
    Madureira|-22.87228|-43.33654
    Magalhães Bastos|-22.87281|-43.41350
    Mangueira|-22.90437|-43.23651
    Manguinhos|-22.88066|-43.24441
    Maracanã|-22.91331|-43.22878
    Marechal Hermes|-22.85947|-43.37065
    Maria da Graça|-22.88287|-43.26357
    Maré|-22.85968|-43.24244
    Moneró|-22.79657|-43.19777
    Méier|-22.90286|-43.28268
    Olaria|-22.84749|-43.27003
    Osvaldo Cruz|-22.87199|-43.35076
    Paciência|-22.89332|-43.63799
    Padre Miguel|-22.87945|-43.44951
    Paquetá|-22.76423|-43.11125
    Parada de Lucas|-22.81588|-43.30084
    Parque Anchieta|-22.83625|-43.41534
    Parque Colúmbia|-22.81426|-43.34209
    Pavuna|-22.81264|-43.36009
    Pechincha|-22.92993|-43.35417
    Pedra de Guaratiba|-22.99821|-43.63794
    Penha Circular|-22.83159|-43.28605
    Penha|-22.83794|-43.27608
    Piedade|-22.89375|-43.31239
    Pilares|-22.87895|-43.29586
    Pitangueiras|-22.81711|-43.18020
    Portuguesa|-22.79998|-43.20735
    Praia da Bandeira|-22.81053|-43.17941
    Praça Seca|-22.89969|-43.35238
    Praça da Bandeira|-22.91117|-43.21337
    Quintino Bocaiúva|-22.89496|-43.32453
    Ramos|-22.85201|-43.25630
    Realengo|-22.88093|-43.43378
    Recreio dos Bandeirantes|-23.01515|-43.48100
    Riachuelo|-22.90277|-43.25537
    Ribeira|-22.82343|-43.16922
    Ricardo de Albuquerque|-22.83737|-43.39698
    Rio Comprido|-22.92847|-43.20903
    Rocha Miranda|-22.84998|-43.34665
    Rocha|-22.89961|-43.24898
    Rocinha|-22.98882|-43.24882
    Sampaio|-22.90285|-43.26065
    Santa Cruz|-22.91628|-43.70601
    Santa Teresa|-22.93283|-43.19968
    Santo Cristo|-22.90119|-43.20387
    Santíssimo|-22.87431|-43.52050
    Saúde|-22.89700|-43.18448
    Senador Camará|-22.89705|-43.48977
    Senador Vasconcelos|-22.89435|-43.53011
    Sepetiba|-22.96810|-43.69357
    São Conrado|-22.99203|-43.26857
    São Cristóvão|-22.90078|-43.22233
    São Francisco Xavier|-22.90417|-43.24339
    Tanque|-22.91334|-43.35888
    Taquara|-22.92178|-43.38533
    Tauá|-22.79763|-43.18692
    Tijuca|-22.93311|-43.23877
    Todos os Santos|-22.89480|-43.28493
    Tomás Coelho|-22.86705|-43.30606
    Turiaçú|-22.86171|-43.34242
    Urca|-22.95048|-43.16205
    Vargem Grande|-22.97157|-43.49176
    Vargem Pequena|-22.98242|-43.45851
    Vasco da Gama|-22.89187|-43.22654
    Vaz Lobo|-22.85852|-43.32846
    Vicente de Carvalho|-22.85722|-43.31592
    Vidigal|-22.99475|-43.23998
    Vigário Geral|-22.80911|-43.31026
    Vila Isabel|-22.91559|-43.24774
    Vila Kennedy|-22.85671|-43.48799
    Vila Kosmos|-22.85406|-43.30366
    Vila Militar|-22.86164|-43.40329
    Vila Valqueire|-22.88799|-43.36720
    Vila da Penha|-22.84344|-43.31013
    Vista Alegre|-22.83026|-43.31512
    Zumbi|-22.82111|-43.17601
    Água Santa|-22.91108|-43.31149
    """
}

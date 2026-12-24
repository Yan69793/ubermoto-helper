import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Telas transcritas dos prints REAIS de 18/12/2026. Ruas e números de pedido são inventados, bairros mantidos.
/// Não é saída do Vision: a forma como ele lê "~" e "***" ainda não foi vista.
final class LalamoveParserTests: XCTestCase {

    static let detail = ["08:18", "89", "Colete agora", "Aprox. ~3 km de você", "Agrupado", "6.7 km",
                         "Botafogo", "R. Exemplo Alfa, *** , Botafogo, Rio de", "Janeiro , RJ, *****,***, Brasil",
                         "Centro", "Rua Exemplo Beta, *** - Centro, Rio de Janeiro -", "RJ, Brasil",
                         "Endereço completo fornecido após a partida", "LalaGo", "R$11,74", "Recebido via crédito",
                         "Este pedido parece suspeito?", "Reportar pedido", "Deslize para aceitar o pedido"]

    /// Segunda forma real, 18/12/2026 às 11:11: metros, valor com acréscimo e botão "Começar agora".
    static let startNow = ["11:11", "64", "Colete agora", "Aprox. ~4.7 km de você", "Normal", "900 m",
                           "Leblon", "Loja Exemplo Do Leblon, Rio De", "Janeiro, Brasil",
                           "Leblon", "Rua Exemplo Gama, *** , Leblon, Rio de", "Janeiro , RJ, *****,***, Brasil",
                           "Endereço completo fornecido após a partida", "LalaGo", "MOTO COM BAU OU BAG", "R$7,00 + 6,00",
                           "Recebido via crédito", "Este pedido parece suspeito?", "8s", "Vamos começar!",
                           "Seja o primeiro a começar", "Começar agora"]

    static let tabs = ["Fazer pedidos", "Registros", "Carteira", "Missão", "Meu perfil"]

    static let list = ["08:18", "89", "Entregando", "Início", "Em rota", "Acima de 50 km", "Outro", "Coleta em 10 km",
                       "(~3 km) Colete agora", "Agrupado", "Botafogo", "Centro", "LalaGo", "R$11,74",
                       "(~10 km) Colete agora", "Normal", "Centro", "Santa Teresa", "LalaGo", "Coletar pedidos:…",
                       "R$10,73"] + tabs

    static let orders = ["08:18", "Em andam…", "Concluído", "Cancelado",
                         "Em andamento", "1.6 km", "# 1000000000000000001", "Jardim Botânico", "Jardim Botânico", "R$10,80",
                         "Em andamento", "3.5 km", "# 1000000000000000002", "Copacabana", "Ipanema", "R$10,32"] + tabs

    static let pickupMap = ["07:47", "86", "Local de retirada", "Av. Exemplo Gama, **** - Lagoa,",
                            "Rio de Janeiro - RJ, *****-***, Brasil", "7 min de distância", "Parque Exemplo", "Google"]

    private func rejection(_ lines: [String]) -> String? {
        var reason: String?
        XCTAssertNil(OfferParser.parse(lines: lines, rejection: &reason))
        return reason
    }

    func testDetail() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.detail))
        XCTAssertTrue(offer.isLalamove)
        XCTAssertEqual(offer.fare, 11.74, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 3, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 6.7, accuracy: 0.001)
        XCTAssertNil(offer.pickupMin)
        XCTAssertNil(offer.tripMin)
        XCTAssertEqual(offer.pickupAddress, "R. Exemplo Alfa, Botafogo, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(offer.destinationAddress, "Rua Exemplo Beta, Centro, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(RideTiming.bairro(in: offer.destinationAddress), "Centro")
        XCTAssertTrue(WazeLink.matchesStreetOnly(offer.destinationAddress ?? "", street: "Rua Exemplo Beta", city: "Rio de Janeiro"))
    }

    func testStartNowDetail() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.startNow))
        XCTAssertTrue(offer.isLalamove)
        XCTAssertEqual(offer.fare, 13, accuracy: 0.001)
        XCTAssertEqual(offer.pickupKm, 4.7, accuracy: 0.001)
        XCTAssertEqual(offer.tripKm, 0.9, accuracy: 0.001)
        XCTAssertEqual(offer.pickupAddress, "Loja Exemplo Do Leblon, Rio De Janeiro, Brasil")
        XCTAssertEqual(offer.destinationAddress, "Rua Exemplo Gama, Leblon, Rio de Janeiro, RJ, Brasil")
        let gone = Self.startNow.filter { !["Vamos começar!", "Começar agora"].contains($0) }
        XCTAssertEqual(rejection(gone), "pedido da Lalamove sem o botão de aceite")
        // O título "Vamos começar!" não é o botão: sem "Começar agora" a tela está em transição.
        XCTAssertEqual(rejection(Self.startNow.filter { $0 != "Começar agora" }), "pedido da Lalamove sem o botão de aceite")
        XCTAssertNotNil(OfferParser.parse(lines: Self.startNow.filter { $0 != "Vamos começar!" }))
    }

    /// Acréscimo soma, em uma ou duas linhas. Mal lido, derruba a leitura: o total sairia menor.
    func testExtraIsAddedOrTheReadingIsDropped() throws {
        func with(_ value: [String]) -> [String] { Self.startNow.flatMap { $0 == "R$7,00 + 6,00" ? value : [$0] } }
        for value in [["R$7,00 + R$6,00"], ["R$7,00 +R$6,00"], ["R$7,00", "+ 6,00"], ["R$7,00", "+ R$6,00"],
                      ["R$ 7,00+6,00"], ["R$5,00 + 6,00 + 2,00"]] {
            XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: with(value))).fare, 13, accuracy: 0.001, "\(value)")
        }
        for value in [["R$7,00 +"], ["R$7,00 + 6"], ["R$7,00 4 6,00"], ["R$7,00", "+ 6"], ["R$7,00 + 600"],
                      ["+ 6,00", "R$7,00"], ["R$7,00", "6,00"], ["R$7,00", "t 6,00"],
                      ["R$7,00", "Recebido via crédito", "+ 6,00"],
                      ["R$7,00", "6,00."], ["R$7,00", "6,00,"], ["R$7,00", "6,OO"], ["R$7,00", "O,OO"],
                      ["R$7,00", "6,00s"], ["R$7,00", "6,00 •"], ["R$7,00", "t 6,00."], ["R$7,00", "6,00)"],
                      ["R$7,00", "6 00"], ["R$7,00", "6,0"], ["R$7,00", "600"],
                      ["R$7,00 O,OO"], ["R$7,00 t O,OO"],
                      ["Taxa R$ 5,00"], ["Gorjeta R$ 5,00"], ["Est. de R$2,50/km"], ["Ganhos hoje R$ 50,00"],
                      ["Saldo R$ 50,00"], ["Promoção R$ 5,00"], ["Bônus R$ 5,00"]] {
            XCTAssertEqual(rejection(with(value)), "pedido da Lalamove sem valor único", "\(value)")
        }
    }

    /// "6.7 km" sem o "k" não vira sete metros. Escala de mapa em metros não derruba o km da entrega.
    func testMetersNeedThreeDigits() {
        for bad in ["6.7 m", "67 m", "9 m", "0900 m", "900 M"] {
            XCTAssertEqual(rejection(Self.startNow.map { $0 == "900 m" ? bad : $0 }), "pedido da Lalamove sem o km da entrega", bad)
        }
        XCTAssertNotNil(rejection(Self.startNow.map { $0.replacingOccurrences(of: "~4.7 km", with: "~4.7 m") }))
        XCTAssertEqual(try? XCTUnwrap(OfferParser.parse(lines: Self.detail + ["200 m"])).tripKm, 6.7)
    }

    func testListWithExtraAndNote() {
        let list = ["Coleta em 10 km", "(~4.7 km) Colete agora", "Normal", "Leblon", "Leblon", "LalaGo", "MOTO COM BAU OU BAG",
                    "R$7,00 + 6,00", "(~5.6 km) Colete agora", "Normal", "Ipanema", "Laranjeiras", "LalaGo", "R$15,75"] + Self.tabs
        XCTAssertEqual(LalamoveParser.read(list), .list([
            .init(pickupKm: 4.7, fare: 13, pickupBairro: "Leblon", destinationBairro: "Leblon"),
            .init(pickupKm: 5.6, fare: 15.75, pickupBairro: "Ipanema", destinationBairro: "Laranjeiras"),
        ]))
        let broken = ["(~4.7 km) Colete agora", "Normal", "Leblon", "Leblon", "LalaGo", "R$7,00", "6,00."] + Self.tabs
        XCTAssertEqual(LalamoveParser.read(broken), .list([]))
        let fee = ["(~4.7 km) Colete agora", "Normal", "Leblon", "Leblon", "LalaGo", "Taxa R$ 5,00"] + Self.tabs
        XCTAssertEqual(LalamoveParser.read(fee), .list([]))
    }

    func testDetailMath() throws {
        let a = OfferCalculator.analyze(try XCTUnwrap(OfferParser.parse(lines: Self.detail)), settings: CostSettings())
        XCTAssertEqual(a.pickupCost, 1.20, accuracy: 0.001)
        XCTAssertEqual(a.totalCost, 3.88, accuracy: 0.001)
        XCTAssertEqual(a.profit, 7.86, accuracy: 0.001)
        XCTAssertEqual(a.revenuePerKm, 1.2103, accuracy: 0.001)
        XCTAssertNil(a.grossPerHour, "a tela não mostra tempo")
        XCTAssertEqual(a.verdict, .green)
    }

    /// O mesmo pedido relido com a moto mais perto não é outro pedido.
    func testSignatureIgnoresPickup() throws {
        let near = Self.detail.map { $0.replacingOccurrences(of: "~3 km", with: "~2 km") }
        XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: Self.detail)).signature,
                       try XCTUnwrap(OfferParser.parse(lines: near)).signature)
    }

    /// Leitura incompleta ou ambígua não vira oferta.
    func testDoubtfulDetailIsRejected() {
        func without(_ text: String) -> [String] { Self.detail.filter { $0 != text } }
        XCTAssertEqual(rejection(without("Deslize para aceitar o pedido")), "pedido da Lalamove sem o botão de aceite")
        XCTAssertEqual(rejection(without("6.7 km")), "pedido da Lalamove sem o km da entrega")
        XCTAssertEqual(rejection(without("R$11,74")), "pedido da Lalamove sem valor único")
        XCTAssertEqual(rejection(Self.detail + ["R$5,00"]), "pedido da Lalamove sem valor único")
        // Agrupado com três paradas: a primeira é a coleta e a última o destino.
        var three = Self.detail
        three.insert(contentsOf: ["Lapa", "Rua Exemplo Delta, *** - Lapa, Rio de Janeiro - RJ, Brasil"],
                     at: three.firstIndex(of: "Centro")!)
        let grouped = try? XCTUnwrap(OfferParser.parse(lines: three))
        XCTAssertEqual(grouped?.pickupAddress, "R. Exemplo Alfa, Botafogo, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(grouped?.destinationAddress, "Rua Exemplo Beta, Centro, Rio de Janeiro, RJ, Brasil")
        XCTAssertEqual(grouped?.tripKm ?? 0, 6.7, accuracy: 0.001)
    }

    /// Algarismo lido como letra não pode encolher a distância: 16,7 km viraria 6,7 e a corrida ficaria verde.
    func testMisreadDigitIsNotSkipped() {
        for bad in ["l6.7 km", "|6.7 km", "!6.7 km", "]6.7 km", "/6.7 km", "l.6 km", "O.8 km", "1 6.7 km", ".7 km", "6.l km"] {
            XCTAssertEqual(rejection(Self.detail.map { $0 == "6.7 km" ? bad : $0 }), "pedido da Lalamove sem o km da entrega", bad)
        }
        for bad in ["Aprox. ~l0 km de você", "Aprox. ~|0 km de você", "Aprox. |3 km de você", "Aprox. ~1O km de você", "Aprox. .5 km de você"] {
            XCTAssertNotNil(rejection(Self.detail.map { $0 == "Aprox. ~3 km de você" ? bad : $0 }), bad)
        }
        for bad in ["R$1174", "R$11 74", "R$11,7"] {
            XCTAssertEqual(rejection(Self.detail.map { $0 == "R$11,74" ? bad : $0 }), "pedido da Lalamove sem valor único", bad)
        }
        let header = Self.list.map { $0 == "(~10 km) Colete agora" ? "(~l0 km) Colete agora" : $0 }
        XCTAssertEqual(LalamoveParser.read(header), .list([]), "cabeçalho mal lido derruba os dois cartões, não mistura")
    }

    /// Endereço mal separado fica sem endereço, e a conta continua.
    func testBrokenAddressStaysNil() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: Self.detail.filter { $0 != "RJ, Brasil" }))
        XCTAssertNil(offer.destinationAddress)
        XCTAssertNil(offer.pickupAddress)
        XCTAssertEqual(offer.tripKm, 6.7, accuracy: 0.001)
    }

    /// Texto do OCR do iPhone em 18/12/2026, com o recado do cliente trocado: a bolinha vem junto do bairro, e
    /// "Prioridade" é o tipo do pedido, não a coleta.
    func testRealPriorityListReadsTheRightBairros() {
        let lines = ["Entregando", "Início Em rota Acima de 50 km Outro", "Coleta em 10 km X", "(~4.9 km) Colete agora",
                     "Prioridade", "• Cosme Velho", "Centro", "LalaGo", "• RECADO DO CLIENTE", "$ R$20,64",
                     "(~5.1 km) Colete agora", "Normal", "O Copacabana", "Leblon", "LalaGo", "R$9,80",
                     "Fazer pedidos Registros Carteira Missão Meu perfil"]
        XCTAssertEqual(LalamoveParser.read(lines), .list([
            .init(pickupKm: 4.9, fare: 20.64, pickupBairro: "Cosme Velho", destinationBairro: "Centro"),
            .init(pickupKm: 5.1, fare: 9.80, pickupBairro: "Copacabana", destinationBairro: "Leblon")]))
    }

    /// Ícone ao lado do valor lido como "1" ou "①" (tela de 22/12/2026). Outro algarismo solto continua derrubando.
    func testIconBesideTheFareDoesNotDropTheOrder() throws {
        let at = try XCTUnwrap(Self.detail.firstIndex(of: "R$11,74"))
        let clean = LalamoveParser.read(Self.detail)
        for icon in ["1", "①"] {
            for position in [at, at + 1] {
                var lines = Self.detail
                lines.insert(icon, at: position)
                XCTAssertEqual(LalamoveParser.read(lines), clean, "\(icon) em \(position)")
            }
        }
        for broken in ["6", "11", "6 00"] {
            var lines = Self.detail
            lines.insert(broken, at: at + 1)
            XCTAssertEqual(LalamoveParser.read(lines), .other("pedido da Lalamove sem valor único"), broken)
        }
    }

    func testLongestDeliveryThatStillPaysTheGoal() {
        func card(_ fare: Double, _ km: Double) -> LalamoveParser.Card {
            .init(pickupKm: km, fare: fare, pickupBairro: nil, destinationBairro: nil)
        }
        XCTAssertEqual(card(16.16, 3.3).maxTripKm(goalPerKm: 1.6), 6.8, accuracy: 0.001)
        XCTAssertLessThan(card(7.35, 5.3).maxTripKm(goalPerKm: 1.6), 0)

        var settings = CostSettings(costPerKm: 0.44, minRevenuePerKm: 1.6)
        XCTAssertEqual(card(16.10, 3.3).hint(settings: settings), .upTo(6.7), "6,76 não pode virar 6,8")
        XCTAssertEqual(card(16.16, 3.3).hint(settings: settings), .upTo(6.8))
        XCTAssertEqual(card(7.35, 5.3).hint(settings: settings), .tooFar)
        // A lista não pode dizer "não vale" para o que, aberto, sairia "No limite".
        XCTAssertEqual(card(7.35, 4.3).hint(settings: settings), .borderline)
        let opened = OfferCalculator.analyze(ParsedOffer(fare: 7.35, pickupKm: 4.3, tripKm: 0.9), settings: settings)
        XCTAssertEqual(opened.verdict, .yellow)
        settings.limits.maxPickupKm = 3
        XCTAssertEqual(card(16.16, 3.3).hint(settings: settings), .overLimit)
        settings.limits = DriverLimits(minFare: 20)
        XCTAssertEqual(card(16.16, 3.3).hint(settings: settings), .overLimit)

        // Mínimo por km: o que sairia vermelho aberto não pode aparecer como "No limite" na lista.
        settings.limits = DriverLimits()
        XCTAssertEqual(card(7.35, 4.5).hint(settings: settings), .borderline)
        settings.limits.minPerKm = 1.5
        XCTAssertEqual(card(7.35, 4.5).hint(settings: settings), .tooFar)
        XCTAssertEqual(card(7.35, 5.3).hint(settings: settings), .overLimit, "nem a coleta sozinha paga")
        XCTAssertEqual(card(16.16, 3.3).hint(settings: settings), .upTo(6.8), "a meta de 1,60 continua mandando no VALE")
        settings.limits.minPerKm = 2
        XCTAssertEqual(card(16.16, 3.3).hint(settings: settings), .upTo(4.7), "mínimo acima da meta")
    }

    func testIconOnlyCountsBesideTheFare() throws {
        let list = ["(~4.5 km) Colete agora", "Normal", "Leblon", "Copacabana", "LalaGo", "1", "R$12,27"] + Self.tabs
        XCTAssertEqual(LalamoveParser.read(list), .list([
            .init(pickupKm: 4.5, fare: 12.27, pickupBairro: "Leblon", destinationBairro: "Copacabana")]))
        var lines = Self.detail
        lines.insert("①", at: try XCTUnwrap(lines.firstIndex(of: "Centro")) + 1)
        XCTAssertEqual(LalamoveParser.read(lines), .other("pedido da Lalamove sem valor único"))
    }

    func testList() {
        XCTAssertEqual(LalamoveParser.read(Self.list), .list([
            .init(pickupKm: 3, fare: 11.74, pickupBairro: "Botafogo", destinationBairro: "Centro"),
            .init(pickupKm: 10, fare: 10.73, pickupBairro: "Centro", destinationBairro: "Santa Teresa"),
        ]))
        XCTAssertEqual(rejection(Self.list), "lista da Lalamove")
    }

    /// Cabeçalho quebrado em duas linhas, "=" no lugar do til e "Lala Go" com espaço continuam sendo a lista.
    func testBrokenHeaderAndSpacedService() {
        let broken = ["(~3 km)", "Colete agora", "Agrupado", "Botafogo", "Centro", "Lala Go", "R$11,74",
                      "(~10 km)", "Colete agora", "Normal", "Centro", "Santa Teresa", "LalaGo", "R$10,73"] + Self.tabs
        let expected: LalamoveParser.Screen = .list([
            .init(pickupKm: 3, fare: 11.74, pickupBairro: "Botafogo", destinationBairro: "Centro"),
            .init(pickupKm: 10, fare: 10.73, pickupBairro: "Centro", destinationBairro: "Santa Teresa"),
        ])
        XCTAssertEqual(LalamoveParser.read(broken), expected)
        let equal = Self.list.map { $0.replacingOccurrences(of: "(~3 km)", with: "(=3 km)") }
        XCTAssertEqual(LalamoveParser.read(equal), expected)
    }

    /// Agrupado com três paradas na lista: o primeiro bairro é a coleta e o último o destino.
    func testGroupedCardWithThreeStops() {
        let grouped = ["(~3 km) Colete agora", "Agrupado", "Botafogo", "Lapa", "Centro", "LalaGo", "R$11,74"] + Self.tabs
        XCTAssertEqual(LalamoveParser.read(grouped), .list([
            .init(pickupKm: 3, fare: 11.74, pickupBairro: "Botafogo", destinationBairro: "Centro"),
        ]))
    }

    /// Cartão cortado na borda, ou com cabeçalho não lido, não empresta valor nem distância a outro.
    func testCutCardsAreDropped() {
        let top = Array(Self.list.drop { $0 != "Botafogo" })              // sem o cabeçalho do primeiro
        XCTAssertEqual(LalamoveParser.read(top), .list([
            .init(pickupKm: 10, fare: 10.73, pickupBairro: "Centro", destinationBairro: "Santa Teresa")]))
        let bottom = Self.list.filter { $0 != "R$10,73" }
        XCTAssertEqual(LalamoveParser.read(bottom), .list([
            .init(pickupKm: 3, fare: 11.74, pickupBairro: "Botafogo", destinationBairro: "Centro")]))
        // Valor do primeiro ilegível e cabeçalho do segundo de outro tipo: não sobra um cartão com dados dos dois.
        let mixed = Self.list.map { $0 == "R$11,74" ? "R511,74" : $0 == "(~10 km) Colete agora" ? "Coleta hoje 15:00" : $0 }
        XCTAssertEqual(LalamoveParser.read(mixed), .list([]))
        // Serviço de nome não visto no segundo: o valor dele não pode ir para o primeiro.
        var other = Array(Self.list[...Self.list.firstIndex(of: "LalaGo")!])
        other += ["R511,74", "Normal", "Lapa", "Flamengo", "Serviço Exemplo", "R$30,00"]
        XCTAssertEqual(LalamoveParser.read(other), .list([]))
        let merged = Self.list.filter { $0 != "(~10 km) Colete agora" }   // dois valores sob um cabeçalho
        XCTAssertEqual(LalamoveParser.read(merged), .list([]))
    }

    /// Três pedidos na tela davam uma oferta falsa pelas regras da Uber: valor do primeiro, km dos outros dois.
    func testThreeCardsAreNotAnOffer() {
        let third = ["(~5 km) Colete agora", "Normal", "Lapa", "Flamengo", "LalaGo", "R$12,00"]
        XCTAssertEqual(rejection(Self.list + third), "lista da Lalamove")
        let third2 = ["Em andamento", "2.2 km", "# 1000000000000000003", "Lapa", "Centro", "R$9,00"]
        XCTAssertEqual(rejection(Self.orders + third2), "tela da Lalamove sem oferta")
    }

    /// Abas, "#" e tipo de coleta não lidos: a tela ainda é da Lalamove e não sobra para a regra da Uber.
    func testScreensWithoutTabsStillBelongToLalamove() {
        let scheduled = (Self.list + ["(~5 km) Colete agora", "LalaGo", "R$12,00"])
            .map { $0.replacingOccurrences(of: "Colete agora", with: "Coleta hoje 15:00") }
            .filter { !Self.tabs.contains($0) }
        XCTAssertEqual(rejection(scheduled), "tela da Lalamove sem oferta")
        let orders = (Self.orders + ["Em andamento", "2.2 km", "Lapa", "Centro", "R$9,00"])
            .filter { !Self.tabs.contains($0) && !$0.hasPrefix("#") }
        XCTAssertEqual(rejection(orders), "tela da Lalamove sem oferta")
    }

    /// Aviso da Lalamove, ou um número de pedido, por cima do cartão da Uber ou da 99 não cala nem troca a oferta.
    func testBannerOverOtherPlatformsChangesNothing() {
        for card in [OfferParserTests.realUberMotoCard, OfferParserTests.realNinetyNineFoodCard] {
            let clean = OfferParser.parse(lines: card)
            XCTAssertNotNil(clean)
            for banner in ["Pedido #123456789012", "(~3 km) Colete agora", "LalaGo", "Em andamento"] {
                XCTAssertEqual(OfferParser.parse(lines: [banner] + card), clean, banner)
            }
        }
    }

    /// O contrário: aviso da Uber no alto não devolve a tela da Lalamove à regra da Uber, que criaria oferta falsa.
    func testOtherPlatformBannerOverLalamove() throws {
        let third = ["(~5 km) Colete agora", "Normal", "Lapa", "Flamengo", "LalaGo", "R$12,00"]
        for banner in ["Viagem encontrada", "Tenho interesse", "Aceitar pedido"] {
            XCTAssertEqual(rejection([banner] + Self.list + third), "lista da Lalamove", banner)
            XCTAssertEqual(rejection([banner] + Self.orders), "tela da Lalamove sem oferta", banner)
        }
        // Botão quebrado em duas linhas, com aviso de banco por cima.
        for button in [["Deslize para", "aceitar o pedido"], ["Deslize para", "aceitar o", "pedido"]] {
            let split: [String] = ["Pix recebido", "R$ 50,00"] + Array(Self.detail.dropLast()) + button
            XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: split)).fare, 11.74, accuracy: 0.001)
        }
        // Botão de deslizar numa oferta da Uber não a transforma em tela da Lalamove.
        let slide = OfferParserTests.realUberMotoCard.map { $0 == "Tenho interesse" ? "Deslize para aceitar" : $0 }
        XCTAssertEqual(try XCTUnwrap(OfferParser.parse(lines: slide)).fare, 7.02, accuracy: 0.001)
    }

    func testDoorIsLookedUpAfterTheStreetName() {
        for address in ["Rua 13, Centro, Rio de Janeiro", "Rua C 12, Centro", "Rua 24 de Teste, Centro", "Rua Teste"] {
            XCTAssertFalse(LalamoveParser.hasDoor(address), address)
        }
        XCTAssertTrue(LalamoveParser.hasDoor("Rua 13, 10, Centro, Rio de Janeiro"))
    }

    func testStreetNamedWithNumberIsStillUnnumbered() {
        let address = LalamoveParser.unmasked("Rua 24 de Teste, *** - Centro, Rio de Janeiro - RJ, Brasil")
        XCTAssertFalse(WazeLink.hasHouseNumber(address))
        XCTAssertTrue(WazeLink.matchesUnnumbered(address, street: "Rua 24 de Teste", city: "Rio de Janeiro"))
        XCTAssertFalse(WazeLink.matchesStreetOnly(address, street: "Rua 24 de Teste", city: "Rio de Janeiro"), "regra da Uber intacta")
        XCTAssertFalse(WazeLink.matchesUnnumbered("Rua Teste, 10, Centro, Rio de Janeiro", street: "Rua Teste", city: "Rio de Janeiro"))
    }

    func testOtherScreensAreNotOffers() {
        XCTAssertEqual(rejection(Self.orders), "tela da Lalamove sem oferta")
        XCTAssertNotNil(rejection(Self.pickupMap))
    }

    /// Uber, 99 e os painéis do Uber continuam fora deste parser.
    func testOtherPlatformsAreUntouched() throws {
        for lines in [OfferParserTests.realUberMotoCard, OfferParserTests.realNinetyNineFoodCard,
                      NavigationParserTests.pickupPanel, NavigationParserTests.tripPanel, NavigationParserTests.accepted] {
            XCTAssertNil(LalamoveParser.read(lines))
        }
        XCTAssertFalse(try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard)).isLalamove)
    }
}

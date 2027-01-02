# UberMoto Helper

App iOS 27+ que lê a oferta do Uber Driver, da 99 ou da Lalamove pela tela, calcula o custo de ir até o passageiro e avisa por notificação se a corrida vale a pena para a NMAX. Toda oferta chega como VALE, NO LIMITE ou NÃO VALE. Entre as ofertas, só VALE toca som. O app não aceita nem recusa corrida.

Captura, OCR e histórico são locais. Com o alerta de área de risco ligado, o app envia à Apple o texto do endereço de destino para geocodificação. Se “Conferir também o trajeto” estiver ligado, o app envia também o texto do endereço de busca para geocodificação e as coordenadas dos dois pontos para obter rotas de carro. Você pode desligar essas opções em Ajustes, mas uma consulta já iniciada pode continuar. O app guarda também os horários em que a leitura esteve ligada, sem lugar, por 180 dias. Eles só saem na cópia do histórico, gerada por toque.

## Rodar

1. Mac com Xcode e SDK do iOS 27. `brew install xcodegen`, depois `xcodegen generate` nesta pasta.
2. Abrir `UberMotoHelper.xcodeproj`, escolher o Team em Signing & Capabilities, conectar o iPhone e rodar.
3. No app, tocar em **Iniciar monitoramento**, aceitar notificações e compartilhar a tela no seletor do sistema.
4. Abrir o Uber Driver. Quando aparecer oferta, chega a notificação com a palavra, o motivo e os números principais. O cartão no Monitor traz a conta completa.

Sem XcodeGen: criar projeto App (SwiftUI, SwiftData) chamado UberMotoHelper, apagar os arquivos gerados, arrastar `UberMotoHelper/` e `UberMotoHelperTests/`, e copiar do `project.yml` as chaves de Info.plist (`UIBackgroundModes = screen-capture`, `NSScreenCaptureUsageDescription`).

## Validar sem sair de casa

Aba Monitor → "Testar com texto da oferta". Os resultados abaixo valem para os ajustes de fábrica (custo 0,40/km, metas de R$ 1,50/km e R$ 25/h, tarifa mínima R$ 10, mínimo R$ 1,50/km).

Oferta que não vale, no formato real do cartão Uber Moto (print de 07/12/2026):

```
R$ 7,02
Est. de R$1,63/km
4 min • 1.1 km
9 minutos • 3.2 km
```

Esperado: custo até o passageiro R$ 0,44, R$ 1,63/km total (igual ao da Uber), lucro R$ 5,30, R$ 32,40/h, "Não compensa" no cartão (NÃO VALE no aviso). As metas passam, mas a tarifa está abaixo do mínimo de R$ 10.

Oferta que vale (exemplo montado):

```
R$ 17,39
Est. de R$1,63/km
11 min • 4.7 km
12 minutos • 6.0 km
```

Esperado: custo até o passageiro R$ 1,88, R$ 1,63/km total, lucro R$ 13,11, R$ 45,37/h, "Vale a pena" no cartão (VALE no aviso).

O "Est. de R$/km" da Uber já inclui o trecho até o passageiro. O app usa esse número para conferir o OCR. A faixa aceita sai da precisão da tela (km com uma casa, R$/km com duas), não de um percentual fixo. Fora dela a leitura é descartada e o motivo aparece em "Último texto lido".

## Cálculo

| Métrica | Fórmula |
|---|---|
| Custo até o passageiro | km_pickup × custo_km |
| R$/km total | tarifa ÷ (km_pickup + km_viagem) |
| Lucro estimado | tarifa − (km_total × custo_km) |
| R$/hora | tarifa ÷ ((min_pickup + min_viagem) / 60) |
| Cor pelas metas | vermelho se lucro ≤ 0 ou alguma meta < 80%; verde se todas ≥ 100%; amarelo no meio |

Depois das metas entram os limites do motorista, em Ajustes. Eles não mudam a conta, só a cor, e o motivo aparece escrito.

| Limite | Efeito | De fábrica |
|---|---|---|
| Tarifa mínima | NÃO VALE | R$ 10 |
| Mínimo por km, busca mais viagem | NÃO VALE | R$ 1,50 |
| Busca máxima, em km ou em minutos | NÃO VALE | desligado |
| Nota mínima do passageiro | no máximo NO LIMITE | desligado |
| Bairros a evitar | no máximo NO LIMITE | lista vazia |

O mínimo por km usa o R$/km que a Uber mostra, quando lido. O que não foi lido não conta contra a oferta.

Com a meta de R$/km 5% ou mais abaixo do mínimo por km, quem decide na oferta é o mínimo. A meta fica só para a cor "com a volta" para casa.

## Quando o app não avisa de propósito

- Aviso de outro app por cima do cartão ("Pix de R$ 50,00"): com dois valores na tela, o app só aceita a tarifa que o R$/km da Uber confirma. Sem essa prova ele não avisa naquele quadro e tenta de novo no seguinte.
- A mesma oferta parada na tela fica calada por 60 s. Se ela sai da tela e volta, avisa de novo, com pelo menos 10 s entre os avisos.

## Abas

- **Monitor**: liga a captura, mostra a última oferta, as corridas guardadas com mapa e o diagnóstico.
- **Meu turno**: turnos com odômetro opcional, meta diária e ritmo do mês, calculados só com viagens importadas.
  Em **Aprendizado** o app separa as horas na rua do tempo online em casa e testa, sem mostrar na oferta, uma segunda régua. Ele só propõe a troca se o ganho aparecer em dias novos, e nunca muda nada sozinho.
- **Histórico**: importa prints do Histórico de ganhos ou de Detalhes da viagem do Uber Driver. Você confere o que foi lido antes de salvar. Exporta cópia completa.
- **Ajustes**: custo da moto, metas, limites, avisos, áreas mapeadas, privacidade, saúde da captura e o commit instalado.

## Marcar o turno pelo relógio

No app Atalhos do iPhone, crie um atalho com a ação "Iniciar turno" do UberMoto Helper e outro com "Encerrar turno", e ligue "Mostrar no Apple Watch" nos dois. O app não tem versão de relógio: o atalho depende do iPhone por perto. Encerrar por ali não desliga a captura.

## Limites conhecidos

- Bloquear ou apagar a tela derruba a captura, por regra do iOS. O Monitor mostra a hora em que isso aconteceu. Para religar é preciso escolher a tela de novo no seletor, com a moto parada.
- O simulador não tem ScreenCaptureKit. Os testes do CI cobrem a regra que evita a subida dupla da captura, não a captura em si, que só se prova no iPhone.
- O `.ipa` do CI sai sem assinatura. Com conta Apple gratuita, a assinatura do sideload vale 7 dias.

# UberMoto Helper

App iOS 27+ que lê o cartão de oferta do Uber Driver ou da 99 pela tela, calcula o custo de ir até o passageiro e avisa por notificação se a corrida vale a pena para a NMAX.

Captura, OCR e histórico são locais. Com o alerta de área de risco ligado, o app envia à Apple o texto do endereço de destino para geocodificação. Se “Conferir também o trajeto” estiver ligado, o app envia também o texto do endereço de busca para geocodificação e as coordenadas dos dois pontos para obter rotas de carro. Você pode desligar essas opções em Ajustes, mas uma consulta já iniciada pode continuar. O app guarda também os horários em que a leitura esteve ligada, sem lugar, por 180 dias. Eles só saem na cópia do histórico, gerada por toque.

## Rodar

1. Mac com Xcode e SDK do iOS 27. `brew install xcodegen`, depois `xcodegen generate` nesta pasta.
2. Abrir `UberMotoHelper.xcodeproj`, escolher o Team em Signing & Capabilities, conectar o iPhone e rodar.
3. No app, tocar em **Iniciar monitoramento**, aceitar notificações e compartilhar a tela no seletor do sistema.
4. Abrir o Uber Driver. Quando aparecer oferta, chega a notificação com cor, custo até o passageiro, R$/km total e lucro.

Sem XcodeGen: criar projeto App (SwiftUI, SwiftData) chamado UberMotoHelper, apagar os arquivos gerados, arrastar `UberMotoHelper/` e `UberMotoHelperTests/`, e copiar do `project.yml` as chaves de Info.plist (`UIBackgroundModes = screen-capture`, `NSScreenCaptureUsageDescription`).

## Validar sem sair de casa

Aba Monitor → "Testar com texto da oferta", colar por exemplo:

```
R$ 7,02
Est. de R$1,63/km
4 min • 1.1 km
9 minutos • 3.2 km
```

Formato real do cartão Uber Moto (print de 07/12/2026). Resultado esperado com custo 0,40/km: custo até o passageiro R$ 0,44, R$ 1,63/km total (igual ao da Uber), lucro R$ 5,30, R$ 32,40/h, verde.

O "Est. de R$/km" da Uber já inclui o trecho até o passageiro. O app usa esse número para conferir o OCR. A faixa aceita sai da precisão da tela (km com uma casa, R$/km com duas), não de um percentual fixo. Fora dela a leitura é descartada e o motivo aparece em "Último texto lido".

## Cálculo

| Métrica | Fórmula |
|---|---|
| Custo até o passageiro | km_pickup × custo_km |
| R$/km total | tarifa ÷ (km_pickup + km_viagem) |
| Lucro estimado | tarifa − (km_total × custo_km) |
| R$/hora | tarifa ÷ ((min_pickup + min_viagem) / 60) |
| Cor | vermelho se lucro ≤ 0 ou alguma meta < 80%; verde se todas ≥ 100%; amarelo no meio |

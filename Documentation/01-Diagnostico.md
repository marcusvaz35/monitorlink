# MonitorLink: diagnóstico técnico (Etapa 1)

Data: 28/12/2026. **Medido** = verificado neste MacBook. **Fonte** = lido em página externa.
**A verificar** = depende do iMac, ao qual ainda não houve acesso.

## Conclusão

O projeto é viável. O macOS 26.6.2 no M5 cria um segundo monitor real por software, com SIP
ligado, sem driver e sem senha. O custo é depender de uma API privada da Apple, que pode
mudar em qualquer atualização.

## 1. MacBook (Sender)

| Item | Medido |
|---|---|
| Modelo | Mac17,4, Apple M5, 16 GB |
| macOS | 26.6.2 (25G83) |
| Xcode | Não instalado; só Command Line Tools, Swift 6.3.3 |
| SDKs | 26.5 e 15.4 |
| Segurança | SIP e Gatekeeper ligados (permanecem assim) |
| Certificado de assinatura | Nenhum |
| Wi-Fi | 802.11ax, canal 149, 80 MHz, 648 Mbps, sinal -50 dBm |
| Disco do projeto | ExFAT, por USB |

Consequências:

- **Sem Xcode dá para seguir.** SwiftPM compila tudo. Falta o compilador `metal`, então os
  shaders do Receiver serão compilados em tempo de execução.
- **Sem certificado**, a assinatura é local (ad hoc). No iMac, a primeira abertura exigirá
  liberação manual. No MacBook, a permissão de Gravação de Tela pode ser pedida de novo a cada
  nova compilação; um certificado autoassinado, na Etapa 3, evita isso.
- **ExFAT** não guarda atributos do macOS e cria arquivos `._*`, que atrapalham a assinatura. O
  código fica no HD; a compilação vai para `~/Library/Caches/MonitorLink-build`.

## 2. Monitor virtual

| Caminho | Situação | Decisão |
|---|---|---|
| API pública | Não existe | Descartado |
| DriverKit | Exige autorização concedida pela Apple e extensão de sistema | Reserva de longo prazo |
| `CGVirtualDisplay` (privada) | Funcionou aqui | **Escolhido** |
| Adaptador HDMI "fantasma" | Monitor real por hardware barato na USB-C | Reserva se a API quebrar |

Medido em 28/12/2026: a API criou uma tela de 1920×1080 a 60 Hz, na posição 1710,0, `Mirror: Off`,
listada pelo `system_profiler`, que sumiu ao liberar o objeto.

Riscos:

- Uma atualização do macOS pode quebrar a API. O código procura as classes em tempo de execução e
  mostra um erro, em vez de impedir o app de abrir. Rode o teste automático após cada atualização.
- Não pode ser publicado na Mac App Store.
- Há relatos de que a tela pode não sumir após uma troca de modo, e de que o ScreenCaptureKit
  confunde telas virtuais em certas configurações. O primeiro caso está no teste automático; o
  segundo será testado na Etapa 3.

## 3. iMac 27" Late 2012 (Receiver)

| Item | Situação |
|---|---|
| Tela | 2560×1440 (Fonte: Apple) |
| Placa de vídeo | GTX 660M, 675MX ou 680MX, conforme o modelo (Fonte: Apple) |
| Wi-Fi | 802.11n (Fonte: Apple), até 450 Mbps nominais (Fonte: EveryMac) |
| Catalina | Última versão compatível: 10.15 (Fonte: EveryMac) |
| Decodificação H.264 por hardware | Confirmada no iMac (ver `03-Teste-do-iMac.md`) |
| Metal | Confirmado no iMac: GTX 675MX |

Limites do Catalina e saídas:

| Não disponível no 10.15 | Alternativa |
|---|---|
| `async/await` no sistema (precisa embutir biblioteca) | Filas GCD |
| ScreenCaptureKit | Não é necessário: o iMac só recebe |
| `SMAppService` (início automático) | LaunchAgent do usuário |
| SwiftUI maduro | AppKit |

Medido: um programa Intel com alvo 10.15 usando Network (`NWBrowser`), VideoToolbox, MetalKit e
CryptoKit compila aqui e abre sob Rosetta. Isso **não** prova que abre no Catalina; o primeiro
teste no iMac será esse.

**Nitidez:** 1920×1080 num painel de 2560×1440 é ampliado 1,33×, e texto fica levemente borrado,
qualquer que seja o bitrate. A configuração inicial segue 1080p, mas 2560×1440 a 30 FPS, ponto a
ponto, deve ser o alvo de qualidade. Além disso, H.264 por hardware normalmente usa cor 4:2:0, o que
suaviza texto colorido.

**Rede:** 25 a 60 Mbps cabem com folga no 802.11n nominal, mas a taxa real precisa ser medida. O
tráfego passa duas vezes pelo ar (MacBook → roteador → iMac), dividindo a capacidade se ambos
estiverem no mesmo canal.

## 4. Projetos open source

| Projeto | Licença | Uso |
|---|---|---|
| [DeskPad](https://github.com/Stengo/DeskPad) | MIT | Referência do uso de `CGVirtualDisplay` |
| [go-macos/virtualdisplay](https://pkg.go.dev/github.com/go-macos/virtualdisplay) | BSD-3 | Documenta o problema de remoção após troca de modo |
| [OpenDisplay](https://github.com/peetzweg/opendisplay) | GPL-3.0 | Mesma arquitetura (tela virtual, ScreenCaptureKit, H.264). Só referência: copiar código obrigaria o MonitorLink a ser GPL |
| [iMac 2011 com Sunshine + Moonlight](https://dev.to/crazyathlete220stack/i-turned-a-2011-imac-into-a-second-display-by-faking-a-monitor-in-macos-2db5) | n/d | Relato de caso muito parecido, com iMac ainda mais antigo |

Nenhum código foi copiado.

## 5. Arquitetura

```
MacBook                                              iMac
CGVirtualDisplay → ScreenCaptureKit → VideoToolbox → UDP cifrado → remontagem → VideoToolbox → Metal
                                      controle (TCP + TLS) ↔ descoberta Bonjour
```

| Tema | Decisão |
|---|---|
| Pacotes Swift | Separados: Sender (macOS 14+), Receiver e Shared (10.15) |
| Captura | ScreenCaptureKit, filtrada pelo ID da tela virtual |
| Codificação | H.264 High, tempo real, sem quadros B; codec isolado por protocolo para testar HEVC depois |
| Vídeo | UDP, fragmentos de até ~1200 bytes, com versão, sessão, nº do quadro, fragmento e timestamp |
| Perdas | Retransmissão só enquanto o quadro ainda chega a tempo; depois disso, pedido de keyframe |
| Quadro incompleto | Nunca é exibido; fica o último quadro bom |
| Segurança | Pareamento por código no iMac, chaves por CryptoKit, AES-GCM no vídeo |
| Render | Metal, textura direta do decodificador, filtro linear sem nitidez artificial |

## 6. Plano

| Etapa | Entrega | Prova exigida |
|---|---|---|
| 2 | Monitor virtual | Teste automático e arraste manual de janela |
| 3a | Shared: protocolo, fragmentação, criptografia | Testes com perda, duplicação e desordem simuladas |
| 3b | Captura e H.264 no MacBook | Vídeo gravado só da tela virtual |
| 3c | Receiver mínimo em janela | Abre no Catalina; informa hardware de vídeo e Metal |
| 4 | Bonjour, pareamento, tela cheia, reconexão | Derrubar o Wi-Fi e voltar sozinho |
| 5 | Medição e ajuste automático | Tabela de FPS, latência, perda, CPU, memória e temperatura |
| 6 | Dois apps e instalação | Instalação do zero nos dois Macs |

Decisão antecipada: verificar o iMac (3c) logo no começo da Etapa 3, pois é o maior risco restante.

# Etapa 3: transmissão por Wi-Fi

O MonitorLink é usado **sempre por Wi-Fi** (decisão de 28/12/2026). Oscilação é tratada como condição normal.

## Caminho da imagem

Tela virtual → ScreenCaptureKit (só essa tela) → H.264 por hardware → pacotes UDP cifrados → remontagem →
H.264 por hardware → Metal.

| Assunto | Como funciona |
|---|---|
| Descoberta | Bonjour, `_monitorlink._tcp` |
| Controle | TCP, mensagens cifradas (AES-GCM) |
| Vídeo | UDP, até 1200 bytes por pacote, cifrado e autenticado, protocolo versão 1 |
| Pareamento | X25519 com código de 6 dígitos conferido nos dois Macs; depois, automático |
| Perdas | O Receiver pede só os fragmentos que faltam. Sem progresso por 0,35 s, pede um keyframe |
| Imagem corrompida | Só quadros completos e em sequência são decodificados |
| Bitrate | Começa em 15 Mbps, nunca abaixo de 5; desce com perda ou fila enquanto há envio, sobe devagar até o máximo escolhido (padrão 25) |
| Tela parada | Quase nada é enviado, depois de alguns quadros para o texto terminar nítido |
| Queda | O Sender mantém a tela virtual e reconecta sozinho |

Os segredos do pareamento ficam em `~/Library/Application Support/MonitorLink`, legíveis só pelo usuário.
Não usam o Chaveiro porque, sem certificado de desenvolvedor, ele pediria a senha a cada versão nova.

## Testado neste MacBook

Registros em `evidencias/etapa3-*.log`. O Wi-Fi foi trocado pela rede interna, com perda simulada.

- Protocolo: quadros íntegros e em ordem com 0, 5, 15 e 30% de perda, repetição, desordem e 1,5 s sem rede.
- Ponta a ponta em 1920×1080 e 2560×1440 a 30 fps, com conteúdo pesado: imagem, cores, tela parada, 8% de perda,
  2 s sem rede, desconexão e reconexão sem código.
- App Receiver (versão Intel, por Rosetta): pareamento e vídeo na janela.

## Testado no iMac pelo Wi-Fi (28/12/2026)

Sender 0.3.1 em 2560×1440, com pouco movimento: 0% de perda, latência estimada de 39 a 45 ms.
Imagem aprovada pelo usuário depois da troca de 1080p para a resolução nativa.

## Ainda não testado

- No iMac: vídeo e rolagem rápida, processador e temperatura.
- Tela cheia, a barra que aparece ao mexer o mouse e o início automático.
- 60 fps e bitrates acima de 25 Mbps.

## Limitações

- Sem certificado de desenvolvedor, o macOS pode pedir a Gravação de Tela de novo a cada versão do Sender.
- A latência mostrada é estimada: vai da captura até a placa de vídeo do iMac, sem contar o painel.

## Medir no iMac sem o app Sender

Com o MonitorLink Receiver aberto no iMac:
`StreamSelfTest --receiver "<nome do iMac>" 60 fullHD` (gerado por `Scripts/build-sender.sh debug`).

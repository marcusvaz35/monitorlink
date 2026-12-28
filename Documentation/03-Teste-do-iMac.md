# Etapa 3, primeiro passo: teste do iMac

O `MonitorLink Teste` verifica, no iMac, o que não dá para saber daqui: se um app nosso abre no
Catalina, se há decodificação H.264 por hardware, se o Metal funciona e quanto a rede aguenta.
Ele ainda **não** mostra a tela do MacBook.

## No iMac

1. Copie `dist/MonitorLink-Teste-iMac.zip` para o iMac (AirDrop, pendrive ou pasta compartilhada)
   e abra o zip.
2. Clique no app com o **botão direito > Abrir > Abrir**. Isso só é preciso na primeira vez, porque
   o app não tem certificado da Apple. Não desative o Gatekeeper.
3. Se o firewall perguntar, permita conexões de entrada.
4. Espere aparecer "aguardando o MacBook" e deixe o app aberto.

## No MacBook

    ~/Library/Caches/MonitorLink-build/sender/debug/NetworkProbe Documentation/evidencias/etapa3-imac.txt

Dura cerca de 30 segundos. O tráfego fica na rede local e contém só dados aleatórios. O relatório
traz modelo, versão do sistema e dados do Wi-Fi, sem nome da rede.

## Como o resultado decide a Etapa 3

| Medida | Bom | Se não for |
|---|---|---|
| Quadros/s em 1440p | acima de 60 | Limitar a 1440p30 ou 1080p |
| Decodificação por quadro | abaixo de 16 ms | Mesmo caminho, aceitando mais latência |
| Desenho Metal | abaixo de 8 ms | OpenGL como alternativa |
| Perda UDP a 40 Mbps | abaixo de 0,5% | Menos bitrate, ou cabo de rede no iMac |
| Maior pausa | abaixo de 33 ms | Reserva de quadros maior (mais latência) |

## Verificado até aqui

28/12/2026, app e medidor no próprio MacBook (o app sob Rosetta, sem passar pelo Wi-Fi): tudo
funcionou, sem falhas de decodificação e com imagem correta no Metal. Até 60 Mbps não houve perda; a
100 Mbps, 3,63%. O Mac estava ocupado com renders de vídeo, então pausas e perdas podem vir da carga.
Esses números validam o programa, **não** o iMac nem o Wi-Fi.

## Primeira tentativa no iMac (28/12/2026): não abriu

Causa ainda **não confirmada**: falta a mensagem exibida no iMac.

A inspeção encontrou uma suspeita: o compilador atual importava como obrigatória uma função do Swift
(`_stdlib_isOSVersionAtLeastOrVariantVersionAtLeast`) sem garantia de existir no Catalina, chamada ao
montar a janela. A versão 0.3.1 não depende mais dela (`Receiver/CatalinaSupport`), e o
`build-receiver.sh probe` falha se ela voltar.

Para ver o erro exato, com o app na pasta Transferências do iMac, rode no Terminal do iMac:

    sw_vers; ~/Downloads/"MonitorLink Teste.app"/Contents/MacOS/MonitorLinkProbe

## Resultado no iMac (28/12/2026)

A versão 0.3.1 abriu no Catalina 10.15.7. A versão anterior não abriu; a mensagem não foi registrada, então
a troca da função suspeita é a causa provável, não comprovada.

| Medida | Resultado | Critério |
|---|---|---|
| Modelo | iMac13,2, Core i5-3470, GTX 675MX, 16 GB | |
| H.264 1080p | hardware, 1127 quadros/s, 1,4 ms (95%) | Passou |
| H.264 1440p | hardware, 631 quadros/s, 2,1 ms (95%) | Passou |
| Metal em 1440p | 1,7 ms por quadro, imagem correta | Passou |
| Wi-Fi do iMac | 5 GHz, canal 149, **54 Mbps**, -68 dBm | Muito abaixo dos 450 nominais |
| Ida e volta | mediana 10 a 13 ms, 95% até 41 ms | |

| UDP enviado | Perda, 1ª rodada | Perda, 2ª rodada | Maior pausa |
|---|---|---|---|
| 5 Mbps | | 0% | 162 ms |
| 10 Mbps | | 3,80% | 381 ms |
| 15 Mbps | | 0% | 46 ms |
| 20 Mbps | | 0% | 100 ms |
| 25 Mbps | 9,32% | 0% | 349 e 186 ms |
| 40 Mbps | **61,39%** | | 774 ms |
| 60 Mbps | 71,17% | | 110 ms |
| 100 Mbps | 77,64% | | 2713 ms |

**Conclusão:** o iMac dá conta até de 1440p60. O limite é a rede: cerca de 25 Mbps, instável, com
pausas que apareceriam como travadas. O MacBook está a 720 Mbps com o roteador e quase sem outro
tráfego; o elo fraco indicado é o Wi-Fi do iMac. A hipótese de o iMac estar no padrão 802.11a foi
descartada depois (ver abaixo). O MacBook estava com carga alta de CPU, o que pode ter aumentado as pausas.

**3ª rodada, mesmo dia, só Wi-Fi:** perda de 28% a 15 Mbps, 13% a 20, 35% a 25, 55% a 30 e 41% a 40; ida e volta
mediana de 28 ms, com pico de 3,3 s. A lentidão não era momentânea. Os 54 Mbps não foram relidos: o app
lê esse valor só ao abrir.

## Ligação do iMac com o roteador (foto do menu de Wi-Fi, 28/12/2026)

802.11n, canal 149 a 40 MHz, 81 Mbps, MCS 4, RSSI -63 dBm, ruído -90 dBm. MCS 4 a 81 Mbps equivale a um
só fluxo espacial; os 450 nominais usam três. O sinal é bom, então a causa dos fluxos a menos segue em aberto.

Varredura feita do MacBook: redes vizinhas em quase todos os canais de 5 GHz, na maioria fracas (-76 dBm ou
menos). Outro canal não é claramente melhor que o 149.

**4ª rodada:** perda de 0,02% a 10 Mbps, 0% a 15, 3,19% a 20 e 0% a 25; pausas de 90 a 278 ms.

**Decisão para a transmissão por Wi-Fi:** começar em 10 a 12 Mbps e adaptar pela perda medida, enviar só
quando a tela muda e recuperar fragmentos perdidos. Os 25 Mbps do plano ficam para quando a rede permitir.

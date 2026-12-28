<p align="center"><img src="Brand/MonitorLink.png" width="160" alt="Logo do MonitorLink"></p>

# MonitorLink

*Your Mac. More Screen.* Usa um iMac antigo como segundo monitor de um MacBook, pelo Wi-Fi e sem serviços externos.

## Baixar e instalar

Na página de [Releases](../../releases/latest):

| Arquivo | Onde instalar | Requisitos |
|---|---|---|
| `MonitorLink-Sender.zip` | MacBook | Apple Silicon, macOS 14 ou mais novo |
| `MonitorLink-Receiver-iMac.zip` | iMac | Intel com Metal, macOS 10.15 ou mais novo |

1. Descompacte e mova cada app para **Aplicativos**.
2. Os apps não têm certificado da Apple, então o macOS bloqueia a primeira abertura. No Catalina, clique com o botão
   direito no app e escolha **Abrir**. Nas versões novas, tente abrir e depois use **Abrir Mesmo Assim** em
   Ajustes > Privacidade e Segurança.
3. No MacBook, libere **Gravação de Tela** e **Rede Local** para o MonitorLink Sender e reabra o app.
4. Com os dois Macs no mesmo Wi-Fi e o Receiver aberto no iMac, clique em **Conectar** no MacBook.
5. Na primeira vez, confira se o código de 6 dígitos é igual nos dois Macs.

## Limitações

- O monitor virtual usa uma API privada da Apple (`CGVirtualDisplay`); uma atualização do macOS pode quebrá-lo.
- O macOS pode pedir a Gravação de Tela de novo a cada versão do Sender.
- 60 fps e bitrates acima de 25 Mbps ainda não foram validados.

## Compilar

Não precisa de Xcode, só das Command Line Tools: `Scripts/build-sender.sh` e `Scripts/build-receiver.sh`.
Os zips saem em `dist/`.

## Documentação

[Diagnóstico](Documentation/01-Diagnostico.md) ·
[Monitor virtual](Documentation/02-Monitor-virtual.md) ·
[Teste do iMac](Documentation/03-Teste-do-iMac.md) ·
[Transmissão](Documentation/04-Transmissao.md)

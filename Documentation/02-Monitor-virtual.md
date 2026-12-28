# Etapa 2: monitor virtual

Testado em 28/12/2026, macOS 26.6.2 (25G83), Apple M5.

| Critério | Resultado | Evidência |
|---|---|---|
| macOS reconhece o segundo monitor | Passou | `evidencias/etapa2-teste.log` |
| Aparece em Ajustes > Telas | Passou | "MonitorLink" listado ao lado de "Tela Integrada" |
| Não é espelhamento | Passou | Área própria em 1710,0 e fora de grupo de espelho |
| Janela aparece só na tela virtual | Passou (movida por código) | captura local, fora do repositório (contém papel de parede da Apple) |
| Arrastar uma janela com o mouse | Passou | Confirmado pelo usuário em 28/12/2026 |
| Selecionar a tela e mudar seu uso em Ajustes | **Pendente: teste manual** | A seleção automatizada não respondeu |

Também passou: troca para 2560×1440, remoção após a troca de modo, três ciclos de liga e
desliga, e os botões Ligar, Desligar e Ajustes de Telas do app.

## Teste manual

1. Abra o MonitorLink Sender e clique em **Ligar monitor**.
2. Arraste uma janela qualquer para além da borda direita da tela. Ela deve sumir do MacBook.
3. Abra o Mission Control: a janela não deve estar na tela do MacBook.
4. Clique em **Desligar monitor**: a janela deve voltar para o MacBook.

## Repetir o teste automático

    Scripts/build-sender.sh debug
    ~/Library/Caches/MonitorLink-build/sender/debug/VirtualDisplaySelfTest

Rode-o após cada atualização do macOS, com o app fechado.

## Limitações

- Usa API privada da Apple (ver `01-Diagnostico.md`).
- Ainda não há captura nem envio ao iMac: o que estiver na tela virtual não é visível.
- Fechar a janela do app encerra o programa e remove o monitor.
- O pacote atual é de depuração, com assinatura local.

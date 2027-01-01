# Correção de humor compartilhado

## Incidente reproduzido (0.1.11)

Editar o humor de hoje previamente salvo de forma privada produz `UPDATE`. A reserva de identidade, por si só, não representa publicação: o journal ignora esse UPDATE sem slot compartilhado. O cofre salva o humor, mas nenhum pacote entra na fila; abrir o outro aparelho não consegue recebê-lo. A proteção continua válida para edições históricas comuns. Também havia aviso interno baseado somente na contagem de registros, que não detectava a edição do mesmo dia.

## Correção

- Entrar no fluxo explícito **Salvar humor** publica somente a seleção do dia atual, mediante autorização bilateral vigente. Nova intenção `PUBLISH_MOOD` é local; o pacote de rede continua sendo o mesmo registro MOOD existente. O Android confere data civil, identidade e conteúdo exato do snapshot pessoal antes de gravar a intenção criptografada.
- Alterar ou confirmar o mesmo humor não importa automaticamente registros de outros dias. Uma edição que já foi compartilhada conserva a identidade; confirmar conteúdo idêntico não cria revisão extra. Revogação de consentimento impede a recuperação de uma intenção antiga.
- Ao abrir, desbloquear ou voltar ao aplicativo, reavaliar a sessão de internet já autorizada, recuperar a fila e importar a caixa local independentemente de uma falha de envio. Solicitações de atualização em curso são agrupadas; uma chegada concorrente provoca nova leitura. O aviso em primeiro plano também detecta uma alteração na mesma projeção de humor.
- Não há alteração de servidor, assinatura, conta, pareamento, criptografia, esquema persistido ou envio de dados antigos. Os dois aparelhos devem instalar a atualização sobre a versão existente; não é necessário apagar o cofre ou refazer um QR válido.

## Verificação

Flutter 3.50.2: 100 testes com a flag oficial, análise estática sem alertas e formatação na cópia de QA. Suite Java sintética de pareamento, journal, recibos e transporte passou, inclusive tentativa rejeitada sem autorização, dia antigo, payload divergente, recuperação do intent, leitura nos dois peers e identidade estável. CI do PR compila Java sem gerar APK; a publicação permanente continua exclusivamente na main. Teste físico nos dois Androids, inclusive em redes diferentes e com app receptor fechado, pendente.

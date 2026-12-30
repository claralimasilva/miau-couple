# Miau Couple · compartilhamento P2P v2 (núcleo candidato)

**Status:** núcleo e adaptador Android nativo candidato, **sem bridge de produção para v2**. O APK atual continua compartilhando apenas humor pelo protocolo v1. O adaptador
possui chamadas internas explícitas v2; o MethodChannel e UI permanecem v1. Não promete sincronização dos outros
recursos, acesso pela internet, notificações remotas ou restauração de backups. Nenhuma
transmissão real, permissão, chave, servidor, banco ou configuração de rede foi alterada.

Base: `d9cf383b05c17c80bf50fdf6e7b96ba1df1af7d7`. A primeira rodada Java 21
compilou o núcleo e passou 107 verificações em dois peers. A revisão de segurança
vinculou o reveal a prompt e autor, validou autoridade persistente DAILY e a rodada
revisada Java 21 passou 129 verificações sintéticas. Adaptador posterior: 129
journal + 143 legacy TLS + 52 TLS v2, total 324 checks, compilação com source/target17
no JRE21 (a opção --release17 indisponível nesse ambiente); sem Gradle/SDK/Flutter
ou Android físico. Os testes de armazenamento v2 são adaptador sintético AES-GCM,
não execução do AtomicFile/AndroidKeyStore real. A revisão de persistência posterior
passou 340 checks de crash-boundary/marker + 129 journal + 143 v1 TLS + 57 v2 TLS
= 669 verificações sintéticas. A integração de UI espera revisão.

## Divisão do aplicativo

1. **Cofre pessoal** (`CoupleData`, AES-GCM atual): dados locais, histórico, rascunhos,
   configurações, sexualidade/gênero/pronomes, chaves e gatinho permanecem privados.
   Não é permitido converter o cofre inteiro em JSON de transporte, nem enviar dados
   históricos por simplesmente fazer pareamento. O nome de exibição é uma exceção
   opcional e isolada: somente o próprio nome, categoria própria e consentimento de ambos.
2. **Diário compartilhado v2**: registro por owner (fingerprint TLS autenticado),
   pairing epoch, UUID aleatório persistente e revisão monotônica. IDs antigos
   `local-1` são locais e não servem sozinhos como identidade de rede. Na integração,
   mapear um UUID persistente para cada item local escolhido; não re-ID registros
   históricos nem confiar no ID do outro como nosso. O modelo mantém projeções do
   outro aparelho apartadas dos registros locais. Só o autor altera/remove seu item
   para preservar identidade, e qualquer edição colaborativa precisa de uma operação
   explícita com CAS e semântica de conflito. Para datas partilhadas, quando os dois
   divergem, exibir ambos e solicitar escolha, não substituir a data local.
3. **Consentimento**: categorias desligadas por padrão. Opções independentes:
   humor, calendário de eventos, registro de intimidade (mais explícito e separado
   de calendário), respostas, memórias, metas, listas, presentes, datas da relação,
   nome, pergunta diária. Por categoria, ambos recebem e aceitam localmente;
   valores pessoais e fotos não fazem parte do protocolo. Respostas exigem adicionalmente
   aceite individual de cada pessoa para revelar a mesma pergunta e a mesma
   revisão de texto. O ID composto q2/escopo/id/SHA-256(prompt UTF-8 exato)
   inclui autor do custom e digest da versão; não transmite o prompt no controle.
   Mudança de texto, mesmo ID local, exige novo aceite dos dois. O frame de
   resposta carrega o prompt exato e seu digest é conferido; o ACK vincula a
   mesma referência e fence. O escopo é builtin ou um dos dois fingerprints. Nenhum rascunho nem histórico anterior é capturado
   automaticamente. A tela futura deve distinguir ativar categoria de selecionar
   registros antigos, e nunca afirmar que revogar apagará o que o parceiro já leu.
4. **Transporte**: manter TLS mútuo/pins atuais, Wi-Fi privado, QR com expiração,
   comparação explícita dos códigos, tokens vinculados à tentativa, geração e
   foreground/cofre aberto. A negociação de capacidade v2 é obrigatória antes de
   `MCP2`: ambos em v2, ou apenas protocolo v1 humor se convite/cliente legado.
   Não tentar adivinhar v2 olhando bytes de v1 e não enviar nenhum frame v2 para
   um peer antigo. Versão do convite autenticada no transcript (e código mostrado).
   Um convite v2 desconhecido deve ser rejeitado com orientação de atualizar ambos.
   Não habilitar protocolo legado quando uma falha v2 for de autenticação,
   confirmação, validade ou consentimento. Pareamento existente v1 pode ser mantido
   se ambos comprovarem mesmas chaves/pairing epoch durante a renegociação. Depois
   de qualquer marcador compartilhado durável, nenhuma chamada legacy invite,
   connect, persist, frame, receive, queue ou status pode readmitir dados v1.
5. **Persistência**: `SharedJournal` é puro Java, sem I/O ou criptografia própria.
   Adaptador nativo candidato cifra `encode()` com AES/GCM e AAD novo
   (`miau-couple/shared-journal/v2`), chave de sessão do cofre existente,
   `AtomicFile` em `getNoBackupFilesDir()`. Não incluir projeção/diário no ZIP
   exportado; backup continua apenas cofre pessoal no escopo atual. Validar epoch,
   owner, peer e vínculo ativo em cada leitura/gravação. Candidato é transacional:
   persistir e conferir escrita **antes** de publicar projeção ou enviar receipt.
   Ao bloquear/trocar/revogar vínculo, parar socket e invalidar sessão; apagar apenas
   o diário compartilhado antigo depois de revogação durável, preservar cofre local.
   Nenhuma migração apaga o arquivo v1 se v2 estiver ausente/corrompido. Bloquear
   transmissão v2 em caso de falha do diário, nunca recriar um vazio sob o mesmo epoch
   após detectar corrupção, e nunca reativar vínculo aposentado. O hook de persistência
   do pareamento v2 escreve PRIMEIRO o marcador PENDING com owner/peer/epoch exatos,
   depois o diário autenticado e seu readback, por último READY. Nenhum ACK de
   confirmação, controle ou projeção antes do READY durável. Um reinício durante
   PENDING só prossegue em uma nova confirmação mútua com os mesmos fingerprints
   e epoch; nenhuma projeção/ACK antes disso. Se a outra pessoa nunca persistiu o
   mesmo vínculo, o protocolo rejeita a divergência e exige esquecer explicitamente.
   Em READY, diário ausente/corrompido nunca é recriado. V1 bloqueado em PENDING,
   READY, RETIRING, ou mesmo qualquer artefato de diário sem marcador (base/.bak/.new).
   O status legado não mostra humor antigo ou ACK desses vínculos; seu histórico
   continua no arquivo local até esquecer. Para apagar, escrever RETIRING primeiro,
   vínculo inativo e identidade velha preservada para autenticar o diário antes de
   removê-lo; somente após a prova de remoção escrever EMPTY. Reinício retoma essa
   limpeza apenas ao esquecer explicitamente. Artefato sem identidade verificável ou
   corrompido fica preservado e bloqueado, nunca apagado por dedução. Um aplicativo
   v1 não interpreta o marcador e nenhuma falha provoca downgrade automático.
6. **Envios**: cada conexão autenticada primeiro troca controles de consentimento
   (versões monotônicas próprias e remotas), depois reveal por pergunta, um registro
   pendente de cada vez, confirmações da revisão exata. Antes de cada frame, checar
   geração, presença, consentimentos vigentes e epoch. O batch de controles é
   completo por rodada; categoria/reveal com versão anterior ou omissão de reveal
   conhecido fecha a sessão antes de enviar dados, inclusive após restauração de
   estado antigo. A alteração local de grants encerra o socket antes de gravar a
   nova versão; uma entrega anterior não pode ser recolhida. Um disconnect antes de ACK
   conserva o envelope. Revisões locais offline podem coalescer só do mesmo owner/ID,
   nada de mesclar registros diferentes ou descartar histórico local. Tombstones e
   watermarks persistem após excluir/revogar, não transmitem o conteúdo retirado.
   Limites: frame 16 KiB, 1024 IDs persistentes por vínculo total (inclusive tombstones),
   256 grants de reveal por sentido, diário cifrado máximo 4 MiB. A interface deve
   mostrar quando atingir limite; não excluir registros silenciosamente. Opções de
   exportação/compactação de tombstones exigem etapa futura de ambos reconhecerem
   um novo epoch; não implementadas.
7. **Interface**: no Welcome e Meu cantinho > Conexão escolher categorias, tudo OFF
   até seleção bilateral; mostrar o que está ativo, o que aguarda o outro, ou o que
   está guardado para entregar. Exibir consentimento, autoria, estado pendente e
   opção de revogação junto ao próprio recurso; não duplicar configurações nem
   expor textos íntimos em notificações/preview/logs. Calendário consolida eventos
   por ID e autoria; registro de intimidade é opção sensível separada (sem atribuir
   ato ao outro por inferência). Respostas ficam privadas até ambos explicitarem
   revelar a pergunta. Memórias/listas/presentes mostram registros recebidos e locais,
   sem alegar edição remota. Datas discrepantes aparecem como propostas separadas.
   Para lembretes/recebimento, só sinal local durante foreground; não simular
   notificações remotas. Pareamento segue mesmo QR/tela aprovada.

## Pergunta do dia

O núcleo contém categoria DAILY com UUID determinístico por epoch e dia civil;
`dailyCoordinator()` escolhe fingerprint lexicograficamente menor, sem
identificar gênero, papel ou orientação. Um registro de atribuição contém dia
(`subject`), ID da pergunta e digest do pool; revisão 1, imutável. O receptor
rejeita autoria contrária e o coordenador não pode rerrolar uma data já atribuída. A decodificação
persistente também recusa slots vivos ou aposentados de autor/coordenador,
UUID diário ou revisão incorretos, antes de reconstruir a projeção.
Não seleciona uma pergunta de verdade: o algoritmo do app precisa ser feito
antes de ativar a categoria.

Implementação requerida: pool elegível atual de questões built-in por modo de
relacionamento, mais personalizadas explicitamente escolhidas; IDs estáveis
(custom scope por autor+UUID). Persistir ciclo/sorteio sem repetição, datas
atribuídas e IDs já usados, não excluir histórico ou respostas. Coordenador
gera uma permutação aleatória por ciclo (fonte aleatória do sistema) e mantém
seleção diária persistente antes de entregá-la ao parceiro. Durante período
offline, o não-coordenador conserva última pergunta comum e indica "aguardando
a pergunta de hoje", sem sortear concorrente. Um usuário não pareado pode sortear
localmente e preservar seu histórico; no pareamento, escolha do coordenador para
o próximo dia comum, sem apagar respostas anteriores. Usar datas civis
do coordenador por ciclo, não timestamps inventados; ambos recebem o dia e
o ID; se pool divergir, não revelar resposta a outra pergunta, pedir atualização
ou seleção explícita, manter resposta local original. Se o consentimento DAILY
for retirado, o núcleo não reenfileira a atribuição antiga; no regrant aguardar
o próximo dia, não rerrolar o dia anterior/corrente.

## Provas incluídas e ainda pendentes

`scripts/test-shared-journal.sh`: compile Java 21, fixtures de dois peers:
todas as categorias, grant/reveal, owner collision, UTF-8, perda ACK depois de
commit, restart, tombstone, stale/duplicate/conflict, revoke/regrant, limites de
schema/frame/state, nomes pessoais (sem campos extras), datas, atribuição diária
autorizada. Não usa AndroidKeyStore, LAN, rede, dados ou segredos reais. Teste de
falha de commit é do contrato imutável, não Android AtomicFile real. O script
existente `scripts/test-native-lan.sh` inclui também a fixture de TLS 1.3 v2 com
armazenamento AES-GCM sintético e o teste do mesmo SharedPairPersistence usado
pelo VaultStorage. Há crashes antes/depois de cada fronteira de gravação real
modelada; o fixture TLS usa o hook de persistência v2, inclusive falha do diário
antes do ACK de pareamento. Sem novo workflow.

Próximos gates ANTES de publicar: revisão do adaptador nativo/contrato e prova
Android real de AtomicFile, Keystore, marcador ausente, falha de escrita e ciclo
de bloqueio; o fixture loopback TLS v2 comprova zero envio de dados antes de
autorização e nenhum receipt antes do commit sintético, inclusive rollback de
controle/reveal; implementar projeção UI, bridge e consentimento explícito por recurso
com testes 320dp, text scale 2x e duas contas sintéticas; persistência com lock,
process restart, revogação/offline, orçamento de armazenamento; sorteio real
coordenado, histórico e divergência de pool; prova física em dois aparelhos
na mesma rede. Só então alterar o texto público das funções. Não usar o
termo "funciona pela internet" até existir e ser aprovado outro projeto de
sinalização/relay com privacidade e custo real analisados.


## Etapa candidata de interface tipada (gate OFF)

- MethodChannel próprio `br.com.miauapps.miau_couple/shared-v2`, separado do v1.
  `SharedBridge.ENABLED=false`. A única resposta acessível nesta etapa é
  `capabilities` com versão 2, disabled e lista vazia. Os demais métodos são
  recusados antes de consultar cofre, pareamento, câmera ou transporte. Nenhuma
  tela ativa importa o novo serviço. **O APK atual continua v1 humor.**
- Contrato nativo: `connection` devolve somente status/QR v2 e contadores por
  categoria; `records` devolve projeção de autoria do peer, por categoria,
  paginada até 32 registros, com cursor vinculado às revisões/consentimentos
  atuais. A revogação invalida a projeção e cursores antigos. Não existe
  método de exportar journal, vault, contatos, chave, token pessoal,
  perfil inteiro ou snapshot de registros próprios.
- `allow` recebe seleção explícita de categorias, grava uma alteração atômica
  e encerra socket antes de alterar consentimentos. `allowAnswer` e
  `queueAnswer` recebem prompt exato da pergunta local exibida, autor e ID
  estável; o native deriva a referência q2 e verifica ambos os grants. Não
  aceita digest vindo do peer como autorização. `queueRecord` aceita apenas
  uma categoria e estrutura exata de um item, com UUID e scope época/peer.
  Tombstone não contém texto anterior. Nome é somente nome exibido.
- `dailyPool` calcula localmente SHA-256 do catálogo explícito elegível,
  escopo de autoria + ID qualificado + digest do prompt UTF-8 exato, ordenados
  canonicamente. `queueDaily` revalida o mesmo pool/digest/ID escolhido no
  momento da fila, não transmite texto do pool. Native continua verificando
  coordenador, dia e identidade imutável do evento. Custom só pode ser
  incluída se localmente conhecida e autorizada; no outro aparelho, um pool
  divergente não deve revelar respostas nem inventar uma pergunta.
- Flutter `shared_link.dart`, `shared_model.dart` e `daily_schedule.dart`
  são serviço/modelos candidatos sem UI. O modelo de origem→UUID e sorteio
  são decisões imutáveis, com persistência **requerida antes** de enfileirar.
  Ainda não foram gravados no cofre Android, não modificam CoupleData,
  backups ou telas existentes. A integração deve guardar reservas, tombstones
  de identidade e calendário de sorteio em armazenamento local cifrado
  não exportável, com o SharedJournal como autoridade de consentimento,
  projeção e recibos: nunca criar uma segunda fila em Flutter.
- A futura UI precisa verificar o item escolhido no contexto local (inclusive
  perguntar sobre importação explícita de histórico; não capturar dados por
  ativar categoria), gravar a reserva de identidade antes do enqueue, preservar
  a identidade de edição/remoção, e manter autoria e conflitos em separado.
  Respostas antigas não possuem ID local próprio; atribuir identidade estável
  à resposta selecionada e persistir antes de qualquer compartilhamento,
  não derivá-la por título/horário ambíguos. Nenhum botão de revelar deve
  derivar sua autorização de conteúdo/subject informado pelo peer.
- Sorteio: `DailySchedule.assign` escolhe uniformemente entre IDs ainda não
  usados, persiste data/id/digest, não rerrola um dia e reinicia ciclo somente
  ao esgotar o pool elegível. Não-coordenador não sorteia; offline aguarda a
  atribuição real do dia. O armazenamento durável dessa agenda e a projeção
  de pergunta diária para ambos ainda precisam ser ligados; não afirmar
  paridade antes disso. O teste Dart é candidato, sem Flutter SDK no
  ambiente desta etapa; formatação/análise/widget física não comprovadas.

**Gates faltantes para ativação**: revisão de bridge/modelo, integração completa
de Welcome + configuração bilateral de categorias, IDs estáveis e exclusões
por recurso, UI de calendário/intimidade/respostas/memórias/listas/datas/nomes
com conflitos e autoria, atualização diária persistente e divergência de catálogo
(sem repetir), UX de reconexão local e pendência real, QA Android Keystore/AtomicFile,
todos os testes Dart e nativos, QR físico em dois aparelhos. Só depois autorização
explícita para ligar o flag. Nenhuma integração remota ou cobrança introduzida.

Rodada focal desta etapa: compilação Java `-source 17 -target 17` no JRE 21
(com aviso de módulos do compilador) e **712 verificações sintéticas PASS**:
340 marker/crash, 143 TLS v1, 129 journal, 57 TLS v2, 43 bridge tipado.
Confirmação inclui gate OFF sem acessar sessão, schema exato, scope obsoleto,
paginação/revogação, reveal por prompt, digest canônico independente de ordem
e rejeição de ID/pool divergente. O CI futuro usa o script nativo existente.
Não houve compilação Android, execução Dart/Flutter ou teste físico.

## Etapa candidata de modelo durável (gate OFF)

A autoridade de compartilhamento continua no diário autenticado e cifrado
AtomicFile do VaultStorage; a extensão local MCL1 é parte do mesmo commit.
Diários v2 anteriores sem extensão continuam decodificáveis byte a byte.
O novo codec valida contagens, identidades, tombstones, autoria, slots,
atribuições e ciclo; extensão desconhecida, bytes finais ou estado incoerente
bloqueiam leitura. A extensão nunca entra em frames, backup de CoupleData ou
projeção de registros recebidos. Nenhum novo arquivo/servidor/permite rede.

- `reserveRecord` e `reserveAnswer` persistem identidade UUID por origem local,
  categoria e, para resposta, assunto q2 exato, no vínculo autenticado. Uma
  reserva não cria evento nem libera dados. A mesma origem ativa reserva a
  mesma identidade no reinício; exclusão/recriação usa UUID novo. O registro
  local não viaja na rede. O canal exige origem+UUID reservados para
  `queueRecord`/`queueAnswer`; não aceita UUID livre ou snapshot. O grant
  bilateral e reveal são verificados no momento da ação e do envio.
  A tela deve capturar a prova de revisão de ambos consentimentos (e ambos
  reveals q2, quando resposta) **antes de exibir** a confirmação. A fila
  recebe essa prova exata e rejeita revogar/reconceder entre exibição e
  ação; não troca silenciosamente por autorização nova. Tombstone de item
  publicado atual também exige prova vigente; aposentadoria sem envio
  após revoke não requer nova autorização para dados que já não existem.
  Uma ação repetida com mesmo conteúdo/fence conserva a revisão e o recibo.
  Aposentar um item retira o texto, enfileira tombstone apenas se houver
  publicação autorizada atual; reserva nunca enviada ou já revogada não
  transmite outro conteúdo. Grant/regrant não importa histórico. Limite
  explícito de até 4096 reservas (inclusive aposentadas) e 1024 IDs de
  transporte, sem descartar registros silenciosamente.
- `assignDaily` substitui o antigo `queueDaily`: o cliente não escolhe o ID.
  Native verifica digest exato e pool, sorteia pelo SecureRandom entre IDs
  ainda não usados, guarda dia/ID/digest/ciclo e evento de revisão 1 em um
  commit. Não-coordenador ou categoria revogada não sorteiam. Reabrir o
  mesmo dia não rerrola nem retransmite; remover/reincluir opções entre dias
  conserva usados até o conjunto elegível se esgotar. Há limite de 4096 IDs
  no ciclo, sem truncar os usados. O codec confirma que ciclo e histórico
  desde a data de reinício correspondem e estão vinculados a slots reais.
- Flutter `shared_resource_adapter.dart` seleciona, de **um item salvo**,
  humor, evento de calendário, registro de intimidade, memória, plano,
  lista, presente, datas, nome ou resposta. Revalida conteúdo local
  exatamente após a reserva e antes da chamada de fila, e o native
  revalida vínculo e consentimentos. Não lê perfil completo para compartilhar
  nome, não envia gênero/orientação/pronomes, não seleciona automaticamente
  histórico. A projeção mantém autor e categoria, pagina com cursor e checa
  novamente o token e grant; não importa dados do peer para CoupleData.
  A UI deve limpar a projeção no lock, mudança de vínculo ou revoke.
- CoupleData preserva snapshots v1 antigos. ID opcional estável de resposta
  nova, e `assignAnswerIds` atribui IDs às antigas sem mudar conteúdo/data
  ou ordem, **deve ser salvo explicitamente antes de oferecer compartilhamento**.
  Evento de calendário local com ID/data/título/nota é modelo opcional;
  não existe ainda editor ativo. As únicas mudanças em tela preexistente
  são atribuir ID local na criação de uma resposta, sem alterar UX.
- O pool de questões inclui built-ins elegíveis pelo modo e somente
  custom locais explicitamente escolhidas. O dispositivo receptor precisa
  conhecer exatamente o catálogo; a projeção da pergunta diária verifica
  digest e ID contra lista local via native, se não bate retorna
  indisponível sem inventar prompt/resposta. Compartilhar/aceitar textos
  de perguntas personalizadas do peer exige fluxo próprio de consentimento
  e catálogo, ainda não implementado.
- `SharedResourceAdapter` não está ligado ao Welcome ou telas ativas.
  Falta UI explícita para reservar antes de salvar uma edição compartilhável,
  vincular exclusões/restauração/incarnação à ação já conhecida, recuperar
  reserva para item compartilhado ao reabrir, apresentar pendência e
  resolver divergências, salvar a migração de IDs legados, editar eventos
  locais, mostrar projeção por autoria, reconectar e aplicar/revogar grants.
  Uma falha entre salvar somente no cofre pessoal e ação explícita de
  compartilhamento não deve ser anunciada como entrega; a UI deve mostrar
  local/pendente e permitir confirmação manual, nunca inferir autorização
  de um registro salvo. O modelo Dart DailySchedule é local/candidato,
  não autoridade compartilhada; falta sorteio solo persistente e UI.
  Não ligar o flag até integrar esses fluxos e validar em dois aparelhos.

Rodada local inicial Java source17/target17 em JRE21: 823 verificações.
Uma correção focal e rodada adicional permitida para bloquear confirmações
obsoletas de categoria/reveal após revoke/regrant: **831 verificações PASS**
(340 marker/crash, 143 TLS v1, 129 journal, 57 TLS v2, 51 bridge,
111 modelo durável), sem acesso a dados/Keystore/rede externa reais.
Fixture nova: cada recurso, reserva sem envio, ausência de consent,
grant sem histórico, mesma origem/categoria, mudança de conteúdo,
replay local após recibo, extensão/reinício, tombstone e nova identidade,
resposta q2, ciclo com retirada/reinserção de opções, autoridade e revoke.
Os testes Dart de modelos, adapter, seleção, identidade e projeção estão
incluídos, **não executados** por ausência do Flutter/Dart SDK. Nenhum CI,
APK ou publicação. O app atual continua compartilhando somente humor v1.

## Etapa candidata de telas e consentimento CAS (gate OFF)

As telas reais agora têm uma rota v2 apenas após a capability nativa explícita;
`SharedBridge.ENABLED=false` permanece. Com a função desativada, continua o
pareamento v1, o mesmo Welcome e o compartilhamento opcional de humor.
Nenhuma mudança de rede remota, permissionamento, assinatura ou publicação.

- Welcome usa QR real v2, scanner local e a mesma comparação do código
  vinculada ao token da tentativa. A escolha de categorias aparece após o
  vínculo. A pessoa pode conectar depois ou entrar sem liberar nenhuma
  categoria. O vínculo v1 não migra automaticamente: remoção do antigo exige
  consentimento explícito e identidade de par/epoch exata. A tela posterior
  em Nós abre o mesmo painel de conexão/privacidade.
- O native devolve revisões locais e remotas por categoria. Cada alteração
  usa CAS do estado que o usuário viu, inclusive os grants exatos da pergunta
  (categoria + reveal); rejeita toggles velhos, sem reenfileirar histórico.
  Atualização/revogação fecha o socket antes da nova autorização. A UI
  indica autorização mútua, aguardando a outra pessoa ou privado, e orienta
  reconectar via Wi-Fi. Não há mensagem push inventada nem serviço externo.
- Início mostra o humor efetivamente recebido, com dia civil, sem inventar
  hora de recebimento ou escolher arbitrariamente entre humores conflitantes
  do mesmo dia. Calendário permite eventos locais com data/título/nota,
  compartilhamento explicitamente escolhido de eventos e dias íntimos
  separados. Perguntas têm autorização de revelação da versão exata e
  seleção de uma resposta; migração explícita de IDs locais de respostas
  antigas preserva texto, ordem e datas.
- Memórias, planos, listas (por categoria), presentes, datas e nome exibido
  têm ação de compartilhamento de um item selecionado e acesso aos registros
  recebidos. A confirmação mostra exatamente o conteúdo selecionado e usa a
  prova que existia antes de abrir, sem renovar consentimento silenciosamente.
  O perfil privado (gênero, orientação, pronomes) não é enviado.
- Reserva de ID antes de alterações locais quando categoria bilateral está
  ativa; reserva não envia nada. Novo ID local é definido antes do save e
  revalidado após retorno assíncrono. Exclusão de item compartilhado consulta
  a reserva existente, confirma e aposenta no diário antes de remover o dado
  pessoal; se o vínculo/consentimento mudou, mantém o registro pessoal.
  Se o save pessoal falhar após tombstone, o dado local continua e o vínculo
  retirado não é ressuscitado automaticamente.
- A projeção recebida usa gaveta/tela por categoria com autoria explícita,
  sem duplicar ou mesclar no backup pessoal. Não edita no lugar do par,
  não presume que datas discrepantes são iguais, não marca registro íntimo
  como ato de ambos. Cursor e consentimento são rechecados; a projeção é
  descartada em bloqueio, perda do vínculo/revogação. O usuário precisa
  salvar e escolher compartilhar atualizações; ainda não há propagação
  automática de edição de um item anteriormente compartilhado.
- Agenda solo local de perguntas: seleção aleatória segura, ciclo sem
  repetição, atribuição com texto/ID persistido no cofre antes de mostrar,
  compatibilidade com snapshot anterior, conserva resposta/pausa do dia
  anterior à migração. Quando DAILY bilateral estiver ativo, somente
  coordenador gera a atribuição no diário nativo e o outro aguarda o
  registro real do dia. O conteúdo é resolvido apenas por digest/ID exatos;
  divergência não substitui a pergunta nem inventa resposta. A seleção
  v2 compartilhada atualmente usa built-ins do modo; personalizadas
  permanecem disponíveis na agenda solo e não são enviadas
  automaticamente. Falta protocolo/catálogo de aceite de perguntas custom
  do par, bem como tratamento explícito de dias civis de fusos diferentes.

Esta etapa é **candidata e incompleta**, não autoriza acionar o gate.
Falta integração automática de updates para itens explicitamente
compartilhados (sem envio de históricos privados), edição em conjunto com
decisão de conflito, catálogo compartilhado de personalizadas e resolução
comum entre modos/fusos, maior integração de eventos recebidos no calendário
em vez de apenas visualização por autoria, acessibilidade e QA completos
do Flutter/Android/Keystore e QR físico em dois aparelhos. Os dados já
recebidos por outro aparelho não podem ser recolhidos por revogação local.

Prova desta etapa: uma rodada local Java source17/target17 em JRE21,
**839 verificações sintéticas aprovadas** (340 + 143 + 129 + 57 + 59 + 111),
incluindo CAS de categorias/reveal obsoletos, consulta de reserva ausente
sem criar e consulta de identidade reservada. Sem Keystore Android real.
Testes Dart adicionados para capability OFF, painel consentimento/CAS
em 320dp/2x, confirmação token+código e agenda solo persistente.
Flutter/Dart SDK ausente: **não executados** e nenhum APK/CI/publicação.

### Correção focal: remoção concorrente e identidade ausente

A UI usa a mesma posse exclusiva de mutação para reservar, compartilhar,
revelar e remover; remover mantém a posse durante preparação, diálogo,
nova leitura do vínculo/revisões/identidade/prova, tombstone nativo e save
pessoal. Ações de excluir/editar/compartilhar ficam bloqueadas nesse intervalo;
callback antigo também revalida a posse. A reserva exigida para uma edição
não pode começar em um diálogo de remoção em andamento; falha não prossegue
com a alteração local. Um registro pessoal sem pareamento/consentimento
continua apenas local.

SharedRetirementPlan captura inclusive o estado "sem reserva". Depois da
confirmação, consulta novamente o vínculo exato, consentimentos e identidade;
se a reserva antes ausente apareceu, se UUID/epoch/peer/grant/prova mudou,
recusa a remoção e exige uma nova confirmação. Não grava tombstone para um
UUID novo que o usuário não confirmou. Para reserva existente e estável,
envia exclusivamente o proof original ao método sincronizado do native,
que revalida a autorização antes de persistir o tombstone. O save pessoal
acontece antes de liberar a posse da UI; outro compartilhamento não pode
criar uma nova reserva no intervalo. Falha conserva o histórico pessoal.

Fixtures Dart focados: nome sem reserva que recebe nova identidade durante
confirmação, troca de vínculo para dia íntimo, proof estável com tombstone
antes da exclusão pessoal, consentimento alterado/seleção local obsoleta e
widget de remoção com primeira consulta suspensa, botão desabilitado e
callback antigo recusado. Flutter SDK indisponível; **não executados**.
Nenhum arquivo Java/Android/CI foi alterado nesta correção; as 839 provas
Java do pai referem-se à mesma fonte nativa. Gate OFF, sem publicação.

## Etapa candidata: automação da alteração local e recuperação de crash

Gate v2 continua OFF. O caminho Android real de salvar candidato local calcula
somente o diff de IDs/registro selecionável entre snapshots pessoais anteriores
e novos, sob categorias autorizadas pelos dois, com proof de revisão de categoria
(e reveal q2 exato) observado no momento do save. Migração de IDs de respostas
antigas não é criação. Nome é o único campo do perfil elegível; orientação, gênero
e pronomes não entram no payload. Entrada antiga não compartilhada permanece
privada mesmo ao editar: native só aplica UPDATE de slot próprio atualmente
publicado sob o mesmo fence. CREATE é para nova criação após autorização, DELETE
para a origem local, sem enviar o conteúdo excluído. Revogar e reautorizar não
reusa uma autorização obsoleta.

- `AutoSnapshot`: o JSON pessoal e a intenção automática tipada ficam em um único
  commit autenticado do mesmo VaultStorage AtomicFile. A leitura/exportação
  devolve **apenas** JSON pessoal, não a intenção, peer/epoch ou recibos.
  Snapshot v1 sem intenção mantém exatamente o codec anterior. Envelope MCV2
  limitado a 8 MiB total e 1 MiB de intenção; sem RAW snapshot em qualquer frame.
- `SharedJournal.applyAutomatic`: batch máximo 64 itens com ID único, escopo,
  tipos e provas exatos, commit atômico de registros/tombstones e recibo local
  do batch. Recibo guarda SHA-256 de conteúdo e identidade, limitado a 4096
  (sem evicção silenciosa). Replay de batch confirmado mantém revisão e nunca
  ressuscita ID aposentado; conflito sob o mesmo ID é recusado.
- Ordem: preflight sem gravação -> persistir pessoal+intenção -> commit do
  journal cifrado -> limpar intenção do snapshot. Se cair entre as duas
  gravações, reabrir/read de projeção recupera a intenção; se cair depois do
  journal e antes da limpeza, recibo torna replay idempotente. Uma mudança de
  grant/peer/epoch provada descarta somente intenção obsoleta; falha/corrupção
  desconhecida bloqueia e preserva o conteúdo. Uma falha de recuperação depois do
  save pessoal é comunicada como salvo com intenção pendente, não como perda.
  Uma segunda gravação pessoal não sobrescreve intenção não resolvida.
- Flutter real Android faz o diff ao salvar sem pedir novo botão para registros
  posteriores à autorização. A interface de consentimento explica auto para
  novos registros e alterações de itens compartilhados, não importação de
  histórico; pausar/revogar por categoria. A ação individual continua disponível
  para histórico deliberadamente escolhido e recuperação de registros privados.
  A exclusão anterior (lease + tombstone explícito antes do save) continua segura;
  a passagem automática após ela não recria ID.
- Entrega de fila ocorre automaticamente enquanto a conexão TLS de Wi-Fi está
  ativa (loop autenticado existente). **Reconexão automática após fechar/reabrir
  ainda requer implementação de protocolo de descoberta/endpoint persistente**;
  não reutilizar QR de uso único nem prometer entrega pela internet. Falta também
  catálogo de custom perguntas mutuamente aceitas e edição comum de itens do par.

Prova local única Java: **859 verificações sintéticas PASS** (839 regressão
anterior + 20 de AutoSnapshot/journal), incluindo recuperação entre commits,
replay após ACK perdido, tombstone/recriação, histórico privado, revoke/regrant,
escopo incorreto, resposta com reveal exato, envelope antigo e bytes inválidos.
A prova de fronteira é de codec/estado puro, **não** Android AtomicFile real.
Fixtures Dart de diff/histórico/IDs e categoria OFF staged, não executadas por
falta de SDK; Android/Flutter analyzer/runtime/QA físico v2 pendentes. Sem CI,
APK, rede externa ou publicação.

## Etapa candidata: reconexão local automática com o par já confirmado

- Depois de um QR v2 confirmado por ambos e TLS com certificado verificado,
  guarda somente o IPv4 privado numérico do outro aparelho na extensão local
  cifrada MCR1 do SharedJournal, atrelada ao mesmo owner/peer/epoch. Não grava
  identificadores em broadcast, não anuncia nome, perfil ou QR, não usa
  servidor/relay/internet, não faz scanner de IP nem DNS de descoberta.
- Ao desbloquear/abrir os dois apps, papel servidor é fingerprint menor
  (independente de gênero), escuta uma porta fixa local apenas no IP Wi-Fi
  privado. Outro papel conecta exclusivamente ao último IPv4 privado autenticado,
  mesma sub-rede. Servidor rejeita IP diferente antes de TLS. Ambos exigem
  mTLS TLS1.3 pinado do par persistido + nonce de ambos os lados, comprovam
  época exata e papel antes de trocar controles/frames do SharedExchange.
  Nada de novo pareamento sem QR. Se IP/rede mudou ou porta indisponível,
  novo QR explícito é o fallback; não tenta descobrir outros dispositivos.
- Servidor aguarda por accept bloqueante, sem polling de rede, e fecha
  socket/listener ao bloquear, fechar, revogar preferência ou trocar sessão.
  Até 3 falhas por rodada; cliente no máximo três tentativas por foreground,
  limitadas por backoff 15/45/120s, nenhuma varredura. Poll local de status
  existente só dispara após essa janela, não inicia conexões repetidas por
  interação. Após concessão/revogação explícita na UI, fecha o socket antes da
  gravação do novo grant, retoma se a opção automática estiver ativa.
- Preferência **Conexão automática pelo Wi-Fi** persistida por vínculo,
  pausa/retoma com CAS do estado exibido. Cancelar conexão confirmada
  suprime tentativas automáticas até próxima abertura/ação explícita;
  remover vínculo apaga o journal junto com endpoint e consentimentos.
  Esta etapa não mantém app acordado/background nem gera notificação remota.
  Se o par só abrir muito depois de todas as tentativas, reabrir o app
  ou novo QR resolve; endereço DHCP não foi adivinhado.

Prova local Java única: **876 verificações sintéticas PASS** (859 regressão +
17 reconexão) com handshake reconnect real sobre TLS loopback pinado, época
errada, chave errada e bloqueio impedindo qualquer frame, codec do
endpoint e pausa, rejeição de endereço público/host/loopback e bytes finais.
Não comprova socket Wi-Fi Android, lifecycle, DHCP, porta, conectividade
real ou assinatura. Flutter/Dart SDK ausente; fixtures/estado tipado
atualizados mas não executados. Gate permanece OFF e não houve ref/CI/APK.

## Etapa candidata: catálogo compartilhado de perguntas personalizadas

Categoria QUESTION separada e bilateral, OFF até os dois autorizarem.
Pergunta nova local entra no diff automático apenas depois dessa autorização;
histórico anterior exige ação explícita. Payload só ID local estável e prompt,
com autoria real do registro TLS (não gênero/perfil). O catálogo tipado
nativo inclui próprias perguntas apenas após recibo durável do par e perguntas
recebidas atuais, sem rascunhos/pendências/histórico privado; ID qualificado
por autor, prompt UTF-8 exato, duplicidade/divergência bloqueada. O novo
controle de categoria v2 pressupõe os dois clientes novos; versão anterior
não pode negociar silenciosamente. Diário v2 anterior sem categoria QUESTION
é decodificável com ela OFF; custom reveal antigo sem catálogo atual fica
bloqueado (feature nunca ativada).

Respostas de custom só recebem reveal/slot com edição presente no catálogo
autorizado. Alterar/tombstone da pergunta ou revoke da categoria retira
projeções e invalida reveals custom com watermarks; built-ins ficam
independentes. O próprio prompt pendente não pode autorizar novo reveal;
controle remoto de um prompt próprio pendente pode ser reconhecido para
não travar o ACK perdido, mas não habilita envio antes do catálogo confirmado.

Na UI candidata, biblioteca mostra perguntas recebidas do par e permite
responder no cofre local. Resposta de pergunta do par grava explícita
proveniência peer/epoch (não inferir atual parceiro numa troca de vínculo);
a exportação pessoal remove identificadores de transporte e mantém marcador
de origem sem autorização para compartilhar automaticamente após restauração.
O pool diário inclui built-ins elegíveis e catálogo custom confirmado, espera
ACK local pendente, continua sujeito a digest/ID exatos no outro aparelho,
não rerrola um dia. Se os catálogos/modos mudarem entre sorteio e recepção,
a atribuição permanece e a interface não inventa outra; convergência
semântica de pool/fuso entre dois aparelhos continua ponto de QA e melhoria.
Não há compartilhamento de perguntas recebidas a terceiros, nem servidor.

QA: primeira rodada encontrou recursão questionCatalog->peerProjection->
ANSWER fence->questionCatalog; corrigida iterando somente slots QUESTION
diretamente. Única nova rodada permitida: **900 verificações Java PASS**
(340 + 143 + 134 + 57 + 63 + 111 + 20 + 17 + 15). Fixtures de catálogo
próprio pendente/ACK, IDs de autores diferentes, resposta/reveal exato,
edição e revogação sem reaparecimento, pool rejeita custom não confirmada.
Dart/Android (incluindo redaction no org.json e UI) não executados, SDK
ausente. Gate OFF e nenhuma publicação.


### Convergência de edição retirada no transporte real

O journal conserva separadamente o controle remoto original e um conjunto
limitado (4.096) de referências q2 custom retiradas, extensão local cifrada
MCQ1. O controle verdadeiro anteriormente autenticado pode chegar antes da
edição/tombstone: é aceito somente como watermark de versão observada quando
a edição já é comprovadamente retirada. Ele nunca autoriza resposta; controle
verdadeiro de edição desconhecida, versão rebaixada na rodada ou controle
conflitante na mesma versão continuam recusados. Não se fabrica um false
remoto na mesma revisão. A edição retirada, mesmo após restart, fica fora
do catálogo compartilhado e do sorteio; a mesma identidade/prompt restaurada
não revive respostas nessa época. Pergunta de outra identidade ou edição
de prompt diferente continua elegível após confirmação normal. Restabelecer
a exata edição anterior exigirá prova adicional de edição ou nova identidade;
a funcionalidade continua inativa e não há migração de dados reais v2.

O SharedExchange faz a fase de alterações QUESTION de ambos os lados antes
dos demais payloads e, se uma pergunta mudou, deixa os demais dados para
uma nova rodada com controle de reveal atual. O sentido servidor/cliente
não altera isso. Evita que uma resposta antiga pendente offline bloqueie
indefinidamente a edição que precisa aposentá-la. Ainda é protocolo
candidato sem cliente v2 publicado; v1 permanece independente.

QA local: primeira chamada de compilação incluiu por engano fontes Android
não disponíveis no SDK deste ambiente; não executou nenhum teste. Corrigida
somente a lista do compilador, a rodada Java executou **934 verificações
sintéticas PASS** (340 + 143 + 134 + 91 + 63 + 111 + 20 + 17 + 15). Novas 34
verificações no mesmo fixture de TLS 1.3 com rodadas SharedExchange reais,
journal cifrado reaberto entre operações: edição com reveals bilaterais e
resposta antiga pendente, controle verdadeiro atrasado sem autorização,
conflito de mesmo revision, falso autêntico posterior, novo prompt elegível,
restauração exata bloqueada, exclusão na direção inversa, revogação/regrant
e controle de edição desconhecida rejeitado. Android/Dart não executados,
gate OFF, nenhuma CI ou publicação.


## Etapa candidata: projeção compartilhada no calendário real

A tela Calendário continua com suas métricas e histórico locais. A projeção
tipada do par lê somente CALENDAR e INTIMACY com consentimento bilateral,
IDs e escopo nativos exatos. Guarda as duas categorias separadas, valida
cada projeção paginada e o estado do vínculo/revisões novamente após ler as
duas; falha de uma categoria não substitui os dados da outra. Nenhuma
resposta nativa altera CoupleData. Escopo alterado, revoke, bloqueio ou
saída da tela descartam o estado visível; não há registro local duplicado.

Calendário marca seu próprio registro com coração preenchido, o do par
com coração contornado e eventos do par com ícone de evento, com semântica
explícita e escala adaptável. Dia selecionado distingue o registro de cada
pessoa; eventos compartilhados aparecem com autor explícito, somente
leitura. As gavetas de todos os registros continuam para consultar datas
anteriores; eventos futuros aparecem na lista existente. O limite de
datas para registrar intimidade não muda. Leitura usa o poll local
existente e atualiza projeção completa no máximo a cada 3 s sem criar
tráfego remoto adicional; mudanças de autorização/contagem a invalidam
imediatamente após a próxima observação. A biblioteca inclui aviso de que
edição retirada não recupera revelação e deve receber nova identidade.

Fixture Dart sintética cobre evento/registro separados, dados locais
intactos, falha independente, revogação, troca de vínculo e lock. Flutter
e Dart SDK continuam ausentes neste ambiente; fixture/320dp não executados.
Java nativo byte-exact do candidato anterior (934 verificações PASS);
não houve rodada extra de Java/CI. Gate OFF; diário entre fusos/modos/pools
divergentes continua bloqueando atribuição incompatível em vez de inventar
ou rerrolar, ainda precisa desenho/QA dos dois aparelhos.


## Etapa candidata: consentimento em lote e espera local de resposta

A tela de consentimento permite Autorizar todas ou Deixar tudo privado
num único resumo explícito. Cada lado ainda escolhe, por padrão OFF.
A operação envia só o mapa das categorias e revisões exatas exibidas,
num CAS nativo único; nenhuma categoria se ativa silenciosamente ou
envia histórico. Os controles individuais permanecem. Respostas mantêm
na interface a orientação atual de autorização por pergunta, pois o
novo core abaixo ainda não está ligado ao save atômico e à preferência
visível.

Core local inativo: política de revelação automática separada, com
revisão CAS da própria escolha e das duas revisões ANSWER. O método de
nova resposta exige a prova de diff de criação real do futuro adaptador
atômico (não recebe histórico, importação nem rascunho). Reserva ID local
estável, q2 exato e campos tipados; guarda no MCW1 do mesmo journal
cifrado a intenção limitada a 256, com época implícita no journal, política,
consentimentos e revisão de reveal. O texto não está no outbox nem
no codec de rede até que o reveal exato do par também seja autorizado.
Salvar o outro lado com a mesma política ou um grant manual já confirmado
pode ativar a espera; a promoção cria o slot/outbox e remove a intenção
no mesmo candidato durável. Edição da espera não cria histórico; remoção,
revogação, troca de edição, pausa e alteração de categoria aposentam a
intenção e sua reserva, sem ressuscitar o item. Revelações automáticas
locais têm propriedade separada das manuais para que pausar a preferência
não revogue uma autorização manual independente.

IMPORTANTE: isto ainda não é o fluxo automático completo. Não há rota
MethodChannel para essa preferência e a criação/edição da intenção ainda
precisa usar uma extensão explícita do AutoSnapshot/AutoBatch com prova
de novo diff e recibo idempotente. O usuário deve ver a escolha
'Revelar novas respostas quando os dois responderem' só quando essa
integração e o cancelamento atômico estiverem completos. Nenhuma mudança
de gate/build/produção. Fixtures novas de TLS real foram preparadas para
um lado, ambos, restart cifrado, editar, apagar antes da outra resposta,
pausar, revogar categoria, CAS antigo e retirar edição custom. O executor recuperou a conexão. A rodada única local compilou o conjunto Java puro e executou **968 verificações sintéticas PASS** (340 + 143 + 134 + 125 + 63 + 111 + 20 + 17 + 15), incluindo 34 novas verificações no TLS real com journal cifrado. Dart/Android ainda não executados (SDK ausente); gate OFF e nenhuma CI/APK.


## Etapa candidata: adapter atômico e escolha real de respostas novas

A preferência de revelar respostas novas é uma opção separada na tela
Conectar meu par depois de consentimento ANSWER bilateral. Cada pessoa
confirma uma vez; política OFF por padrão. A tela mostra quantas respostas
aguardam o par, sem expor o texto. Autorizar todas as categorias não marca
automaticamente esta escolha. A interface de resposta explica quando
uma edição custom ainda não foi confirmada e ficará local. Botões manuais
continuam para autorização/histórico explícito. Nenhum novo formulário de
edição/exclusão de respostas foi inventado.

O diff real do save compara identidade local antes/depois independentemente
do catálogo atual: ID anterior não vira CREATE por reconhecimento tardio,
atribuição de ID legado/reordenação não compartilha histórico, desaparecer
da projeção não é exclusão local, mudança de autor/prompt não é edição da
mesma resposta. Antes de escrever o AtomicFile pessoal, LanSession parseia
somente os registros de respostas necessários das duas versões já
autenticadas e AutoSnapshot.verifyAnswerChanges comprova criação/edição/
remoção, ID estável e q2 exato (inclui proveniência peer/epoch); rejeita
duplicatas, histórico e migração ambígua. Não lê ou transmite perfil inteiro.

Novos tipos locais WAIT_CREATE/WAIT_UPDATE/WAIT_DELETE no AutoBatch
(MCV2 mantém compatibilidade dos tipos antigos) levam a política local
e as duas revisões ANSWER, sem prova de reveal falsa. SharedBridge aceita
somente chaves/tipos exatos, consulta elegibilidade e waiting por fonte
no vínculo. SharedLink prepara a espera somente para criação nova elegível
ou fonte que já aguarda; revalida política antes de chamar o save existente.
Se a resposta foi promovida entre preparação e aplicação, UPDATE/DELETE
age no mesmo ID/fence atual, nunca reclassifica histórico como criação.

A prova atômica de recuperação AutoSnapshot.recover é código puro usado
pelo LanSession: recibo e digest exatos antes de checar o fence que a própria
espera pode ter modificado, rejeição de época/prova aposentada, promoção
e recibo no mesmo journal cifrado, remoção da intenção pessoal somente
após persistência. Mudança de reveal pela espera/remoção fecha o socket
e invalida a geração antes do commit; leitura de sessão verifica geração
novamente depois de drenar. Preferência local tem CAS de política e das
duas revisões ANSWER, revoga as autorizações automáticas sem cancelar uma
permissão manual independente. A ativação geral permanece OFF, sem novo
servidor, nuvem, backup de transportes, permissão ou assinatura.

Fixtures novas: AutoSnapshot real de espera, recuperação antes/depois
do recibo, prova de novo ID, atualização enquanto aguarda/promovida,
remoção, privacidade após revoke e outra época, codec e campos estritos.
Mocks JVM do canal nativo verificam seleção, CAS, gate, elegibilidade,
waiting e saveAutomatic; fixture Dart verifica diff e preflight real
de WAIT, política revogada/legado, sem proof inventado. Android AtomicFile,
Keystore, MainActivity e execução Flutter ainda não testados neste
ambiente. A primeira materialização excedeu o limite de argumentos do processo antes de compilar; dividida por arquivo e removida somente a nova quebra de linha do heredoc. **18/18 blobs Java idênticos ao Git** foram verificados antes da única rodada. Resultado: **1.006 verificações sintéticas Java PASS** (340 + 143 + 134 + 125 + 74 + 111 + 47 + 17 + 15). São 38 novas verificações de canal e adapter/recuperação/prova. Gate OFF, sem CI/APK/publicação. 


### Fence exato da reserva na espera (correção de revisão)

WAIT_UPDATE e WAIT_DELETE carregam além da política e das duas revisões
ANSWER o UUID da reserva exibida, a revisão de reveal local e o watermark
remoto observados na espera. Uma promoção legítima durante o save é
aceita somente na primeira publicação (revisão 1) do mesmo UUID, com
reveal local idêntico e reveal remoto estritamente mais novo. Revogação,
revínculo, nova reserva ou publicação manual posterior não recapturam
autorização: a recuperação descarta a intenção antiga, preservando dados
pessoais e qualquer vínculo atual. WAIT_CREATE captura a reserva existente
(se houver) e ambas as revisões de reveal observadas: uma preparação
anterior à revogação da pergunta não pode silenciosamente reautorizar.
Os valores entram no MCV2 e no digest do recibo. Nenhum cliente v2
anterior foi publicado; o codec antigo para tipos comuns permanece igual.

Fixture de regressão inclui novo UUID depois de revoke/regrant manual,
mesmo UUID com reveal local idêntico mas segunda publicação após revoke
remoto, WAIT_CREATE anterior a revoke/regrant, promoção legítima com
UPDATE/DELETE e recibo exato. Nenhuma autorização nova é inferida de
estado atual para um WAIT antigo. Gate permanece OFF. 18/18 blobs Java verificados byte a byte antes da rodada única. **1.013 verificações sintéticas Java PASS** (340 + 143 + 134 + 125 + 74 + 111 + 54 + 17 + 15), sete novas verificações de fence/recriação e promoção legítima. Flutter/Android runtime não executados, SDK ausente, gate OFF e nenhuma CI.


## Etapa candidata: escolha explícita dos valores atuais do casal

Autorizar as categorias NAME/DATES por si só não envia dados existentes.
Quando os dois autorizam a categoria, a tela de conexão oferece
"Compartilhar nome e datas atuais" (ou somente a categoria disponível).
O resumo mostra apenas o nome exibido, modalidade e as datas reais
existentes; a pessoa escolhe quais valores enviar e confirma uma vez.
A interface verifica se os valores locais exibidos ainda coincidem;
o Android também lê somente as chaves selecionadas do snapshot pessoal
cifrado atual e compara exatamente, antes do commit. Não passa o perfil
inteiro nem consulta/transmite campos de gênero, pronomes, orientação,
respostas, calendário, memórias ou outro histórico.

O journal aceita somente NAME/DATES, fontes singleton fixas
display-name e relationship, revisões de consentimento exatas e valores
tipados. Valida ambas as categorias antes de qualquer reserva e persiste
a seleção num único journal cifrado. Repetir a confirmação após commit
perdido é idempotente. O status tipado por categoria/revisão faz o botão
sumir quando os valores já foram compartilhados; revoke/regrant exige
nova escolha explícita. Alterações posteriores normais usam o mesmo ID
e outbox automático existente. O nome recebido único aparece na tela de
humores; dados recebidos não alteram perfil ou datas pessoais. Datas do
par continuam proposta de leitura em sua gaveta, sem sobrescrever
conflitos. Se não houver valor confirmado, não se inventa nome/data.

Não há opção automática de importar registros anteriores. Uma eventual
opção futura de incluir histórico exigirá seleção e consentimento
explícitos separados. Gate permanece OFF. Fixture JVM valida seleção
atômica, seed idempotente após restart, alteração posterior automática
com o mesmo ID, mismatch do snapshot, outra categoria/campo privado,
revoke e CAS. Canal tipado e fixture Dart adicional verificam payloads
exatos. Sem Android/Flutter SDK, execução real e 320dp ainda pendentes.

QA desta etapa: 18/18 blobs Java do candidato comparados byte a byte com Git antes da única rodada local. **1.041 verificações sintéticas Java PASS** (340 + 143 + 134 + 125 + 85 + 111 + 71 + 17 + 15), 28 novas verificações de seed/canal/prova atual. Android real/Flutter não executados, gate OFF, nenhuma CI/APK.


## Candidato de APK isolado compartilhado (sem versão oficial)

O gate nativo continua OFF por padrão em todos os builds. Apenas o
workflow Android MVP QA and isolated APK, no repositório claralimasilva/
miau-couple e ref retomada/android-mvp, pode pedir explicitamente
MIAU_COUPLE_SHARED_TEST=true com MIAU_COUPLE_OFFICIAL=false. Gradle e o
preflight verificam esse ambiente; combinação oficial ou outro ref falha.
BuildConfig controla os dois pontos Android e o transporte; o default
Java puro continua false. Em modo de teste compartilhado os métodos
legados do canal LAN, inclusive status, ficam bloqueados; somente kamera
request/takeScan repassa QR local. A negociação invite/connect/confirm
também rejeita protocolo legado nesse build. Produção OFF mantém
exatamente o protocolo legado, e marcador compartilhado/orphan permanece
fail closed, sem downgrade. Nenhuma alteração em Main/CI de release.

O APK de teste é pacote distinto br.com.miauapps.miau_couple.teste.shared,
label Miau Couple (Teste compartilhado), release não depurável ARM64,
minSdk30/target36 e assinatura debug do workflow. Não substitui pacote
.teste já instalado (certificado público anterior SHA-256 7b09251a2f04b408d0809c13f372297599beb1dcc1031abe3a9308b5177278f9,
assinatura efêmera nova não presumida igual), nem app oficial. Cada pacote
tem cofre/Keystore próprio. Não desinstalar nem transportar dados antigos.
Nenhuma chave oficial, secret, servidor ou upload de dados pessoais.

A única rodada de workflow usa o Flutter 3.50.2/JDK21 já pinados. Como
SDK não está disponível localmente, o formatter oficial roda em checkout
temporário, guarda patch e manifesto de toda a árvore rastreada + lock
de dependências, exige só mudanças .dart em lib/test e verifica árvore
novamente antes/depois do build. Não escreve refs. Só passa ao APK se
format estrito, analyzer, widget/unit tests, ZIP nativo, contrato LAN e
compilação Android passarem. Falha retém evidência de source, nunca
publica APK. Verificação do APK real exige pacote/label/versionCode/
versionName/SDK/ABI, assinatura debug válida, permissões LAN estritas,
câmera opcional, nenhum componente exportado além da MainActivity,
backup desabilitado/exclusões XML reais, cleartext=false e debug=false.
Artefatos isolados de teste com retenção de sete dias, não release/tag.
Workflow oficial existente byte a byte não alterado.

Roteiro físico nos dois aparelhos (primeiro dados fictícios):
1. Instalar .teste.shared lado a lado, perfil/datas reais ou exemplos
   locais; confirmar QR/código em mesma rede, cancelar código incorreto.
   Nenhum fallback para QR v1.
2. Cada um autoriza categorias escolhidas uma vez, escolhe revelar
   respostas novas e confirma nome/datas atuais explicitamente. Campos
   pessoais opcionais/histórico antigo ficam privados. Nome do par real
   aparece no quadro se autorizado; datas do par não sobrescrevem local.
3. Salvar humor, novo evento/registro íntimo, pergunta, memória, plano,
   lista e presente sem botão por evento; olhar projeções de autoria.
   Pergunta diária sorteada estável nos dois com a mesma edição/pool;
   uma resposta sozinha fica no cofre, as duas revelam a edição exata.
4. Reiniciar/bloquear e abrir os dois, retomar na mesma rede conhecida;
   editar/criar enquanto par desconectado, conferir pendências e envio
   após autenticação. Novo QR pode ser necessário se IP/rede mudou;
   não funciona longe via internet/servidor.
5. Revogar categoria/política, editar/excluir item, trocar vínculo;
   antigas pendências não ressurgem. Dados pessoais ficam preservados;
   dados já recebidos pelo par não podem ser recolhidos. Biometria
   automática uma vez, cancelamento manual, câmera negada/voltar.
6. Tela 320 dp/texto 2x, teclado, calendário distingue meu registro/par,
   eventos e atualização de conteúdo com mesma contagem após leitura
   local (~3 s), saída/reentrada e revogação. Backup local criptografado
   exporta pessoal, sem journal/endpoint/provenance do par.

A ativação acima é apenas a preparação de candidato separado para
revisão/autorização de um CI. Ainda sem ref, CI, APK ou publicação.

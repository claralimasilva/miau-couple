# Sincronização de vínculos de longa duração

Correções da auditoria de 01/01/2027, no mesmo PR da recuperação de humor.
Nenhuma mudança no Supabase, chaves, protocolo criptográfico ou dados pessoais.
Os dois aparelhos devem atualizar pelo APK oficial com a mesma assinatura.
Não há necessidade de recriar o vínculo ou limpar dados. Um downgrade para uma
versão anterior não é suportado depois da migração local da caixa de entrada.

## Controles recebidos fora de ordem

Uma mensagem em trânsito pode chegar depois de uma atualização de consentimento
ou de uma revelação de outra pergunta. O importador de envelopes autentica
identidade/época, aplica controles monotônicos, rejeita conflitos em revisão
igual e espera dependências futuras. Ausência de controles não relacionados
não invalida o registro. Uma mensagem comprovadamente obsoleta não restaura
autorizações, não aparece na interface e não gera recibo de aplicação, mas pode
sair da fila; mensagens com dependências ainda ausentes permanecem disponíveis.
O handshake interativo continua exigindo o estado completo e atual do par.

## Capacidade e recuperação

- A caixa de entrada ainda limita a 16 mensagens cifradas pendentes; agora
  os recibos exatos de UUID + SHA-256 usam 48 bytes, com migração atômica
  do formato MCM1 para MCM2 no mesmo arquivo e sem excluir recibos antigos.
  O orçamento de armazenamento desses recibos é 4 MiB (87.381 recibos),
  separado do limite de pendências. Não é uma janela que aceita replay antigo.
  Se o orçamento real for atingido, falha de forma explícita e mantém os dados.
- O diário cifrado conserva os 4 MiB de limite de bytes e todos os registros
  e marcadores de revisão. Os limites de leitura de contagem são derivados
  da menor entrada possível, e o Flutter aceita o mesmo intervalo. Não há
  apagamento automático de histórico para liberar espaço.
- As revelações continuam identificadas por pergunta e revisão; o orçamento
  específico de controles de 2 MiB é dividido em páginas de até 192 KiB quando
  necessário. Cada envelope usa os limites já existentes do transporte. O
  controle pertinente acompanha uma resposta, e páginas independentes
  mantêm IDs e bytes estáveis nas retentativas.
- A intenção automática é única e durável no cofre cifrado. Ao validar uma
  nova intenção, simula-se a compactação de recibos; apenas depois de gravar
  a intenção e seu resultado de forma atômica o diário conserva o recibo
  necessário para recuperar essa intenção. Uma intenção comprometida antes de
  o cofre ser limpo continua idempotente, mesmo com consentimento revogado.
  O histórico legado pode ser lido e compactado sem perder o recibo necessário.

Esses limites de bytes protegem armazenamento e memória em um telefone, não
são promessa de armazenamento ilimitado. Se um orçamento real se esgotar,
preservar o cofre e o vínculo, parar a operação e mostrar o problema; não apagar
dados, ampliar permissões ou recriar pareamento automaticamente.

## Regressão sintética

`scripts/test-native-lan.sh`: 16 mensagens obsoletas e entrega nova;
controles de outra pergunta fora de ordem; migração de 4.096 recibos de caixa
de entrada com pendência cifrada, deduplicação após reinício, conflito e falha
de gravação; 1.025 registros do par e nova entrega após revogação; 1.000
revelações e troca de páginas autenticadas; 4.097 salvamentos automáticos
com ida e volta do codec, recuperação após falha e conflito de identidade.
Os testes usam exclusivamente certificados temporários e conteúdo fictício.

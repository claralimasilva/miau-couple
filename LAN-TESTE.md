# Miau Couple: vínculo local por QR (primeiro piloto)

Este candidato é uma etapa isolada para dois aparelhos Android abertos e desbloqueados, na mesma rede Wi-Fi privada IPv4. Não é sincronização pela internet nem entrega de notificações com o aplicativo fechado.

## Fluxo

1. Abra **Meu par** no início, em ambos os aparelhos. Um mostra seu QR; o outro lê com a câmera integrada (ou cola o código).
2. O QR contém somente versão do protocolo, endereço IPv4 privado/porta, impressão digital SHA-256 do certificado público e um identificador de convite. O convite é consumido na primeira conexão e expira em dois minutos. Não contém humor, respostas, senha, segredo ou chave privada.
3. Compare o código de dez caracteres hexadecimais nos dois aparelhos e confirme nos dois. Se for diferente, cancele. O botão envia ao Android o token opaco da tentativa e o código exato que estava exibido; um toque atrasado ou código diferente é recusado. A confirmação associa as identidades e a época do vínculo.
4. Registre seu humor normalmente. Somente ao tocar **Compartilhar meu humor** essa emoção é salva na fila cifrada. Na conexão, é enviada e retirada da fila somente após confirmação de recebimento persistido. O outro aparelho exibe o último humor recebido e a data/hora local de recebimento.
5. A desconexão preserva o último humor recebido e o último envio pendente. Reconectar requer novo QR e comparação de código. A fila guarda a emoção mais recente escolhida explicitamente; não é um histórico remoto. Remover o vínculo elimina a fila e a cópia do humor recebido neste aparelho, preservando todos os registros pessoais. O outro aparelho precisa remover o vínculo antigo antes de criar outro; não há revogação remota com o aparelho desconectado.

## Segurança e limites

- A rede é escolhida de uma interface Wi-Fi privada direta; só há conexão com endereço IPv4 da mesma sub-rede. Não há DNS, descoberta em massa, relay, backend, conta, eventos analíticos, serviço em background ou retry automático após desconexão.
- TLS 1.3 mútuo usa o provedor do Android, certificado EC local e chave privada não exportável no AndroidKeyStore. O cliente verifica o pin do QR e, após vínculo, ambos verificam o pin persistido. O servidor permite um certificado próprio desconhecido apenas durante convite novo, antes de confirmação humana e sem transferir conteúdo. O código de comparação deriva de SHA-256 de ambos os certificados e nonces por sessão (40 bits de comparação física; não é uma senha). Sem fallback TLS/criptografia manual.
- A época UUID do vínculo e as sequências delimitadas impedem reutilização de registros retirados, regressão e duplicatas. A confirmação de leitura é consequência de gravação atômica autenticada. Falha no meio do pareamento pode exigir remover o vínculo nos dois dispositivos; nunca há reativação silenciosa.
- Estado de vínculo, fila e último humor são armazenados em arquivo separado no diretório privado sem backup, cifrado com a chave temporária do cofre e domínio AAD diferente. O exportador de dados pessoais não lê esse arquivo. Nenhum payload de perguntas, memória, lista, presente, histórico íntimo, nome ou snapshot completo é aceito.
- Bloqueio, pausa ou destruição da Activity encerram sockets e scanner. O scanner ZXing Android Embedded 4.3.0 (com.journeyapps:zxing-android-embedded) usa leitura QR local; a Activity de captura não utilizada é removida do manifesto. A câmera é opcional e solicitada só ao tocar em Ler QR; colar o código é alternativa. A permissão INTERNET possibilita sockets LAN, ACCESS_NETWORK_STATE confirma a interface, CAMERA para leitura explícita. O manifesto mantém cleartext e backup desativados, e verificação do APK recusa permissões imprevistas.
- O aviso de humor recebido é dentro do app enquanto desbloqueado. Não há notificações remotas nem manutenção de conexão no segundo plano. Perguntas continuam locais nesta etapa.

## QA e prova física ainda necessária

O script scripts/test-native-lan.sh usa certificados EC fictícios gerados localmente, TLS 1.3 loopback, pin correto/incorreto, o mesmo handshake de convite e confirmação humana usado por LanSession, estado/ACK, replay, mudança de época, token/código obsoletos, expiração, cancelamento e revogação, e rejeição de humor antecipado. Não usa chaves ou dados reais. Os testes Flutter usam ponte e cofre fictícios, inclusive dois cartões em 320 dp com texto 2×. A validação real ainda exige dois aparelhos Android e dados sintéticos, testar leitura QR/permite-negar câmera, fechar o app, cancelar código, troca de Wi-Fi, perda de conexão, reabertura da fila, exclusão do vínculo e preservar o cofre. A compatibilidade do provedor TLS com AndroidKeyStore e do scanner com a view Flutter precisa dessa prova; este candidato não é uma afirmação de funcionamento físico.

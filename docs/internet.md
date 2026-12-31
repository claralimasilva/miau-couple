# Sincronização pela internet no APK de teste

Use a mesma versão .teste.shared nos dois celulares e dados fictícios.

1. Instale a mesma versão nos dois celulares, cada um com acesso à internet. Um pode usar dados móveis e o outro Wi-Fi. No primeiro, preencha seu perfil, escolha Criar nosso espaço, informe as datas e gere o QR ou envie o link de convite (`miau-duo://conectar/...`).
2. No segundo, toque em **Entrar com QR ou link** logo na tela inicial (ou abra o link recebido) e leia o QR ou cole o link/mensagem em até dois minutos. Comparem os códigos antes de confirmar nos dois celulares. Depois de confirmar o vínculo, a segunda pessoa cria o próprio perfil antes de entrar no app. A primeira confirmação mútua ativa a sincronização pela internet. Confira o nome, as datas e os contadores no celular convidado. Revogar Datas deve retirar a exibição recebida, preservando datas locais. Teste também um convite expirado, uma segunda leitura e uma interrupção antes de confirmar.
3. Mantenha um celular no Wi-Fi e passe o outro para os dados móveis. Feche a tela do destinatário, registre um humor novo no remetente e confira o aviso genérico. Toque no aviso e desbloqueie. Confira se o registro correto aparece sozinho. Repita com uma edição de memória e com um registro removido antes de abrir o aviso. Verifique a saída da fila no remetente após a confirmação de aplicação.
4. Repita com o destinatário offline, depois reconecte. Verifique a ausência de duplicação. Teste a revogação antes da importação, a pausa, a opção Parar e a reabertura após o Android encerrar o serviço.
5. Para refazer um vínculo, gere um QR ou link novo. O app mantém a identificação do par e exige confirmação nos dois aparelhos. A opção de rede local continua disponível para vínculos antigos com endereço local salvo.

## Funcionamento e limites

O QR e o link de convite (`miau-duo://conectar/<pin>/<id>/<room>`) contêm um identificador aleatório, a impressão digital do certificado e um convite temporário. O servidor aceita um único convidado e retransmite os registros TLS 1.3. O identificador do convite só é enviado dentro do canal autenticado. O acesso expira após dois minutos, com limpeza agendada a cada minuto. A confirmação por TLS vincula as chaves públicas e troca identificadores aleatórios de 256 bits, um por direção. A escolha de usar internet é individual. O serviço Android recebe apenas envelopes assinados e cifrados, credenciais de transporte e chaves públicas. A chave privada de abertura permanece protegida no cofre. A preferência de retomada vale apenas para o vínculo atual e é desativada ao parar a sincronização.

O Supabase recebe metadados de rede, horário, tamanho e identificadores técnicos do envelope. A fila ativa guarda o pacote até o destinatário confirmar a gravação local ou até completar 48 horas. Depois da gravação, resta um resumo para reconhecer reenvios. A consulta exclui expirados imediatamente, novas gravações limpam vencidos antes de validar a cota global e uma tarefa remove as linhas vencidas a cada dez minutos. A retenção operacional de logs e backups do provedor é separada. Uma nova tentativa de envio pode voltar à fila enquanto a alteração continuar autorizada. Parar tenta retirar envios pendentes e não recupera cópias já entregues.

Com o app aberto, as consultas pela internet passam de 2 para 6 e depois 15 segundos sem novidades. Uma nova entrega retoma o intervalo curto. Na rede local o intervalo varia de 1 a 6 segundos. Após fechar, uma janela curta conclui envios e o JobScheduler solicita verificações periódicas no menor intervalo permitido pelo Android. As verificações podem demorar mais de 15 minutos. A fila cifrada de internet fica disponível para a tarefa agendada mesmo se o processo terminar. O modo local depende de ambos os aparelhos estarem ativos no mesmo Wi-Fi. O próximo desbloqueio retoma a consulta rápida. O aviso não expõe o conteúdo. A confirmação de entrega do registro depende da importação após desbloqueio.

O piloto limita a fila a 32 envelopes por direção, 4096 linhas e 16 MiB de conteúdo no total. O aplicativo usa a chave publicável do projeto. A API não permite listar caixas e exige a capacidade aleatória para cada operação. Como não há contas, terceiros podem criar suas próprias caixas e esgotar a cota. Antes de distribuição pública, revisar limites por origem, uso, custos e proteção contra abuso.

## Agenda e uso real

Em Calendário, conecte uma agenda Google sincronizada no Android. Os compromissos aparecem na lista do mês. Você pode escolher se quer enviar eventos do Google ao seu par ou salvar os do casal no Google, sempre respeitando a autorização de eventos do casal. Alterações e exclusões posteriores são independentes. Desconectar remove a seleção e a visualização, preservando as cópias já criadas.

Verifique uma ocorrência recorrente e um compromisso à noite no horário local. Confira as comemorações dos dois tipos em Casamento, inclusive datas no fim do mês. Abra a ajuda no cabeçalho com fonte ampliada. Volte a Memórias depois de trocar de aba e confira a atualização após uma edição ou revogação no outro aparelho.

Para comparar o consumo, use os mesmos aparelhos, rede e duração com a sincronização ligada e desligada. Separe a medição com o app aberto da medição com a tela apagada. Registre tráfego, tempo de CPU, bateria e atrasos de entrega.

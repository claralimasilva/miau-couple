# Sincronização pela internet no APK de teste

Use a mesma versão .teste.shared nos dois celulares e dados fictícios.

1. Com os aparelhos no mesmo Wi-Fi, mostre o QR em um deles, leia no outro e compare o código. Confirme nos dois e aguarde a conexão. Para um vínculo antigo sem chaves de internet, repita o QR sem remover o vínculo.
2. Em Nós → Conexão e privacidade, toque em Ativar sincronização → Usar internet em cada aparelho. Permita os avisos. Confira se as 12 categorias já aparecem ativas nos dois aparelhos. Desative uma categoria e confirme que um novo QR preserva essa escolha.
3. Mantenha um celular no Wi-Fi e passe o outro para os dados móveis. Feche a tela do destinatário, registre um humor novo no remetente e confira o aviso genérico. Toque no aviso e desbloqueie. Confira se o registro correto aparece sozinho. Repita com uma edição de memória e com um registro removido antes de abrir o aviso. Verifique a saída da fila no remetente após a confirmação de aplicação.
4. Repita com o destinatário offline, depois reconecte. Verifique a ausência de duplicação. Teste a revogação antes da importação, a pausa, a opção Parar e a reabertura após o Android encerrar o serviço.
5. Para testar sem servidor, use Só neste Wi-Fi nos dois celulares. A conexão local pode continuar enquanto ambos estiverem na mesma rede e com os apps abertos.

## Funcionamento e limites

A confirmação local por TLS vincula as chaves públicas e troca identificadores aleatórios de 256 bits, um por direção. A escolha de usar internet é individual. O serviço Android recebe apenas envelopes assinados e cifrados, credenciais de transporte e chaves públicas. A chave privada de abertura permanece protegida no cofre. A preferência de retomada vale apenas para o vínculo atual e é desativada ao parar a sincronização.

O Supabase recebe metadados de rede, horário, tamanho e identificadores técnicos do envelope. A fila ativa guarda o pacote até o destinatário confirmar a gravação local ou até completar 48 horas. Depois da gravação, resta um resumo para reconhecer reenvios. A consulta exclui expirados imediatamente e uma tarefa remove as linhas vencidas a cada dez minutos. A retenção operacional de logs e backups do provedor é separada. Uma nova tentativa de envio pode voltar à fila enquanto a alteração continuar autorizada. Parar tenta retirar envios pendentes e não recupera cópias já entregues.

Com o app aberto, as consultas pela internet passam de 2 para 6 e depois 15 segundos sem novidades. Uma nova entrega retoma o intervalo curto. Na rede local o intervalo varia de 1 a 6 segundos. Após fechar, uma janela curta conclui envios e o JobScheduler solicita verificações periódicas no menor intervalo permitido pelo Android. As verificações podem demorar mais de 15 minutos. A fila cifrada de internet fica disponível para a tarefa agendada mesmo se o processo terminar. O modo local depende de ambos os aparelhos estarem ativos no mesmo Wi-Fi. O próximo desbloqueio retoma a consulta rápida. O aviso não expõe o conteúdo. A confirmação de entrega do registro depende da importação após desbloqueio.

O piloto limita a fila a 32 envelopes por direção, 4096 linhas e 16 MiB de conteúdo no total. O aplicativo usa a chave publicável do projeto. A API não permite listar caixas e exige a capacidade aleatória para cada operação. Como não há contas, terceiros podem criar suas próprias caixas e esgotar a cota. Antes de distribuição pública, revisar limites por origem, uso, custos e proteção contra abuso.

## Agenda e uso real

Em Calendário, conecte uma agenda Google sincronizada no Android. Os compromissos aparecem só neste aparelho. O botão de importar abre uma cópia editável do título para o dia escolhido. Salvar segue a autorização de eventos do casal. Nas opções de um evento próprio, confirme a cópia do título e da nota para a agenda como evento de dia inteiro. Alterações e exclusões posteriores são independentes. Desconectar remove a seleção e a visualização, preservando as cópias já criadas.

Verifique uma ocorrência recorrente e um compromisso à noite no horário local. Confira as comemorações dos dois tipos em Casamento, inclusive datas no fim do mês. Abra a ajuda no cabeçalho com fonte ampliada. Volte a Memórias depois de trocar de aba e confira a atualização após uma edição ou revogação no outro aparelho.

Para comparar o consumo, use os mesmos aparelhos, rede e duração com a sincronização ligada e desligada. Separe a medição com o app aberto da medição com a tela apagada. Registre tráfego, tempo de CPU, bateria e atrasos de entrega.

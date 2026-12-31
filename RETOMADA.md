# Retomada do Miau Couple Android

Este checkout contém o MVP Flutter individual, o ícone adaptativo oficial e os ajustes de interface feitos durante a QA. A base local foi `4f18327d3519`. O APK continua pendente.

## Último resultado da QA

Os três testes de modelo passaram. As três falhas restantes estão em `test/widget_test.dart`.

| Fluxo | O que a última execução mostrou |
| --- | --- |
| 320 dp, fonte ampliada, calendário | A contagem de quatro dias, o botão acessível de bloqueio, a troca de tema e o registro no calendário passaram pelas asserções. A verificação final falhou com `A SemanticsHandle was active at the end of the test`. O descarte em `addTearDown` ocorre depois da verificação do Flutter; ajustar o ciclo de vida no corpo de cada teste. |
| Perguntas offline | A falha de gravação deixou o texto intacto e a tentativa seguinte persistiu a pergunta. Após fechar o editor, o teste falhou com `Bad state: No element` ao localizar o campo de busca. Verificar a página abrigada pelo scroll e a posição do cabeçalho após fechar o editor. |
| Exportação e segundo plano | O toque chegou ao botão após rolar, a confirmação explícita ocorreu e o cofre de teste fechou. O teste não encontrou `Desbloquear` enquanto o ciclo de vida ainda estava em `hidden`. Verificar a tela após `resumed` e continuar verificando o fechamento do cofre em `hidden`. |

O código do cofre, a exclusão do backup automático e a confirmação de exportação foram preservados. O teste Java do ZIP AES-256 existe em `test/native/BackupArchiveTest.java` e ficou pendente na última rodada. Os recursos do ícone adaptativo e das cinco densidades foram compilados e vinculados com AAPT2.

Para retomar, use Flutter 3.50.2, JDK 21 e Android SDK 36. Após corrigir as falhas, execute `flutter test`. Se passar, o comando para o APK isolado é `flutter build apk --release --target-platform android-arm64`. O pacote é `br.com.miauapps.miau_couple.teste`, requer Android 11+ e usa assinatura local de teste. Valide também o desbloqueio e a exportação em um aparelho Android.

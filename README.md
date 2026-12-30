# Miau Couple para Android

MVP individual em português, baseado na prévia aprovada. A instalação de teste usa `br.com.miauapps.miau_couple.teste` e Android 11 ou posterior. Configure no Android um PIN, padrão ou senha de tela antes de abrir o cofre. A biometria forte pode ser usada quando disponível.

## Como abrir uma cópia exportada

Em **Nós → Seus dados**, gere uma cópia e guarde o código exibido separado do arquivo. Escolha o destino no seletor do Android. O ZIP usa AES-256 via Zip4j e contém o arquivo `miau-couple.json`. Use o código com um leitor de ZIP compatível com AES. Esta versão permite exportar e consultar a cópia fora do app. A restauração dentro do app fica para uma etapa posterior.

## Código e verificações

- Flutter 3.50.2, JDK 21 e Android SDK 36. Use `flutter pub get`, `flutter test` e `flutter build apk --release` a partir desta pasta. O APK usa uma assinatura local de teste.
- O Android abre o cofre após a autenticação do sistema. Uma chave de envelopamento protegida pelo Keystore abre a chave de dados da sessão. Os arquivos locais são cifrados com AES-GCM e gravados atomicamente no diretório excluído de backup. Ao ir para segundo plano, a interface fecha o cofre.
- A base de perguntas é embarcada. A navegação, os registros e a exportação funcionam sem conexão. As interfaces de pareamento, sinalização, consentimento e entrega futura ficam em `lib/partner_contract.dart`.
- Os mascotes foram fornecidos em `Miau-Couple.zip`. As emoções, Quicksand e Nunito vieram do Miauboxd. As licenças das fontes acompanham os assets.

Desenvolvido por Clara Cavalcante.

# Miau Couple para Android

Miau Couple em português, baseado na prévia aprovada, para Android 11 ou posterior. A instalação de teste usa `br.com.miauapps.miau_couple.teste`. Configure no Android um PIN, padrão ou senha de tela antes de abrir o cofre. A biometria forte pode ser usada quando disponível.

## APK oficial e APK de teste

O APK oficial terá o identificador estável `br.com.miauapps.miau_couple`, nome Miau Couple e assinatura permanente. A versão de teste (`.teste`) continua separada, com seu próprio cofre e chave do Android. Instalar o APK oficial não copia nem exclui os dados da instalação de teste.

A primeira publicação está prevista para `miau-couple-v0.1.0` (versionCode 1), após aprovação dos testes do pareamento por QR. O workflow **Official Android release** só aceita execução manual na main. Primeiro roda QA e gera o APK oficial sem assinatura, com permissão de leitura. Depois, o ambiente protegido de release deve autorizar a assinatura por apksigner de um artefato identificado por digest, sem disponibilizar a chave ao Gradle. O terceiro job verifica novamente assinatura, identidade e digest, cria uma tag apenas se inexistente e confere main/tag e assets do rascunho antes da publicação. Não há substituição automática de tags ou releases; uma falha após criar a tag ou rascunho requer revisão manual. Não distribua o APK de teste como oficial. O download só ficará disponível no GitHub Releases após a publicação verificada; não há atualização automática nesta etapa.

## Como abrir uma cópia exportada

Em **Nós → Seus dados**, gere uma cópia e guarde o código exibido separado do arquivo. Escolha o destino no seletor do Android. O ZIP usa AES-256 via Zip4j e contém o arquivo `miau-couple.json`. Use o código com um leitor de ZIP compatível com AES. Esta versão permite exportar e consultar a cópia fora do app. A restauração dentro do app fica para uma etapa posterior.

## Código e verificações

- Flutter 3.50.2, JDK 21 e Android SDK 36. Use `flutter pub get`, `flutter test` e `flutter build apk --release` a partir desta pasta. O comando padrão gera apenas o APK de teste, com assinatura local de teste. A chave oficial não é necessária para desenvolvimento.
- O Android abre o cofre após a autenticação do sistema. Uma chave de envelopamento protegida pelo Keystore abre a chave de dados da sessão. Os arquivos locais são cifrados com AES-GCM e gravados atomicamente no diretório excluído de backup. Ao ir para segundo plano, a interface fecha o cofre.
- A base de perguntas é embarcada. A navegação, os registros e a exportação funcionam sem conexão. O pareamento em beta usa a rede Wi-Fi local explicitamente selecionada, QR e TLS autenticado, com confirmação dos dois aparelhos. A câmera é opcional. O APK isolado de teste permite ativar a sincronização pela internet após confirmar o QR. Consulte [o roteiro de teste](docs/internet.md). Ainda falta validar em dois celulares.
- Os mascotes foram fornecidos em `Miau-Couple.zip`. As emoções, Quicksand e Nunito vieram do Miauboxd. As licenças das fontes acompanham os assets.

Desenvolvido por Clara Cavalcante.

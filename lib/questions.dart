class Question {
  const Question(this.id, this.theme, this.text);

  final String id;
  final String theme;
  final String text;
}

const topics = <String, List<String>>{
  'Descobertas': [
    'Qual detalhe de um dia comum te faz sentir que está em casa?',
    'Que assunto você adoraria me explicar com calma?',
    'Qual gosto seu mudou depois que a gente se conheceu?',
    'Que hábito seu tem uma história que ainda não ouvi?',
    'Qual pequeno risco recente valeu a pena para você?',
    'Que habilidade você aprenderia só pelo prazer de tentar?',
    'Em que lugar você costuma ter as melhores ideias?',
    'Qual detalhe faz você querer repetir um passeio?',
    'Que parte da sua rotina você gostaria que eu conhecesse melhor?',
    'Qual versão sua de alguns anos atrás se surpreenderia com você hoje?',
  ],
  'Carinho': [
    'Que gesto simples te dá a sensação de que eu lembrei de você no meio do dia?',
    'Como você percebe que eu estou prestando atenção de verdade?',
    'Quando foi gostoso receber carinho sem precisar pedir?',
    'O que te ajuda a dizer que prefere um tempo a sós?',
    'Que jeito de agradecer combina mais com você?',
    'Em que momento um elogio te alcança com mais facilidade?',
    'Como eu posso te acolher quando faltam palavras?',
    'Qual gesto de cuidado você gostaria de receber numa semana corrida?',
    'Que detalhe transforma um abraço num abraço especial para você?',
    'Como você gosta de celebrar uma conquista pequena?',
  ],
  'Namoro': [
    'Qual lembrança do começo do namoro você contaria numa viagem longa?',
    'Como seria um encontro de duas horas que cabe no nosso orçamento?',
    'Que hábito de antes do namoro você quer continuar cultivando?',
    'Que conversa sobre nossos próximos passos vale marcar com calma?',
    'Que lugar perto de casa seria bom para um próximo encontro?',
    'Que novo ritual de despedida teria a nossa cara?',
    'Qual passeio seria divertido mesmo se o plano principal desse errado?',
    'Como podemos combinar a visita a pessoas queridas respeitando nossos ritmos?',
    'Que surpresa simples você toparia receber em um encontro?',
    'Que coisa a gente já faz no namoro e você quer levar para os próximos anos?',
  ],
  'Casamento': [
    'Que costume da nossa vida a dois no casamento merece mais espaço na semana?',
    'Qual tarefa cotidiana ficaria mais leve com um novo combinado?',
    'Como queremos cuidar dos momentos a sós quando a casa está cheia?',
    'Que conversa sobre dinheiro seria mais fácil com horário e pauta combinados?',
    'O que você gostaria de fazer juntos no próximo aniversário de casamento?',
    'Que responsabilidade pouco visível você gostaria de conversar sobre?',
    'Que cantinho da casa teria um uso melhor se decidíssemos em conjunto?',
    'Que acordo sobre visitas funciona bem e merece continuar?',
    'Qual mudança tornaria nossa semana mais respirável?',
    'Qual aprendizado do nosso casamento vale guardar para o futuro?',
  ],
  'Memórias': [
    'Que conversa nossa você gostaria de ouvir de novo?',
    'Qual cheiro te transporta para um momento que vivemos juntos?',
    'Que lembrança engraçada parecia um desastre na hora?',
    'Qual foto nossa tem uma história melhor do que a imagem?',
    'Que passeio simples virou uma lembrança importante?',
    'Que música faz você lembrar de um dia específico com a gente?',
    'Qual comida lembra um lugar ou uma pessoa que conhecemos juntos?',
    'Que dia te fez perceber que podia contar comigo?',
    'Qual lembrança você colocaria numa caixa para abrir daqui a cinco anos?',
    'Que momento bonito passou sem foto e você ainda lembra bem?',
  ],
  'Dia a dia': [
    'Como eu percebo que você precisa de uma pausa no meio de uma tarefa?',
    'Que parte do fim de semana você gosta de deixar sem planos?',
    'O que deixa uma manhã compartilhada mais tranquila?',
    'Que decisão repetida ficaria mais leve com um combinado simples?',
    'Como prefere combinar horários quando a semana muda de repente?',
    'Qual refeição do dia você mais gosta de dividir comigo?',
    'Quando é melhor conversar sobre os planos da semana?',
    'Que parte do seu descanso você quer proteger com mais cuidado?',
    'Qual hábito digital vale pausar quando estamos juntos?',
    'Que plano curto cabe num dia em que os dois têm pouca energia?',
  ],
  'Planos': [
    'Qual plano pequeno daria para começar ainda neste mês?',
    'Que destino escolheríamos para uma viagem sem pressa?',
    'Que tradição nossa você gostaria de inventar?',
    'Como a gente pode guardar dinheiro para uma experiência que valha a espera?',
    'O que você gostaria de saber fazer comigo no ano que vem?',
    'Que plano antigo merece voltar à conversa?',
    'Que parte de um objetivo seu você gostaria que eu acompanhasse?',
    'Qual ideia de passeio você guardaria para uma tarde de chuva?',
    'Como você imagina um mês com mais tempo de qualidade?',
    'Que primeiro passo caberia hoje num sonho que parece distante?',
  ],
  'Conversas e limites': [
    'Que frase ajuda quando precisamos interromper uma conversa e retomá-la depois?',
    'Qual assunto fica mais fácil de conversar caminhando?',
    'O que ajuda você a sentir que sua opinião foi ouvida durante uma discordância?',
    'Como a gente pode perguntar antes de compartilhar uma história pessoal?',
    'Que tipo de ajuda você prefere pedir de forma explícita?',
    'Que sinal indica que é um bom momento para falar de algo difícil?',
    'Que combinado protege melhor o tempo que você dedica a si?',
    'Como podemos avisar que planos mudaram sem deixar a outra pessoa adivinhar?',
    'Que limite ficou mais claro para você com o tempo?',
    'Como seria uma boa forma de retomar a conversa depois de um mal-entendido?',
  ],
  'Brincadeiras': [
    'Que cena cotidiana nossa renderia um episódio de comédia?',
    'Qual seria o prêmio da competição mais boba que poderíamos inventar?',
    'Como seria um cardápio com três pratos inspirados nas nossas histórias?',
    'Que objeto da casa escolheria como mascote secundário da gente?',
    'Que passatempo você toparia experimentar mesmo sem levar jeito?',
    'Qual personagem fictício convidaria para um jantar com a gente?',
    'Que título você daria ao filme de um dia recente nosso?',
    'Que tema escolheria para uma noite de jogos improvisada?',
    'Qual seria a regra principal de um jogo criado por nós?',
    'Como montaríamos um piquenique com o que já temos em casa?',
  ],
  'Intimidade e confiança': [
    'Que tipo de proximidade te deixa à vontade depois de um dia cansativo?',
    'Como você prefere sinalizar que está confortável em conversar sobre intimidade?',
    'Qual atmosfera favorece um tempo de conexão para você?',
    'O que facilita dizer sim, não ou agora não sem constrangimento?',
    'Que forma de afeto você gosta de combinar com antecedência?',
    'Como podemos respeitar ritmos diferentes num mesmo dia?',
    'O que faz uma conversa delicada parecer segura para você?',
    'Como prefere receber um pedido de atenção quando está concentrado em outra coisa?',
    'Que demonstração de confiança ganhou significado com o tempo?',
    'Como podemos perguntar o que está bom e o que vale mudar?',
  ],
};

final builtInQuestions = List<Question>.unmodifiable([
  for (final (topicIndex, topic) in topics.entries.indexed)
    for (final (index, text) in topic.value.indexed)
      Question('base-${topicIndex * 10 + index + 1}', topic.key, text),
]);

String normalizeSearch(String value) {
  const accents = {
    'á': 'a',
    'à': 'a',
    'ã': 'a',
    'â': 'a',
    'ä': 'a',
    'é': 'e',
    'ê': 'e',
    'í': 'i',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ú': 'u',
    'ü': 'u',
    'ç': 'c',
  };
  return value
      .toLowerCase()
      .trim()
      .split('')
      .map((c) => accents[c] ?? c)
      .join();
}

Iterable<Question> searchQuestions(
  Iterable<Question> questions, {
  required String query,
  String? theme,
}) {
  final words = normalizeSearch(query).split(RegExp(r'\s+'));
  return questions.where((question) {
    final indexed = normalizeSearch('${question.text} ${question.theme}');
    return (theme == null || question.theme == theme) &&
        words.every(indexed.contains);
  });
}

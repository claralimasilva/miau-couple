// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'brand.dart';
import 'page_help.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

import 'lan_link.dart';
import 'lan_panel.dart';
import 'model.dart';
import 'civil_date_picker.dart';

typedef WelcomeSave =
    Future<bool> Function(void Function(CoupleData), {bool inlineError});

class LocalProfileDraft {
  LocalProfileDraft(LocalProfile profile)
    : name = TextEditingController(text: profile.name),
      pronouns = TextEditingController(text: profile.pronouns),
      gender = TextEditingController(text: profile.gender),
      orientation = TextEditingController(text: profile.orientation);

  final TextEditingController name;
  final TextEditingController pronouns;
  final TextEditingController gender;
  final TextEditingController orientation;
  final pronounFocus = FocusNode();
  final genderFocus = FocusNode();
  final orientationFocus = FocusNode();

  LocalProfile get profile => LocalProfile(
    name: name.text.trim(),
    pronouns: pronouns.text.trim(),
    gender: gender.text.trim(),
    orientation: orientation.text.trim(),
  );

  void dispose() {
    name.dispose();
    pronouns.dispose();
    gender.dispose();
    orientation.dispose();
    pronounFocus.dispose();
    genderFocus.dispose();
    orientationFocus.dispose();
  }
}

class PrivacyNote extends StatelessWidget {
  const PrivacyNote({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(text, style: TextStyle(color: colors.onSecondaryContainer)),
    );
  }
}

class LocalProfileFields extends StatelessWidget {
  const LocalProfileFields({
    super.key,
    required this.draft,
    required this.enabled,
  });
  final LocalProfileDraft draft;
  final bool enabled;

  Widget field(
    String id,
    String label,
    String hint,
    TextEditingController controller, {
    FocusNode? focus,
    List<String> suggestions = const [],
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Semantics(
          label: label,
          child: TextField(
            key: ValueKey('local-profile:$id'),
            controller: controller,
            focusNode: focus,
            enabled: enabled,
            maxLength: LocalProfile.maxLength,
            maxLines: 1,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              hintText: hint,
              counterText: '',
              suffixIcon: suggestions.isEmpty
                  ? null
                  : PopupMenuButton<String>(
                      enabled: enabled,
                      tooltip: 'Escolher $label',
                      icon: const Icon(Icons.keyboard_arrow_down),
                      onSelected: (value) {
                        if (value == 'skip') {
                          controller.clear();
                          focus?.unfocus();
                        } else if (value == 'write') {
                          focus?.requestFocus();
                        } else {
                          controller.text = value;
                          focus?.unfocus();
                        }
                      },
                      itemBuilder: (_) => [
                        for (final suggestion in suggestions)
                          PopupMenuItem(
                            value: suggestion,
                            child: Text(suggestion),
                          ),
                        const PopupMenuItem(
                          value: 'write',
                          child: Text('Escrever com minhas palavras'),
                        ),
                        const PopupMenuItem(
                          value: 'skip',
                          child: Text('Prefiro não informar'),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      field(
        'name',
        'Seu nome ou apelido (opcional)',
        'Como podemos chamar você?',
        draft.name,
      ),
      field(
        'pronouns',
        'Pronomes (opcional)',
        'Ex.: ela/dela, ele/dele, elu/delu',
        draft.pronouns,
        focus: draft.pronounFocus,
        suggestions: const [
          'ela/dela',
          'ele/dele',
          'elu/delu',
          'Qualquer pronome',
        ],
      ),
      field(
        'gender',
        'Gênero (opcional)',
        'Como você se identifica?',
        draft.gender,
        focus: draft.genderFocus,
        suggestions: const [
          'Mulher',
          'Homem',
          'Não binário',
          'Gênero fluido',
          'Agênero',
        ],
      ),
      field(
        'orientation',
        'Orientação sexual (opcional)',
        'Escolher ou escrever',
        draft.orientation,
        focus: draft.orientationFocus,
        suggestions: const [
          'Heterossexual',
          'Lésbica',
          'Gay',
          'Bissexual',
          'Pansexual',
          'Assexual',
          'Queer',
        ],
      ),
      const PrivacyNote(
        text:
            'Informações opcionais. Escreva com suas palavras ou escolha “Prefiro não informar”. Ficam no seu cofre neste aparelho.',
      ),
    ],
  );
}

class EditLocalProfile extends StatefulWidget {
  const EditLocalProfile({
    super.key,
    required this.profile,
    required this.save,
  });
  final LocalProfile profile;
  final Future<bool> Function(LocalProfile) save;

  @override
  State<EditLocalProfile> createState() => _EditLocalProfileState();
}

class _EditLocalProfileState extends State<EditLocalProfile> {
  late final draft = LocalProfileDraft(widget.profile);
  bool busy = false;
  String? error;

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    final profile = draft.profile;
    if (!profile.isValid) {
      setState(() => error = 'Confira os campos: texto longo ou inválido.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    bool ok;
    try {
      ok = await widget.save(profile);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      busy = false;
      error = 'Não foi possível salvar. Seus campos continuam aqui.';
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Meu perfil', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16),
            LocalProfileFields(draft: draft, enabled: !busy),
            if (error != null) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: busy ? null : submit,
              child: Text(busy ? 'Salvando…' : 'Salvar meu perfil'),
            ),
            const SizedBox(height:12),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
          ],
        ),
      ),
    ),
  );
}

class WelcomeFlow extends StatefulWidget {
  const WelcomeFlow({
    super.key,
    required this.data,
    required this.saving,
    required this.save,
    required this.clock,
    required this.lock,
    required this.lanAvailable,
    this.sharedMode = false,
    required this.lanBusy,
    required this.lanStatus,
    required this.openLan,
  });

  final CoupleData data;
  final bool saving;
  final WelcomeSave save;
  final DateTime Function() clock;
  final Future<void> Function() lock;
  final bool lanAvailable;
  final bool sharedMode;
  final bool lanBusy;
  final ValueListenable<LanStatus> lanStatus;
  final Future<void> Function(LanPanelLaunch) openLan;

  @override
  State<WelcomeFlow> createState() => _WelcomeFlowState();
}

class _WelcomeFlowState extends State<WelcomeFlow> {
  late WelcomeStep step = widget.data.welcomeStep;
  late final draft = LocalProfileDraft(widget.data.profile);
  late RelationshipMode mode = widget.data.mode;
  late bool choosingMode =
      widget.data.welcomeStep.index <= WelcomeStep.relationship.index &&
      widget.data.mode == RelationshipMode.dating &&
      widget.data.start == null &&
      widget.data.wedding == null;
  late String? start = widget.data.start;
  late String? wedding = widget.data.wedding;
  bool busy = false;
  String? error;

  bool get blocked => busy || widget.saving || widget.lanBusy;

  @override
  void didUpdateWidget(covariant WelcomeFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.welcomeStep != widget.data.welcomeStep &&
        widget.data.welcomeStep != step) {
      step = widget.data.welcomeStep;
      error = null;
    }
  }

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  void back() {
    if (blocked || step == WelcomeStep.intro) return;
    FocusScope.of(context).unfocus();
    setState(() {
      step = WelcomeStep.values[step.index - 1];
      error = null;
    });
  }

  Future<void> advance(WelcomeStep next) async {
    if (blocked) return;
    final profile = draft.profile;
    if (step == WelcomeStep.profile && !profile.isValid) {
      setState(() => error = 'Confira os campos: texto longo ou inválido.');
      return;
    }
    if (step == WelcomeStep.relationship &&
        !validRelationshipDates(start, wedding, widget.clock())) {
      setState(() => error = 'Confira as datas do relacionamento.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    final leaving = step;
    bool ok;
    try {
      ok = await widget.save((data) {
        if (leaving == WelcomeStep.profile) data.profile = profile;
        if (leaving == WelcomeStep.relationship) {
          data.mode = mode;
          data.start = start;
          data.wedding = wedding;
        }
        data.welcomeStep = next;
      }, inlineError: true);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      if (ok) {
        step = next;
      } else {
        error = 'Não foi possível salvar. Seus dados continuam aqui.';
      }
    });
  }

  Future<void> pickStart() async {
    if (blocked) return;
    final today = DateUtils.dateOnly(widget.clock());
    final marriageDate = wedding == null ? today : DateTime.parse(wedding!);
    final maximum = marriageDate.isAfter(today) ? today : marriageDate;
    final stored = start == null ? maximum : DateTime.parse(start!);
    final value = await pickCivilDate(
      context: context,
      initialDate: stored.isAfter(maximum) ? maximum : stored,
      firstDate: DateTime(1900),
      lastDate: maximum,
      helpText: 'Desde quando vocês estão juntos?',
    );
    if (value != null && mounted) {
      setState(() {
        start = dayKey(value);
        error = null;
      });
    }
  }

  Future<void> pickWedding() async {
    if (blocked || start == null) return;
    final today = DateUtils.dateOnly(widget.clock());
    final first = DateTime.parse(start!);
    if (first.isAfter(today)) {
      setState(() => error = 'Confira a data do aparelho e a data de início.');
      return;
    }
    final stored = wedding == null ? today : DateTime.parse(wedding!);
    final initial = stored.isAfter(today)
        ? today
        : (stored.isBefore(first) ? first : stored);
    final value = await pickCivilDate(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: today,
      helpText: 'Em que data vocês se casaram?',
    );
    if (value != null && mounted) {
      setState(() {
        wedding = dayKey(value);
        error = null;
      });
    }
  }

  String dateLabel(String? value, String empty, String prefix) => value == null
      ? empty
      : '$prefix ${MaterialLocalizations.of(context).formatCompactDate(DateTime.parse(value))}';

  Widget cats(double width) => Center(
    child: Image.asset(
      'assets/cats/${widget.data.cats}.png',
      width: width,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    ),
  );

  Widget heading(String title, {bool centered = false}) => Semantics(
    header: true,
    child: Text(
      title,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 30),
    ),
  );

  List<Widget> intro() => [
    const SizedBox(height: 12),
    cats(272),
    const SizedBox(height: 20),
    heading('Um cantinho só de vocês.', centered: true),
    const SizedBox(height: 12),
    const Text(
      'Momentos, emoções e planos para cuidar do relacionamento, do jeito de vocês.',
      textAlign: TextAlign.center,
    ),
    const SizedBox(height: 24),
    const PrivacyNote(
      text:
          'De vocês, para vocês. Seus dados ficam no celular. Vocês escolhem o que compartilhar.',
    ),
  ];

  List<Widget> profile() => [
    heading('Como devemos te chamar?'),
    if (widget.sharedMode)
      ValueListenableBuilder<LanStatus>(
        valueListenable: widget.lanStatus,
        builder: (context, status, _) => status.paired
            ? const Padding(
                padding: EdgeInsets.only(top: 12),
                child: PrivacyNote(
                  text:
                      'Vínculo confirmado! Crie seu perfil abaixo para entrar no $appName.',
                ),
              )
            : const SizedBox.shrink(),
      ),
    const SizedBox(height: 20),
    LocalProfileFields(draft: draft, enabled: !blocked),
  ];

  Widget modeCard(RelationshipMode item, IconData icon, String detail) {
    final colors = Theme.of(context).colorScheme;
    final selected = mode == item;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(
        color: selected ? colors.primary : colors.outlineVariant,
        width: selected ? 2 : 1,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? colors.primaryContainer : colors.surface,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: blocked
                ? null
                : () => setState(() {
                    mode = item;
                    choosingMode = false;
                  }),
            customBorder: shape,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(icon, color: colors.primary, size: 30),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.label,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(detail),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: colors.primary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> relationship() => [
    heading('A história de vocês'),
    const SizedBox(height: 20),
    if (choosingMode) ...[
      modeCard(
        RelationshipMode.dating,
        Icons.favorite_border,
        'A data em que começaram',
      ),
      modeCard(
        RelationshipMode.marriage,
        Icons.favorite,
        'Duas datas para celebrar',
      ),
      modeCard(
        RelationshipMode.together,
        Icons.people_outline,
        RelationshipMode.together.description,
      ),
    ] else ...[
      Row(
        children: [
          Expanded(
            child: Text(
              mode.label,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: blocked
                ? null
                : () => setState(() => choosingMode = true),
            child: const Text('Alterar'),
          ),
        ],
      ),

    ],
    const SizedBox(height: 12),
    const Text('Juntos desde', style: TextStyle(fontWeight: FontWeight.w700)),
    const SizedBox(height: 6),
    OutlinedButton(
      onPressed: blocked ? null : pickStart,
      child: Text(dateLabel(start, 'Definir data de início', 'Juntos desde')),
    ),
    if (mode == RelationshipMode.marriage) ...[
      const SizedBox(height: 12),
      const Text(
        'Data do casamento',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 6),
      OutlinedButton(
        onPressed: blocked || start == null ? null : pickWedding,
        child: Text(
          dateLabel(wedding, 'Definir data de casamento', 'Casamento desde'),
        ),
      ),
      if (start == null)
        const Text('Defina primeiro desde quando estão juntos.'),
    ],
    const SizedBox(height: 12),
    const Text(
      'As datas são opcionais. Você pode alterar essas informações depois.',
    ),
  ];

  List<Widget> connect() => [
    heading('Vamos conectar vocês?', centered: true),
    const SizedBox(height: 12),
    Text(
      widget.sharedMode?'Usem Wi-Fi ou dados móveis. Cada celular pode estar em uma rede diferente.':'Com os dois celulares na mesma rede Wi-Fi, conecte seus cantinhos.',
      textAlign: TextAlign.center,
    ),
    const SizedBox(height: 16),
    cats(190),
    const SizedBox(height: 16),
    ValueListenableBuilder<LanStatus>(
      valueListenable: widget.lanStatus,
      builder: (context, status, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (status.paired)
            Semantics(
              liveRegion: true,
              child: Text(
                status.phase == 'connected'
                    ? 'Vínculo confirmado. Conexão ativa.'
                    : 'Vínculo confirmado neste aparelho.',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          if (widget.sharedMode && status.paired)
            OutlinedButton.icon(
              onPressed: blocked ? null : () => widget.openLan(LanPanelLaunch.invite),
              icon: const Icon(Icons.shield_outlined),
              label: const Text('Escolher o que compartilhar'),
            ),
          if (!widget.lanAvailable)
            const Text(
              'A conexão não está disponível. Você pode continuar usando o app neste aparelho.',
            ),
          if (status.phase == 'unavailable')
            const Text('Conexão indisponível agora. Tente mais tarde.'),
          if (widget.lanAvailable && !status.paired) ...[
            FilledButton(
              onPressed: blocked
                  ? null
                  : () => widget.openLan(LanPanelLaunch.invite),
              child: Text(
                widget.sharedMode
                    ? 'Gerar QR ou link neste celular'
                    : 'Gerar QR neste celular',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: blocked
                  ? null
                  : () => widget.openLan(LanPanelLaunch.scan),
              child: const Text(
                'Escanear QR do outro celular',
                textAlign: TextAlign.center,
              ),
            ),
            if (widget.sharedMode) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: blocked
                    ? null
                    : () => widget.openLan(LanPanelLaunch.paste),
                icon: const Icon(Icons.link),
                label: const Text(
                  'Entrar com link de convite',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        ],
      ),
    ),
    const SizedBox(height: 20),
    PrivacyNote(
      text: widget.sharedMode
          ? 'Sem cadastro. Ao confirmar o código, vocês compartilham o nome, as datas e novos registros de todas as categorias, inclusive os íntimos. Depois, podem desativar categorias em Conexão e privacidade.'
          : 'Nenhum cadastro em servidor. Os dois confirmam o código antes de conectar. Só o humor que cada pessoa escolher enviar é compartilhado; perfil e registros ficam no celular.',
    ),
  ];

  Future<void> joinByQr() async {
    if(blocked)return;
    await advance(WelcomeStep.connect);
    if(!mounted||step!=WelcomeStep.connect)return;
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&step==WelcomeStep.connect&&!blocked)widget.openLan(LanPanelLaunch.scan);
    });
  }

  Future<void> joinByLink() async {
    if(blocked)return;
    await advance(WelcomeStep.connect);
    if(!mounted||step!=WelcomeStep.connect)return;
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&step==WelcomeStep.connect&&!blocked)widget.openLan(LanPanelLaunch.paste);
    });
  }

  Future<void> joinFromIntro() async {
    if(blocked)return;
    final choice = await showModalBottomSheet<LanPanelLaunch>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Entrar com o convite do meu par',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text(
                'Depois de conectar, você vai criar seu perfil antes de entrar no $appName.',
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, LanPanelLaunch.scan),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Escanear QR Code'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, LanPanelLaunch.paste),
                icon: const Icon(Icons.link),
                label: const Text('Colar link de convite'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice != null && mounted && !blocked) {
      await widget.openLan(choice);
    }
  }

  Widget primaryAction() {
    if (step == WelcomeStep.intro && widget.sharedMode && widget.lanAvailable) {
      return ValueListenableBuilder<LanStatus>(
        valueListenable: widget.lanStatus,
        builder: (context, status, _) => status.paired
            ? FilledButton(
                onPressed: blocked ? null : () => advance(WelcomeStep.profile),
                child: const Text('Criar meu perfil'),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed:
                        blocked ? null : () => advance(WelcomeStep.profile),
                    child: const Text('Começar'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: blocked ? null : joinFromIntro,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Entrar com QR ou link'),
                  ),
                ],
              ),
      );
    }
    if(step==WelcomeStep.profile&&widget.sharedMode&&widget.lanAvailable){
      return ValueListenableBuilder<LanStatus>(
        valueListenable: widget.lanStatus,
        builder: (context, status, _) => status.paired
            ? FilledButton(
                onPressed: blocked ? null : () => advance(WelcomeStep.complete),
                child: const Text('Salvar perfil e entrar'),
              )
            : Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                FilledButton(onPressed:blocked?null:()=>advance(WelcomeStep.relationship),
                  child:const Text('Criar nosso espaço')),
                const SizedBox(height:12),
                OutlinedButton.icon(onPressed:blocked?null:joinByQr,
                  icon:const Icon(Icons.qr_code_scanner),label:const Text('Entrar com o QR do meu par')),
                const SizedBox(height:6),
                TextButton.icon(onPressed:blocked?null:joinByLink,
                  icon:const Icon(Icons.link),label:const Text('Entrar com link do meu par')),
              ]),
      );
    }
    if (step == WelcomeStep.connect) {
      return ValueListenableBuilder<LanStatus>(
        valueListenable: widget.lanStatus,
        builder: (context, status, _) => status.paired
            ? FilledButton(
                onPressed: blocked ? null : () => advance(WelcomeStep.complete),
                child: const Text('Entrar no $appName'),
              )
            : TextButton(
                onPressed: blocked ? null : () => advance(WelcomeStep.complete),
                child: const Text('Conectar depois'),
              ),
      );
    }
    return FilledButton(
      onPressed: blocked
          ? null
          : () => advance(WelcomeStep.values[step.index + 1]),
      child: Text(step == WelcomeStep.intro ? 'Começar' : 'Continuar'),
    );
  }

  Widget progress() {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (int index = 1; index <= 3; index++) ...[
          if (index != 1) const SizedBox(width: 6),
          Expanded(
            child: Container(
              height: 5,
              decoration: BoxDecoration(
                color: index <= step.index
                    ? colors.primary
                    : colors.outlineVariant,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ],
        const SizedBox(width: 10),
        Text(
          '${step.index} de 3',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final contents = switch (step) {
      WelcomeStep.intro => intro(),
      WelcomeStep.profile => profile(),
      WelcomeStep.relationship => relationship(),
      _ => connect(),
    };
    return PopScope(
      canPop: step == WelcomeStep.intro && !blocked,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: step == WelcomeStep.intro
              ? null
              : IconButton(
                  tooltip: 'Voltar',
                  onPressed: blocked ? null : back,
                  icon: const Icon(Icons.arrow_back),
                ),
          centerTitle: step == WelcomeStep.intro,
          title: step == WelcomeStep.intro
              ? const FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(welcomeBrand),
                )
              : progress(),
          actions: [
            switch(step){
              WelcomeStep.intro=>const PageHelp('Boas-vindas',['Toque em Começar para criar seu perfil e escolher as datas do relacionamento.','Se seu par já criou o espaço, toque em Entrar com QR ou link. Depois de conectar, você cria seu perfil antes de entrar.']),
              WelcomeStep.profile=>const PageHelp('Seu perfil',['Cada pessoa preenche o próprio perfil. Escolha como quer aparecer no app.','Se seu par já cadastrou as datas, escolha Entrar com o QR do meu par ou Entrar com link do meu par.']),
              WelcomeStep.relationship=>PageHelp('A história de vocês',['Escolha como vocês definem a relação. Use Alterar para mudar de opção.',mode.description,'Informe o início da relação para ver a contagem de dias. Em Casamento, você também pode indicar a data da cerimônia.']),
              _=>const PageHelp('Conexão',['Com os dois celulares conectados à internet, mostre o QR ou envie o link para seu par clicar e conectar.','Compare os códigos nos dois celulares e confirme apenas se forem iguais.']),
            },
            const SizedBox(width:8),
            IconButton(
              tooltip: 'Bloquear cantinho',
              onPressed: widget.lock,
              icon: const Icon(Icons.lock_outline),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  key: ValueKey('welcome:${step.name}'),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: (constraints.maxHeight - 36)
                          .clamp(0, double.infinity)
                          .toDouble(),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (busy || widget.saving)
                              const LinearProgressIndicator(
                                semanticsLabel: 'Salvando no aparelho',
                              ),
                            if (error != null) ...[
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  error!,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            ...contents,
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 24),
                          child: primaryAction(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

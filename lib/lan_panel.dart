import 'dart:async';
import 'dart:math' as math;

// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

import 'brand.dart';
import 'lan_link.dart';

typedef LanAction = Future<bool> Function(String method, [String? value]);

enum LanPanelLaunch { invite, scan, paste }

class LanPairPanel extends StatefulWidget {
  const LanPairPanel({
    super.key,
    required this.link,
    required this.status,
    required this.action,
    this.onboarding = false,
    this.launch,
    this.onSkip,
  });

  final bool onboarding;
  final LanPanelLaunch? launch;
  final VoidCallback? onSkip;
  final LanLink link;
  final ValueListenable<LanStatus> status;
  final LanAction action;

  @override
  State<LanPairPanel> createState() => _LanPairPanelState();
}

class _LanPairPanelState extends State<LanPairPanel> {
  final input = TextEditingController();
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    // The initial launch is a direct consequence of the person's explicit
    // QR button in Welcome, never a background initiation.
    final launch = widget.launch;
    if (launch != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (launch == LanPanelLaunch.invite) {
          unawaited(run('invite'));
        } else {
          unawaited(scan());
        }
      });
    }
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> run(String method, [String? value]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final ok = await widget.action(method, value);
      if (!mounted) return;
      if (!ok) {
        setState(
          () => error = method == 'confirm'
              ? 'O código mudou ou expirou. Compare o código atual novamente.'
              : 'Não foi possível concluir. Confira a conexão e tente novamente.',
        );
      } else if (method == 'connect') {
        input.clear();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> scan() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    String? value;
    try {
      final allowed = await widget.link.requestCamera();
      if (!mounted) return;
      if (!allowed) {
        setState(
          () => error =
              'A câmera não está disponível. Você pode colar o código de conexão.',
        );
        return;
      }
      value = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => ScanLanQr(link: widget.link)),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              error = 'A câmera não pôde ser aberta. Você pode colar o código.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (value != null && mounted) {
      await run('connect', value);
    }
  }

  Future<void> cancel() async {
    if (busy) return;
    await run('cancel');
    if (mounted && widget.onboarding && error == null) {
      Navigator.pop(context);
    }
  }

  Future<void> forget() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remover vínculo?'),
        content: const Text(
          'O humor recebido e o envio pendente serão removidos deste aparelho. Seus registros pessoais serão preservados. Para vincular novamente, a outra pessoa também deve remover o vínculo antigo.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Remover vínculo',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await run('forget');
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: SafeArea(
      child: ValueListenableBuilder<LanStatus>(
        valueListenable: widget.status,
        builder: (context, state, _) {
          final colors = Theme.of(context).colorScheme;
          final active = {
            'starting',
            'offering',
            'confirm',
            'waiting',
            'connected',
          }.contains(state.phase);
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              20 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.onboarding) ...[
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Voltar da conexão',
                        onPressed: busy ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.arrow_back),
                      ),
                      for (int index = 0; index < 3; index++) ...[
                        if (index != 0) const SizedBox(width: 6),
                        Expanded(
                          child: Container(
                            height: 5,
                            decoration: BoxDecoration(
                              color: colors.primary,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 10),
                      const Text('3 de 3'),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text(
                    switch (state.phase) {
                      'offering' => 'Mostre este QR',
                      'confirm' || 'waiting' => 'Os códigos combinam?',
                      'connected' => 'Vínculo confirmado',
                      _ => 'Conectar meu par',
                    },
                    textAlign: TextAlign.center,
                    style: Theme.of(
                      context,
                    ).textTheme.titleLarge?.copyWith(fontSize: 30),
                  ),
                  const SizedBox(height: 12),
                  if (state.phase == 'offering')
                    const Text(
                      'No outro celular, selecione escanear QR.',
                      textAlign: TextAlign.center,
                    )
                  else if (state.phase == 'confirm' || state.phase == 'waiting')
                    const Text(
                      'Compare o código com o que aparece no outro celular.',
                      textAlign: TextAlign.center,
                    )
                  else
                    const Text(
                      'Abram e desbloqueiem o $appName na mesma rede Wi-Fi.',
                    ),
                ] else ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Meu par · Rede Wi-Fi',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Fechar',
                        onPressed: busy ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Abram e desbloqueiem o $appName na mesma rede Wi-Fi. Nesta fase, somente o humor que você escolher enviar será compartilhado. Perguntas, memórias e intimidade ficam no seu aparelho.',
                  ),
                ],
                if (state.message.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Semantics(liveRegion: true, child: Text(state.message)),
                ],
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(error!, style: TextStyle(color: colors.error)),
                  ),
                ],
                if (busy || state.phase == 'starting')
                  const LinearProgressIndicator(),
                const SizedBox(height: 14),
                if (state.phase == 'offering' && state.matrix.isNotEmpty) ...[
                  Center(
                    child: SizedBox(
                      width: 228,
                      height: 228,
                      child: Semantics(
                        label: 'QR de conexão válido por dois minutos',
                        image: true,
                        child: CustomPaint(painter: LanQrPainter(state.matrix)),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy),
                    label: const Text('Copiar código de conexão'),
                    onPressed: busy
                        ? null
                        : () async {
                            await Clipboard.setData(
                              ClipboardData(text: state.qr),
                            );
                            if (context.mounted)
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Código copiado.'),
                                ),
                              );
                          },
                  ),
                ] else if (state.phase == 'confirm' ||
                    state.phase == 'waiting') ...[
                  if (!widget.onboarding)
                    Text(
                      'O código é igual nos dois aparelhos?',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: SelectableText(
                      state.code,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Se for diferente, cancele nos dois aparelhos. Não confirme um código que você não comparou.',
                  ),
                  if (state.phase == 'confirm')
                    FilledButton(
                      // Capture the immutable tuple rendered in this build.
                      // The native gate rejects a click from an older transcript.
                      onPressed: busy || state.confirmationToken.isEmpty
                          ? null
                          : () => run(
                              'confirm',
                              '${state.confirmationToken}:${state.code}',
                            ),
                      child: const Text('Os códigos são iguais'),
                    ),
                ] else if (state.phase == 'connected') ...[
                  Text(
                    widget.onboarding
                        ? 'Vínculo confirmado. Volte para continuar.'
                        : 'Conectado. Volte ao início para escolher o humor que quer enviar.',
                  ),
                ] else if (!active) ...[
                  FilledButton.icon(
                    onPressed: busy ? null : () => run('invite'),
                    icon: const Icon(Icons.qr_code_2),
                    label: const Text('Mostrar meu QR'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: busy ? null : scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Ler QR do meu par'),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: input,
                    maxLength: 200,
                    decoration: const InputDecoration(
                      labelText: 'Ou cole o código de conexão',
                    ),
                    enableSuggestions: false,
                    autocorrect: false,
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () {
                            final value = input.text.trim();
                            if (value.isEmpty) {
                              setState(
                                () =>
                                    error = 'Cole o código do outro aparelho.',
                              );
                              return;
                            }
                            unawaited(run('connect', value));
                          },
                    child: const Text('Conectar pelo código'),
                  ),
                ],
                if (active) ...[
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: busy ? null : cancel,
                    child: Text(
                      state.phase == 'connected'
                          ? 'Encerrar conexão'
                          : widget.onboarding && state.phase == 'offering'
                          ? 'Cancelar convite'
                          : widget.onboarding &&
                                (state.phase == 'confirm' ||
                                    state.phase == 'waiting')
                          ? 'Não são iguais · Cancelar'
                          : 'Cancelar conexão',
                    ),
                  ),
                ],
                if (widget.onboarding &&
                    state.phase == 'offering' &&
                    widget.onSkip != null)
                  TextButton(
                    onPressed: busy ? null : widget.onSkip,
                    child: const Text('Conectar depois'),
                  ),
                if (state.paired) ...[
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: busy ? null : forget,
                    child: Text(
                      'Remover vínculo',
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    ),
  );
}

class LanQrPainter extends CustomPainter {
  const LanQrPainter(this.bits);
  final String bits;

  @override
  void paint(Canvas canvas, Size size) {
    final n = math.sqrt(bits.length).round();
    if (n < 21 ||
        n > 100 ||
        n * n != bits.length ||
        !RegExp(r'^[01]+$').hasMatch(bits))
      return;
    final side = math.min(size.width, size.height);
    final extent = side / n;
    final paint = Paint()..isAntiAlias = false;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, side, side),
      paint..color = Colors.white,
    );
    paint.color = Colors.black;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (bits.codeUnitAt(y * n + x) == 49) {
          canvas.drawRect(
            Rect.fromLTWH(x * extent, y * extent, extent, extent),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(LanQrPainter oldDelegate) => oldDelegate.bits != bits;
}

class ScanLanQr extends StatefulWidget {
  const ScanLanQr({super.key, required this.link, this.prefix = 'miau-couple-lan-v1:'});
  final LanLink link;
  final String prefix;

  @override
  State<ScanLanQr> createState() => _ScanLanQrState();
}

class _ScanLanQrState extends State<ScanLanQr> {
  Timer? poll;
  int attempt=0;
  bool reading = false;
  String? error;

  @override
  void initState() {
    super.initState();
    poll = Timer.periodic(const Duration(milliseconds: 400), (_) => read());
  }

  Future<void> read() async {
    if (reading || !mounted) return;
    reading = true;
    try {
      final value = await widget.link.takeScan();
      if (value != null && mounted) {
        if (value.startsWith(widget.prefix)) {
          poll?.cancel();
          Navigator.pop(context, value);
        } else {
          setState(
            () => error =
                'Use o QR de conexão da mesma versão do $appName. A câmera continua lendo.',
          );
        }
      }
    } catch (_) {
      if (mounted) {
        poll?.cancel();
        setState(
          () => error = 'A câmera foi interrompida. Toque em Reiniciar câmera.',
        );
      }
    } finally {
      reading = false;
    }
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Ler QR do meu par')),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Aponte a câmera para o QR exibido no $appName do outro aparelho. A leitura fica neste dispositivo.',
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(child: AndroidView(key:ValueKey(attempt),viewType:'miau-couple/qr-camera')),
          TextButton(onPressed:()async{
            if(reading)return;
            poll?.cancel();
            try{
              if(!await widget.link.requestCamera())throw StateError('Camera');
              if(!mounted)return;
              setState((){error=null;attempt++;});
              poll=Timer.periodic(const Duration(milliseconds:400),(_)=>read());
            }catch(_){if(mounted)setState(()=>error='Confira a permissão de câmera do Android.');}
          },child:const Text('Reiniciar câmera')),
          Padding(
            padding: const EdgeInsets.all(12),
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
          ),
        ],
      ),
    ),
  );
}

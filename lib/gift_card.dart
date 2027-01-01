// Keep the pinned Material UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'gift_link.dart';
import 'gift_preview.dart';

class GiftCheck extends StatelessWidget {
  const GiftCheck({
    super.key,
    required this.done,
    required this.title,
    this.onTap,
  });
  final bool done;
  final String title;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final green = theme.brightness == Brightness.dark
        ? const Color(0xff89e9ad)
        : const Color(0xff177444);
    return Semantics(
      checked: done,
      child: IconButton(
        tooltip: done
            ? 'Desmarcar como recebido: $title'
            : 'Marcar como recebido: $title',
        onPressed: onTap,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        icon: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              width: 2,
              color: done ? green : theme.colorScheme.outline,
            ),
            color: done ? green.withAlpha(28) : null,
          ),
          child: done
              ? Icon(Icons.check_rounded, color: green, size: 22)
              : null,
        ),
      ),
    );
  }
}

class GiftDetails extends StatelessWidget {
  const GiftDetails({
    super.key,
    required this.note,
    required this.title,
    this.fromPeer = false,
    this.received = false,
  });
  final String note, title;
  final bool fromPeer, received;
  @override
  Widget build(BuildContext context) {
    final gift = GiftNote.read(note);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (received)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              fromPeer ? 'Recebido pelo meu par' : 'Recebido',
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        if (gift.details.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(gift.details),
          ),
        if (gift.url case final url?)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: GiftLinkTile(
              key: ValueKey((url, fromPeer)),
              url: url,
              title: title,
              manual: fromPeer,
            ),
          ),
      ],
    );
  }
}

class GiftLinkTile extends StatefulWidget {
  const GiftLinkTile({
    super.key,
    required this.url,
    required this.title,
    required this.manual,
  });
  final Uri url;
  final String title;
  final bool manual;
  @override
  State<GiftLinkTile> createState() => _GiftLinkTileState();
}

class _GiftLinkTileState extends State<GiftLinkTile> {
  static const channel = MethodChannel('miau_duo/gift');
  Future<GiftPreview?>? preview;
  @override
  void initState() {
    super.initState();
    if (!widget.manual) preview = loadGiftPreview(widget.url);
  }

  Future<void> open() async {
    try {
      if (await channel.invokeMethod<bool>('open', widget.url.toString()) ==
          true)
        return;
    } on PlatformException {
      /* Allow copying if no browser is available. */
    } on MissingPluginException {
      /* Unsupported platform. */
    }
    if (!mounted) return;
    final address = widget.url.toString();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Não foi possível abrir o link.'),
        action: SnackBarAction(
          label: 'Copiar',
          onPressed: () => Clipboard.setData(ClipboardData(text: address)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final placeholder = Icon(
      Icons.link_rounded,
      color: colors.primary,
      size: 32,
    );
    return FutureBuilder<GiftPreview?>(
      future: preview,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final image = data?.image;
        final title = data?.title;
        return Material(
          color: colors.secondaryContainer.withAlpha(140),
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: open,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox.square(
                          dimension: 56,
                          child: image == null
                              ? placeholder
                              : Image.memory(
                                  image,
                                  cacheWidth: 192,
                                  cacheHeight: 192,
                                  fit: BoxFit.contain,
                                  excludeFromSemantics: true,
                                  errorBuilder: (_, _, _) => placeholder,
                                ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title == null || title.isEmpty
                                  ? widget.title
                                  : title,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(
                              widget.url.host,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.open_in_new_rounded,
                        size: 20,
                        semanticLabel: 'Abrir link de ${widget.title}',
                      ),
                    ],
                  ),
                ),
              ),
              if (preview == null)
                TextButton(
                  onPressed: () =>
                      setState(() => preview = loadGiftPreview(widget.url)),
                  child: const Text('Carregar prévia do site'),
                ),
              if (snapshot.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator(
                  minHeight: 2,
                  semanticsLabel: 'Carregando prévia',
                ),
            ],
          ),
        );
      },
    );
  }
}

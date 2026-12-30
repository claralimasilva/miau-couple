// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class PageHelp extends StatelessWidget {
  const PageHelp(this.title, this.steps, {super.key});
  final String title;
  final List<String> steps;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Como usar esta página',
    icon: const Icon(Icons.help_outline),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Como usar · $title'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, step) in steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text('${i + 1}. $step'),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendi'),
          ),
        ],
      ),
    ),
  );
}

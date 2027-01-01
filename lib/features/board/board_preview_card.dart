import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../shared/widgets/preview_card.dart';
import 'board_note_card.dart';
import 'board_provider.dart';

/// Lille kort på Hjem, der viser seneste seddel og åbner tavlen.
class BoardPreviewCard extends ConsumerWidget {
  const BoardPreviewCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = ref.watch(boardProvider);

    final subtitle = notes.when(
      data: (list) => list.isEmpty
          ? 'Ingen sedler endnu – sæt den første op'
          : '${list.length} ${list.length == 1 ? 'seddel' : 'sedler'} · ${boardNoteSummary(list.first)}',
      loading: () => 'Henter sedler…',
      error: (_, __) => 'Kunne ikke hente tavlen',
    );

    return PreviewCard(
      icon: Icons.push_pin_outlined,
      title: 'Opslagstavlen',
      subtitle: subtitle,
      onTap: () => context.go('/board'),
    );
  }
}

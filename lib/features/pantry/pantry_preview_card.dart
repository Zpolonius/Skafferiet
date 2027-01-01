import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../shared/widgets/preview_card.dart';
import 'pantry_provider.dart';

/// Kortet på Hjem, der åbner Køleskabet.
class PantryPreviewCard extends ConsumerWidget {
  const PantryPreviewCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PreviewCard(
      icon: Icons.kitchen_outlined,
      title: 'Køleskabet',
      subtitle: ref.watch(pantryProvider).when(
            data: (items) => items.isEmpty
                ? 'Hold styr på de madvarer, I har hjemme'
                : '${items.length} ${items.length == 1 ? 'vare' : 'varer'} hjemme',
            loading: () => 'Henter varer…',
            error: (_, __) => 'Kunne ikke hente Køleskabet',
          ),
      onTap: () => context.go('/pantry'),
    );
  }
}

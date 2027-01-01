import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/pantry_item.dart';
import '../../core/theme/theme_context.dart';
import '../../shared/widgets/empty_state_widget.dart';
import '../../shared/widgets/settings_list.dart';
import '../grocery/grocery_defaults.dart';
import '../grocery/grocery_quantity_label.dart';
import 'pantry_actions.dart';
import 'pantry_add_field.dart';
import 'pantry_provider.dart';

/// Køleskabet: de madvarer husstanden har hjemme (også frost og tørvarer).
class PantryScreen extends ConsumerWidget {
  const PantryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(pantryProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Køleskabet')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
        children: [
          const PantryAddField(),
          const SizedBox(height: 24),
          ...items.when(
            loading: () => const [Center(child: CircularProgressIndicator())],
            error: (_, __) => const [
              Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Kunne ikke hente Køleskabet. Tjek din forbindelse.',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            data: (list) => list.isEmpty
                ? const [
                    EmptyStateWidget(
                      icon: Icons.kitchen_outlined,
                      title: 'Køleskabet er tomt',
                      message:
                          'Skriv de madvarer, I har hjemme, i feltet ovenfor – '
                          'også frost og tørvarer. Alle i husstanden kan se og '
                          'rette listen.',
                    ),
                  ]
                : [
                    for (final MapEntry(key: category, value: group)
                        in groupPantryItems(list).entries) ...[
                      SectionTitle(category),
                      SettingsGroup(children: [
                        for (final item in group)
                          _PantryRow(key: ValueKey(item.id), item: item),
                      ]),
                      const SizedBox(height: 20),
                    ],
                  ],
          ),
        ],
      ),
    );
  }
}

class _PantryRow extends ConsumerWidget {
  final PantryItem item;

  const _PantryRow({super.key, required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final amount = groceryQuantityLabel(item.quantity, item.unit);
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      leading: ExcludeSemantics(
        child:
            Icon(categoryIconFor(item.category), color: context.colors.primary),
      ),
      title: Text(item.name),
      subtitle: amount == null
          ? null
          : Text(amount.text, semanticsLabel: amount.spoken),
      onTap: () => editPantryItem(context, ref, item),
      trailing: IconButton(
        icon: Icon(Icons.delete_outline, color: context.colors.outline),
        tooltip: 'Fjern ${item.name}',
        onPressed: () => removePantryItem(context, ref, item),
      ),
    );
  }
}

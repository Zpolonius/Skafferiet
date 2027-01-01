import 'package:flutter/material.dart';

import '../../core/models/meal_type.dart';

/// En kontakt pr. måltid. Bruges i "Mine måltider" og i onboardingen.
///
/// [asCards] viser hver række som et kort med ramme og flueben (onboardingen).
/// [keepOne] gør, at det sidste valgte måltid ikke kan slås fra.
class MealTypePicker extends StatelessWidget {
  final Iterable<MealType> selected;
  final ValueChanged<Set<MealType>> onChanged;
  final bool keepOne;
  final bool asCards;

  const MealTypePicker({
    super.key,
    required this.selected,
    required this.onChanged,
    this.keepOne = true,
    this.asCards = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final type in MealType.values) _row(context, type),
      ],
    );
  }

  Widget _row(BuildContext context, MealType type) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSelected = selected.contains(type);
    final isLocked = keepOne && isSelected && selected.length == 1;

    final tile = SwitchListTile(
      contentPadding: EdgeInsets.symmetric(horizontal: asCards ? 14 : 24),
      secondary: Icon(type.icon, color: colorScheme.primary),
      title: Text(type.label),
      value: isSelected,
      selected: asCards && isSelected,
      thumbIcon: asCards
          ? WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? const Icon(Icons.check)
                  : null,
            )
          : null,
      onChanged: isLocked
          ? null
          : (on) {
              final next = {...selected};
              on ? next.add(type) : next.remove(type);
              onChanged(next);
            },
    );
    if (!asCards) return tile;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: isSelected
            ? colorScheme.primaryContainer.withValues(alpha: 0.08)
            : colorScheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isSelected ? colorScheme.primary : colorScheme.outlineVariant,
            width: isSelected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: tile,
      ),
    );
  }
}

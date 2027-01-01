import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/item_history.dart';
import '../../core/models/pantry_item.dart';
import '../../shared/utils/number_format.dart';
import '../grocery/grocery_defaults.dart';
import '../grocery/item_history_provider.dart';

/// "Ingen enhed": en DropdownMenuItem kan ikke have `null` som valgbar værdi.
const _noUnit = '';

/// Retter en vare i Køleskabet. Giver de nye værdier tilbage, eller `null` ved
/// Annuller; kalderen gemmer.
class EditPantryItemDialog extends ConsumerStatefulWidget {
  final PantryItem item;

  const EditPantryItemDialog({super.key, required this.item});

  @override
  ConsumerState<EditPantryItemDialog> createState() =>
      _EditPantryItemDialogState();
}

class _EditPantryItemDialogState extends ConsumerState<EditPantryItemDialog> {
  late final _name = TextEditingController(text: widget.item.name);
  late final _quantity = TextEditingController(text: widget.item.quantity);
  late String _unit = widget.item.unit ?? _noUnit;
  late String _category = widget.item.category;
  String? _nameError;
  String? _quantityError;

  @override
  void dispose() {
    _name.dispose();
    _quantity.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    // "1.000" gemmes som "1000", så det ikke senere læses som 1.
    final typed = _quantity.text.trim();
    final number = parseDanishQuantity(typed);
    final quantity = number == null || typed == widget.item.quantity
        ? typed
        : formatQuantity(number);
    setState(() {
      _nameError = name.isEmpty ? 'Navn må ikke være tomt' : null;
      _quantityError = quantity.isEmpty
          ? 'Angiv en mængde'
          : _isZeroOrLess(quantity)
              ? 'Skal være over 0'
              : null;
    });
    if (_nameError != null || _quantityError != null) return;
    Navigator.pop<PantryItemEdit>(context, (
      name: name,
      quantity: quantity,
      unit: _unit == _noUnit ? null : _unit,
      category: _category,
    ));
  }

  /// Et tal på nul eller derunder, også efter afrunding ("0,0004" bliver "0").
  /// Tekst som "en rest" er ikke et tal og er i orden.
  static bool _isZeroOrLess(String quantity) {
    final number = double.tryParse(quantity.replaceAll(',', '.'));
    return number != null && number <= 0;
  }

  @override
  Widget build(BuildContext context) {
    final history = ref.watch(itemHistoryProvider).valueOrNull ??
        const <ItemHistoryEntry>[];
    // Varens egne værdier er altid med: dropdown'en crasher, hvis den valgte
    // værdi ikke findes i listen.
    final units = {
      _noUnit,
      ...defaultGroceryUnits,
      widget.item.unit ?? _noUnit,
    };
    final categories = {
      ...defaultGroceryCategories,
      ...customCategoriesFrom(history, defaultGroceryCategories),
      widget.item.category,
      _category,
    };

    return AlertDialog(
      title: const Text('Rediger vare'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('pantry_edit_name'),
              controller: _name,
              maxLength: PantryItemLimits.maxName,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Navn',
                errorText: _nameError,
                counterText: '',
              ),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    key: const Key('pantry_edit_quantity'),
                    controller: _quantity,
                    maxLength: PantryItemLimits.maxQuantity,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Mængde',
                      errorText: _quantityError,
                      counterText: '',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: DropdownButtonFormField<String>(
                    key: const Key('pantry_edit_unit'),
                    initialValue: _unit,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Enhed'),
                    items: [
                      for (final u in units)
                        DropdownMenuItem(
                          value: u,
                          child: Text(u == _noUnit ? '—' : u),
                        ),
                    ],
                    onChanged: (v) => setState(() => _unit = v!),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              key: const Key('pantry_edit_category'),
              initialValue: _category,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Kategori'),
              items: [
                for (final c in categories)
                  DropdownMenuItem(value: c, child: Text(c)),
              ],
              onChanged: (v) => setState(() => _category = v!),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuller'),
        ),
        FilledButton(onPressed: _save, child: const Text('Gem')),
      ],
    );
  }
}

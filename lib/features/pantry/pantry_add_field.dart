import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/item_history.dart';
import '../../core/models/pantry_item.dart';
import '../../core/models/quick_add.dart';
import '../../core/theme/theme_context.dart';
import '../../shared/widgets/item_suggestion_list.dart';
import '../grocery/item_history_provider.dart';
import '../profile/household_provider.dart';
import 'pantry_actions.dart';

/// Feltet øverst i Køleskabet: "2 l mælk" + Enter lægger varen ind, og feltet
/// er klar til den næste. Kategori og stavemåde kommer fra varehistorikken,
/// som kun læses: det man har hjemme må ikke ændre indkøbsforslagene.
class PantryAddField extends ConsumerStatefulWidget {
  const PantryAddField({super.key});

  @override
  ConsumerState<PantryAddField> createState() => _PantryAddFieldState();
}

class _PantryAddFieldState extends ConsumerState<PantryAddField>
    with AutomaticKeepAliveClientMixin {
  /// Feltet ligger i den rullende liste: uden dette forsvinder en halvskrevet
  /// vare, når man ruller den ud af skærmen.
  @override
  bool get wantKeepAlive => true;

  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _add(QuickAddItem item) {
    // Husstanden er ikke hentet endnu: behold teksten, så den ikke går tabt.
    if (ref.read(householdProvider).householdId == null) return;
    addPantryItem(context, ref, item);
    HapticFeedback.selectionClick();
    _controller.clear();
    setState(() {});
    _focus.requestFocus();
  }

  void _submit() {
    final text = _controller.text;
    _focus.requestFocus();
    if (text.trim().isEmpty) return;
    final item = resolveQuickAdd(
        text, ref.read(itemHistoryProvider).valueOrNull ?? const []);
    if (item == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Navnet må højst være ${PantryItemLimits.maxName} tegn.'),
      ));
      return;
    }
    _add(item);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final history = ref.watch(itemHistoryProvider).valueOrNull ??
        const <ItemHistoryEntry>[];
    final parsed = parseQuickAdd(_controller.text);
    final suggestions = suggestItems(history, parsed.name);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: 'Tilføj til Køleskabet',
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.sentences,
            maxLength: PantryItemLimits.maxName + 20,
            // Bevarer fokus: uden denne lukker "Done" feltet og tastaturet.
            onEditingComplete: _submit,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              counterText: '',
              hint: ExcludeSemantics(
                child: Text(
                  'Tilføj, fx 2 l mælk',
                  style: context.text.bodyLarge
                      ?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ),
              prefixIcon: Icon(Icons.add, color: context.colors.outline),
              suffixIcon: _controller.text.trim().isEmpty
                  ? null
                  : IconButton(
                      onPressed: _submit,
                      icon: Icon(Icons.check_rounded,
                          color: context.colors.primary),
                      tooltip: 'Tilføj',
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                    ),
              filled: true,
              fillColor: context.colors.surfaceContainerLowest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        if (suggestions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ItemSuggestionList(
              suggestions: suggestions,
              onPick: (e) => _add(quickAddFromHistory(
                e,
                quantity: parsed.quantity,
                unit: parsed.unit,
              )),
            ),
          ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/models/grocery_item.dart';
import '../../core/models/item_history.dart';
import '../../core/models/quick_add.dart';
import '../../core/models/recurring_item.dart';
import '../../core/theme/theme_context.dart';
import '../../shared/widgets/add_grocery_item_sheet.dart';
import '../../shared/widgets/app_bottom_sheet.dart';
import '../../shared/widgets/item_suggestion_list.dart';
import '../profile/household_provider.dart';
import 'grocery_defaults.dart';
import 'grocery_provider.dart';
import 'grocery_search.dart';
import 'item_history_provider.dart';
import 'suggestion_removal.dart';

/// Feltet øverst på indkøbslisten, der både søger og tilføjer. Mens man
/// skriver, filtrerer skærmen listen (se `grocery_search.dart`); står varen der
/// ikke, vises forslag fra historikken og standardvarerne. Enter eller rækken
/// "Tilføj …" lægger varen på listen med det samme (med Fortryd) – og feltet er
/// klar til den næste. Finder søgningen en vare på listen, lukker Enter kun tastaturet, så
/// en halv søgning ikke bliver til en vare. "2 l mælk"
/// læses som mængde + enhed + navn. Kendes varen (historik eller standardvare),
/// får den sin kategori, ellers "Andet". "Flere valg" åbner det fulde ark.
class QuickAddField extends ConsumerStatefulWidget {
  /// Ejes af skærmen, så den kan filtrere listen på teksten.
  final TextEditingController controller;

  const QuickAddField({super.key, required this.controller});

  @override
  ConsumerState<QuickAddField> createState() => _QuickAddFieldState();
}

class _QuickAddFieldState extends ConsumerState<QuickAddField> {
  TextEditingController get _controller => widget.controller;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  List<ItemHistoryEntry> get _known => ref.read(knownItemsProvider);

  /// Fanger messengeren nu, så et sent svar ikke slår op i en afmonteret
  /// kontekst.
  ScaffoldMessengerState? Function() _messengerGetter() {
    final m = ScaffoldMessenger.maybeOf(context);
    return () => m;
  }

  void _clearAndKeepFocus() {
    final hadFocus = _focus.hasFocus;
    _controller.clear();
    setState(() {});
    _focus.requestFocus();
    if (kIsWeb && !hadFocus) _restoreBrowserFocus();
  }

  /// Knappen man trykkede på (× eller "Tilføj …") tog fokus og forsvinder nu.
  /// På web ryger browserens fokus med den, mens Flutter tror at feltet har
  /// det, og så kan man ikke skrive i feltet igen. Når knappen er væk, slippes
  /// og tages fokus derfor én gang, så browseren følger med.
  void _restoreBrowserFocus() {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) => Timer.run(() {
          if (!mounted) return;
          _focus.unfocus();
          binding.addPostFrameCallback((_) {
            if (mounted) _focus.requestFocus();
          });
        }));
  }

  /// Lægger varen på listen uden at vente på serverens svar (virker også
  /// offline); en fejl vises bagefter som en SnackBar.
  void _add(QuickAddItem item) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Behold teksten: uden en husstand er der intet sted at gemme varen.
    if (ref.read(householdProvider).householdId == null) {
      messenger?.showSnackBar(
          const SnackBar(content: Text(householdLoadingMessage)));
      return;
    }
    final errorColor = context.colors.error;
    final (:saved, :undo) =
        ref.read(groceryListProvider.notifier).addItemWithUndo(
          GroceryItem(
            id: const Uuid().v4(),
            name: item.name,
            category: item.category,
            quantity: item.quantity,
            unit: item.unit,
            source: GroceryItem.sourceManual,
            createdAt: DateTime.now(),
          ),
          known: item.known,
        );
    HapticFeedback.selectionClick();
    _clearAndKeepFocus();

    void showError(String message) {
      if (messenger == null || !messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(message),
          backgroundColor: errorColor,
          behavior: SnackBarBehavior.floating,
        ));
    }

    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${item.name} er tilføjet'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: 'Fortryd',
          onPressed: () => unawaited(undo().catchError((Object e) {
            developer.log('Kunne ikke fortryde', error: e, name: 'quick_add');
            showError('Kunne ikke fortryde. Prøv igen.');
          })),
        ),
      ));
    unawaited(saved.catchError((Object e) {
      developer.log('Kunne ikke tilføje vare', error: e, name: 'quick_add');
      showError('Kunne ikke tilføje varen. Tjek din forbindelse.');
    }));
  }

  /// Enter/Færdig: finder søgningen en vare på listen, var det nok en søgning.
  void _onEnter() {
    final items = ref.read(groceryListProvider).valueOrNull ?? const [];
    if (isOnGroceryList(items, grocerySearchQuery(_controller.text))) {
      _focus.unfocus();
      return;
    }
    _submit();
  }

  void _submit() {
    final text = _controller.text;
    if (text.trim().isEmpty) {
      _focus.requestFocus();
      return;
    }
    final item = resolveQuickAdd(text, _known);
    if (item == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
        content:
            Text('Navnet må højst være ${RecurringItem.maxNameLength} tegn.'),
      ));
      _focus.requestFocus();
      return;
    }
    _add(item);
  }

  Future<void> _openFullSheet() async {
    // Samme navn som Enter ville give. Kun det, brugeren selv skrev af mængde
    // og enhed, sendes med; resten udfylder arket fra den kendte vare.
    final known = _known;
    final item = resolveQuickAdd(_controller.text, known);
    final wholeKey = itemHistoryKey(_controller.text);
    // "2 minutes nudler" er et navn: så er intet skrevet som mængde.
    final wholeIsName = known.any((e) => e.key == wholeKey);
    final parsed = parseQuickAdd(_controller.text);
    final added = await showAppBottomSheet<bool>(
      context: context,
      builder: (_) => AddGroceryItemSheet(
        initialName: item?.name ?? parsed.name,
        initialQuantity: wholeIsName ? null : parsed.quantity,
        initialUnit: wholeIsName ? null : parsed.unit,
        initialCategory: quickAddFallbackCategory,
      ),
    );
    if (added == true && mounted) _clearAndKeepFocus();
  }

  @override
  Widget build(BuildContext context) {
    final known = ref.watch(knownItemsProvider);
    final parsed = parseQuickAdd(_controller.text);
    final query = grocerySearchQuery(_controller.text);
    final onList = ref.watch(groceryListProvider.select(
        (items) => isOnGroceryList(items.valueOrNull ?? const [], query)));
    final suggestions = onList
        ? const <ItemHistoryEntry>[]
        : suggestItems(known, parsed.name);
    final newItem = resolveQuickAdd(_controller.text, known);
    final alreadyOnList = ref.watch(groceryListProvider.select((items) =>
        newItem != null &&
        isExactlyOnGroceryList(items.valueOrNull ?? const [], newItem.name)));
    final hasText = _controller.text.trim().isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: 'Søg eller tilføj vare',
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.sentences,
            maxLength: RecurringItem.maxNameLength + 20,
            // Bevares fokus: uden denne lukker "Done" feltet og tastaturet.
            onEditingComplete: _onEnter,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              counterText: '',
              // Som widget uden semantik, så skærmlæseren ikke siger det samme
              // to gange (label + pladsholder).
              hint: ExcludeSemantics(
                child: Text(
                  'Søg eller tilføj vare…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodyLarge
                      ?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ),
              prefixIcon: Icon(Icons.search, color: context.colors.outline),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasText)
                    IconButton(
                      onPressed: _clearAndKeepFocus,
                      icon: Icon(Icons.close, color: context.colors.outline),
                      tooltip: 'Ryd søgning',
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                    ),
                  IconButton(
                    onPressed: _openFullSheet,
                    icon: Icon(Icons.tune, color: context.colors.outline),
                    tooltip: 'Flere valg',
                    constraints:
                        const BoxConstraints(minWidth: 48, minHeight: 48),
                  ),
                ],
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
        AnimatedSize(
          duration: const Duration(milliseconds: 150),
          alignment: Alignment.topCenter,
          child: suggestions.isEmpty
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ItemSuggestionList(
                    suggestions: suggestions,
                    onPick: (e) => _add(quickAddFromHistory(
                      e,
                      quantity: parsed.quantity,
                      unit: parsed.unit,
                    )),
                    onRemove: (e) => removeSuggestionWithUndo(
                      messenger: _messengerGetter(),
                      notifier: ref.read(itemHistoryProvider.notifier),
                      entry: e,
                      errorColor: context.colors.error,
                    ),
                  ),
                ),
        ),
        if (newItem != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: alreadyOnList
                ? _AlreadyOnListRow(name: newItem.name)
                : _AddItemRow(item: newItem, onTap: _submit),
          ),
      ],
    );
  }
}

/// Vises i stedet for [_AddItemRow], når varen allerede står på listen, så den
/// ikke kommer på to gange. Mængden kan rettes på varen selv.
class _AlreadyOnListRow extends StatelessWidget {
  final String name;

  const _AlreadyOnListRow({required this.name});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        key: const ValueKey('quick_add_on_list'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(Icons.check_circle_outline,
                  color: context.colors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '"$name" står allerede på listen',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodyMedium
                    ?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opretter det skrevne som en vare, fx `Tilføj "Mælk"` med `2 l · Mejeri`
/// nedenunder, så man ser hvad der bliver lagt på listen.
class _AddItemRow extends StatelessWidget {
  final QuickAddItem item;
  final VoidCallback onTap;

  const _AddItemRow({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final details = '${item.quantity} ${item.unit} · ${item.category}';
    return Semantics(
      button: true,
      label: 'Tilføj ${item.name} til listen, $details',
      // excludeSemantics fjerner også InkWell'ens tryk, så det sættes her.
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        key: const ValueKey('quick_add_row'),
        color: context.colors.primaryFixed,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.add, color: context.colors.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Tilføj "${item.name}"',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.bodyLarge?.copyWith(
                            color: context.colors.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          details,
                          style: context.text.bodySmall?.copyWith(
                              color: context.colors.onPrimaryFixedVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

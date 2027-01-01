import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/grocery_item.dart';
import '../../core/providers/connectivity_provider.dart';
import '../../core/services/connectivity_service.dart';
import '../../core/theme/theme_context.dart';
import '../grocery/grocery_provider.dart';
import '../profile/household_provider.dart';
import 'pantry_transfer.dart';

/// Knappen nederst på indkøbslisten, når noget er krydset af: flytter de
/// afkrydsede varer til Køleskabet, med Fortryd.
class MoveToPantryBar extends ConsumerStatefulWidget {
  const MoveToPantryBar({super.key});

  @override
  ConsumerState<MoveToPantryBar> createState() => _MoveToPantryBarState();
}

class _MoveToPantryBarState extends ConsumerState<MoveToPantryBar> {
  bool _isMoving = false;

  Future<void> _move() async {
    final householdId = ref.read(householdProvider).householdId;
    final checked = [
      for (final item
          in ref.read(groceryListProvider).valueOrNull ?? const <GroceryItem>[])
        if (item.isChecked) item,
    ];
    if (householdId == null || checked.isEmpty || _isMoving) return;
    // Hentes nu: knappen forsvinder sammen med den sidste afkrydsede vare.
    final transfer = ref.read(pantryTransferProvider);
    final connectivity = ref.read(connectivityServiceProvider);
    final feedback =
        _Feedback(ScaffoldMessenger.of(context), context.colors.error);

    setState(() => _isMoving = true);
    try {
      if (!await connectivity.isConnected()) {
        feedback.error('Du er offline. Varerne kan flyttes, når du har net.');
        return;
      }
      final move = await transfer.move(householdId, checked);
      feedback.show(
        moveSummary(move),
        // Alt var allerede flyttet af en anden: der er intet at fortryde.
        action: move.groceries.isEmpty
            ? null
            : SnackBarAction(
                label: 'Fortryd',
                onPressed: () =>
                    _undo(transfer, connectivity, householdId, move, feedback),
              ),
      );
    } catch (e) {
      developer.log('Kunne ikke flytte til Køleskabet',
          error: e, name: 'pantry');
      feedback.error('Varerne kunne ikke flyttes. Tjek din forbindelse.');
    } finally {
      if (mounted) setState(() => _isMoving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: FilledButton.icon(
          onPressed: _isMoving ? null : _move,
          icon: _isMoving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.kitchen_outlined),
          label: const Text('Flyt til Køleskabet'),
        ),
      ),
    );
  }
}

/// Uden for widget'en: Fortryd kan trykkes, efter at knappen er væk.
Future<void> _undo(
  PantryTransfer transfer,
  ConnectivityService connectivity,
  String householdId,
  PantryMove move,
  _Feedback feedback,
) async {
  final retry = SnackBarAction(
    label: 'Prøv igen',
    onPressed: () => _undo(transfer, connectivity, householdId, move, feedback),
  );
  if (!await connectivity.isConnected()) {
    feedback.error('Du er offline. Fortryd kræver net.', action: retry);
    return;
  }
  try {
    await transfer.undo(householdId, move);
  } catch (e) {
    developer.log('Kunne ikke fortryde flytning', error: e, name: 'pantry');
    feedback.error('Kunne ikke fortryde. Tjek din forbindelse.', action: retry);
  }
}

class _Feedback {
  final ScaffoldMessengerState messenger;
  final Color errorColor;

  const _Feedback(this.messenger, this.errorColor);

  void show(String text, {SnackBarAction? action, Color? color}) {
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(text),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: action == null ? 4 : 8),
        action: action,
      ));
  }

  void error(String text, {SnackBarAction? action}) =>
      show(text, action: action, color: errorColor);
}

/// Hvad flytningen gjorde, fx "3 varer flyttet til Køleskabet. 1 vare er ikke
/// mad og er kun fjernet fra listen."
String moveSummary(PantryMove move) {
  String items(int n) => n == 1 ? '1 vare' : '$n varer';
  if (move.groceries.isEmpty) return 'Der var ingen varer at flytte.';
  return [
    if (move.moved > 0) '${items(move.moved)} flyttet til Køleskabet.',
    if (move.removed > 0)
      '${items(move.removed)} er ikke mad og er kun fjernet fra listen.',
  ].join(' ');
}

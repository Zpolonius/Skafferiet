import 'dart:async';
import 'dart:developer' as developer;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/pantry_item.dart';
import '../../core/models/quick_add.dart';
import '../../core/theme/theme_context.dart';
import '../profile/household_provider.dart';
import 'edit_pantry_item_dialog.dart';
import 'pantry_provider.dart';

// Handlingerne i Køleskabet. Ingen af dem venter på serveren, så de virker
// offline; en fejl vises bagefter som en SnackBar.

void _reportFailure(
  Future<void> write,
  ScaffoldMessengerState messenger,
  Color errorColor,
  String Function(Object error) message,
) {
  unawaited(write.catchError((Object e) {
    developer.log('Skrivning til Køleskabet fejlede', error: e, name: 'pantry');
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(message(e)),
        backgroundColor: errorColor,
        behavior: SnackBarBehavior.floating,
      ));
  }));
}

void addPantryItem(BuildContext context, WidgetRef ref, QuickAddItem item) {
  final householdId = ref.read(householdProvider).householdId;
  if (householdId == null) return;
  _reportFailure(
    ref.read(pantryRepositoryProvider).add(
          householdId,
          name: item.name,
          quantity: item.quantity,
          unit: item.unit,
          category: item.category,
        ),
    ScaffoldMessenger.of(context),
    context.colors.error,
    (_) => 'Kunne ikke tilføje varen. Prøv igen.',
  );
}

/// Åbner "Rediger vare" og gemmer det, brugeren ændrer.
Future<void> editPantryItem(
    BuildContext context, WidgetRef ref, PantryItem item) async {
  final householdId = ref.read(householdProvider).householdId;
  if (householdId == null) return;
  // Hentes nu: rækken kan være væk, når dialogen lukkes (listen bygger kun det
  // synlige, og tastaturet eller en ny vare kan skubbe rækken ud af skærmen).
  final repository = ref.read(pantryRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);
  final errorColor = context.colors.error;

  final edit = await showDialog<PantryItemEdit>(
    context: context,
    builder: (_) => EditPantryItemDialog(item: item),
  );
  if (edit == null) return;
  _reportFailure(
    repository.update(householdId, item, edit),
    messenger,
    errorColor,
    // Reglerne sammenligner med den gemte vare, så serveren svarer
    // permission-denied, når den er slettet.
    (e) => e is FirebaseException &&
            (e.code == 'not-found' || e.code == 'permission-denied')
        ? 'Varen findes ikke længere. En anden har måske fjernet den.'
        : 'Kunne ikke gemme ændringerne. Prøv igen.',
  );
}

/// Fjerner varen og viser Fortryd, som lægger den tilbage som den var.
void removePantryItem(BuildContext context, WidgetRef ref, PantryItem item) {
  final householdId = ref.read(householdProvider).householdId;
  if (householdId == null) return;
  // Hentes nu: Fortryd kan trykkes efter at skærmen er lukket.
  final repository = ref.read(pantryRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);
  final errorColor = context.colors.error;

  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text('${item.name} er fjernet'),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 6),
      action: SnackBarAction(
        label: 'Fortryd',
        onPressed: () => _reportFailure(
          repository.restore(householdId, item),
          messenger,
          errorColor,
          (_) => 'Kunne ikke fortryde. Prøv igen.',
        ),
      ),
    ));
  _reportFailure(
    repository.remove(householdId, item.id),
    messenger,
    errorColor,
    (_) => 'Kunne ikke fjerne varen. Prøv igen.',
  );
}

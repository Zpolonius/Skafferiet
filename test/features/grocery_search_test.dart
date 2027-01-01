import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/grocery_item.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/grocery/grocery_screen.dart';
import 'package:skafferiet/features/grocery/grocery_search.dart';
import 'package:skafferiet/features/grocery/item_history_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

class _Auth extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _Auth() : super(AuthState());
}

GroceryItem _item(String name, {bool checked = false}) => GroceryItem(
      id: name,
      name: name,
      category: 'Andet',
      quantity: '1',
      source: GroceryItem.sourceManual,
      isChecked: checked,
      createdAt: DateTime(2026),
    );

void main() {
  group('grocerySearchQuery', () {
    for (final (input, query) in [
      ('mælk', 'mælk'),
      ('  Hakket   OKSE ', 'hakket okse'),
      ('2 l mælk', 'mælk'),
      ('2 mælk', 'mælk'),
      ('', ''),
      // På vej til "2 l mælk": listen må ikke forsvinde undervejs.
      ('2', ''),
      ('1,5', ''),
      ('2 l', ''),
      ('500g', ''),
      // Et navn der begynder med et tal er stadig et navn.
      ('7up', '7up'),
    ]) {
      test('"$input" søger på "$query"',
          () => expect(grocerySearchQuery(input), query));
    }
  });

  test('søgning finder også ord inde i navnet, uanset store bogstaver', () {
    final items = [_item('Flødeost'), _item('Ost'), _item('Brød')];
    expect(searchGroceryItems(items, 'ost').map((i) => i.name),
        ['Flødeost', 'Ost']);
    expect(searchGroceryItems(items, ''), items);
  });

  test('kun uafkrydsede varer med et ord der begynder sådan "står på listen"',
      () {
    expect(isOnGroceryList([_item('Mælk')], 'mæ'), isTrue);
    expect(isOnGroceryList([_item('Kokosmælk')], 'mæ'), isFalse);
    expect(isOnGroceryList([_item('Mælk', checked: true)], 'mæ'), isFalse);
    expect(isOnGroceryList([_item('Mælk')], ''), isFalse);
  });

  group('på skærmen', () {
    late FakeFirebaseFirestore fs;
    setUp(() => fs = FakeFirebaseFirestore());

    Future<void> seed(String name, String category, {bool checked = false}) =>
        fs.collection('households/h1/grocery_list').doc(name).set({
          'name': name,
          'category': category,
          'quantity': '1',
          'unit': 'stk',
          'isChecked': checked,
          'source': 'manual',
          'createdAt': DateTime(2026).millisecondsSinceEpoch,
        });
    Future<void> remember(String name, String category) => fs
        .collection('households/h1/item_history')
        .doc(name.toLowerCase())
        .set({'name': name, 'category': category, 'useCount': 1});

    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => _Auth()),
          householdProvider.overrideWith((ref) => _Household()),
          groceryListProvider
              .overrideWith(() => GroceryListNotifier(firestore: fs)),
          itemHistoryRepositoryProvider
              .overrideWithValue(FirestoreItemHistoryRepository(firestore: fs)),
          recurringItemsProvider.overrideWith((ref) => Stream.value(const [])),
        ],
        child: MaterialApp(
            theme: AppTheme.lightTheme, home: const GroceryScreen()),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.pumpAndSettle();
    }

    Finder suggestion() => find.bySemanticsLabel(RegExp('Brug tidligere vare'));
    final addRow = find.byKey(const ValueKey('quick_add_row'));

    testWidgets('filtrerer listen mens man skriver, og × viser alt igen',
        (tester) async {
      await seed('Mælk', 'Mejeri');
      await seed('Bananer', 'Frugt & Grønt');
      await pump(tester);
      expect(addRow, findsNothing);

      await type(tester, '2 l mæ');
      expect(find.text('Mælk'), findsOneWidget);
      expect(find.text('Bananer'), findsNothing);
      expect(find.text('Alle'), findsNothing, reason: 'kategorifilter skjult');

      await tester.tap(find.byTooltip('Ryd søgning'));
      await tester.pumpAndSettle();
      expect(find.text('Bananer'), findsOneWidget);
      expect(find.text('Alle'), findsOneWidget);
      expect(
          tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isTrue);
    });

    testWidgets('står varen på listen, vises der ikke forslag oveni',
        (tester) async {
      await seed('Mælk', 'Mejeri');
      await remember('Mælkebøtte', 'Andet');
      await pump(tester);
      await type(tester, 'mæl');
      expect(find.text('Mælk'), findsOneWidget);
      expect(suggestion(), findsNothing);
      expect(addRow, findsOneWidget, reason: 'man kan stadig oprette');

      await type(tester, 'mælkeb');
      expect(suggestion(), findsOneWidget);
    });

    testWidgets('en afkrydset vare vises, men spærrer ikke for forslag',
        (tester) async {
      await seed('Mælk', 'Mejeri', checked: true);
      await remember('Mælk', 'Mejeri');
      await pump(tester);
      await type(tester, 'mæ');
      expect(suggestion(), findsOneWidget);
      expect(find.text('Mælk'), findsNWidgets(2));
    });

    testWidgets('intet på listen: kan oprettes, og søgningen ryddes',
        (tester) async {
      await seed('Bananer', 'Frugt & Grønt');
      await pump(tester);
      await type(tester, '2 pk rugbrød');
      expect(find.text('Står ikke på listen endnu.'), findsOneWidget);
      expect(find.text('Tilføj "Rugbrød"'), findsOneWidget);
      expect(find.text('2 pk · Andet'), findsOneWidget);
      expect(
          tester.getSemantics(
              find.bySemanticsLabel(RegExp('Tilføj Rugbrød til'))),
          containsSemantics(
              label: 'Tilføj Rugbrød til listen, 2 pk · Andet',
              isButton: true,
              hasTapAction: true));

      await tester.tap(addRow);
      await tester.pumpAndSettle();
      expect(find.text('Rugbrød'), findsOneWidget);
      expect(find.text('Bananer'), findsOneWidget);
      expect(addRow, findsNothing);
    });

    testWidgets('søger på tværs, når en kategori er valgt', (tester) async {
      await seed('Mælk', 'Mejeri');
      await seed('Bananer', 'Frugt & Grønt');
      await pump(tester);
      await tester.tap(find.text('Mejeri').first);
      await tester.pumpAndSettle();
      expect(find.text('Bananer'), findsNothing);

      await type(tester, 'ban');
      expect(find.text('Bananer'), findsOneWidget);

      await type(tester, '');
      expect(find.text('Bananer'), findsNothing,
          reason: 'den valgte kategori gælder igen');
    });

    testWidgets('sortering viser hele listen, selv midt i en søgning',
        (tester) async {
      await seed('Mælk', 'Mejeri');
      await seed('Bananer', 'Frugt & Grønt');
      await pump(tester);
      await type(tester, 'xyz');
      await tester.tap(find.byTooltip('Sorter liste'));
      await tester.pumpAndSettle();
      expect(find.text('Mælk'), findsOneWidget);
      expect(find.text('Bananer'), findsOneWidget);
    });
  });
}

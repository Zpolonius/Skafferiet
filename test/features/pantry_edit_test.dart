// Fund fra gennemgangen af Køleskabet (#78): rettelser må ikke gå tabt.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/pantry_item.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/grocery/item_history_provider.dart';
import 'package:skafferiet/features/pantry/pantry_provider.dart';
import 'package:skafferiet/features/pantry/pantry_repository.dart';
import 'package:skafferiet/features/pantry/pantry_screen.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

Map<String, dynamic> _item(String name,
        {String category = 'Mejeri', String quantity = '1'}) =>
    PantryItem(
      id: '',
      name: name,
      quantity: quantity,
      unit: 'l',
      category: category,
      createdAt: DateTime(2027),
      updatedAt: DateTime(2027),
    ).toMap();

void main() {
  late FakeFirebaseFirestore fs;
  CollectionReference<Map<String, dynamic>> col() =>
      fs.collection('households').doc('h1').collection('pantry_items');

  setUp(() => fs = FakeFirebaseFirestore());

  Future<void> open(WidgetTester tester,
      {Size size = const Size(400, 800), double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        householdProvider.overrideWith((ref) => _Household()),
        pantryRepositoryProvider
            .overrideWithValue(FirestorePantryRepository(firestore: fs)),
        itemHistoryRepositoryProvider
            .overrideWithValue(FirestoreItemHistoryRepository(firestore: fs)),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const PantryScreen(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> saveQuantity(WidgetTester tester, String q) async {
    await tester.enterText(find.byKey(const Key('pantry_edit_quantity')), q);
    await tester.tap(find.text('Gem'));
    await tester.pumpAndSettle();
  }

  testWidgets('rettelsen gemmes, selvom en ny vare flytter rækken imens',
      (tester) async {
    await col().doc('a').set(_item('Mælk'));
    await open(tester);
    await tester.tap(find.text('Mælk'));
    await tester.pumpAndSettle();
    await col().doc('b').set(_item('Æbler', category: 'Frugt & Grønt'));
    await tester.pumpAndSettle();
    await saveQuantity(tester, '7');
    expect((await col().doc('a').get()).data()!['quantity'], '7');
  });

  testWidgets('rettelsen gemmes, når tastaturet skubber rækken ud af skærmen',
      (tester) async {
    const cats = ['Frugt & Grønt', 'Brød', 'Mejeri', 'Kolonial'];
    for (var i = 0; i < cats.length; i++) {
      for (var j = 0; j < 2; j++) {
        await col().doc('$i$j').set(_item('Vare $i$j', category: cats[i]));
      }
    }
    await open(tester, size: const Size(400, 850));
    final low = find.text('Vare 30');
    await tester.tap(low);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 380);
    await tester.pumpAndSettle();
    await saveQuantity(tester, '7');
    expect((await col().doc('30').get()).data()!['quantity'], '7');
  });

  testWidgets('Gem overskriver ikke det, en anden har rettet imens',
      (tester) async {
    await col().doc('a').set(_item('Mælk'));
    await open(tester);
    await tester.tap(find.text('Mælk'));
    await tester.pumpAndSettle();
    await col().doc('a').update({'quantity': '3'});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gem'));
    await tester.pumpAndSettle();
    expect((await col().doc('a').get()).data()!['quantity'], '3');
  });

  testWidgets('smal skærm og stor tekst giver ingen overløb', (tester) async {
    await col().doc('a').set(_item(
        'Meget langt varenavn med mange ord der fylder hele bredden og mere til',
        quantity: '9999999999'));
    await open(tester, size: const Size(320, 568), textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.textContaining('Meget langt'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final q in ['-5', '0', '0,0', '0,0004', '']) {
    testWidgets('mængden "$q" afvises, og dialogen bliver åben',
        (tester) async {
      await col().doc('a').set(_item('Mælk'));
      await open(tester);
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      await saveQuantity(tester, q);
      expect(find.text(q.isEmpty ? 'Angiv en mængde' : 'Skal være over 0'),
          findsOneWidget);
      expect((await col().doc('a').get()).data()!['quantity'], '1');
      // Rettes den, kan der gemmes.
      await saveQuantity(tester, '0,5');
      expect((await col().doc('a').get()).data()!['quantity'], '0,5');
    });
  }

  testWidgets('en halvskrevet vare overlever, at man ruller langt ned',
      (tester) async {
    for (var i = 0; i < 40; i++) {
      await col().doc('$i').set(_item('Vare $i'));
    }
    await open(tester);
    await tester.enterText(find.byType(TextField), '2 kg kartof');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, 5000));
    await tester.pumpAndSettle();
    expect(find.text('2 kg kartof'), findsOneWidget);
  });

  testWidgets('"1.000" gemmes som 1000, og "en rest" bevares', (tester) async {
    await col().doc('a').set(_item('Mel'));
    await open(tester);
    for (final (typed, saved) in [('1.000', '1000'), ('en rest', 'en rest')]) {
      await tester.tap(find.text('Mel'));
      await tester.pumpAndSettle();
      await saveQuantity(tester, typed);
      expect((await col().doc('a').get()).data()!['quantity'], saved);
    }
  });
}

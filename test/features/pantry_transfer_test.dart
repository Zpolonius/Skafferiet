import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/grocery_item.dart';
import 'package:skafferiet/core/providers/connectivity_provider.dart';
import 'package:skafferiet/core/services/connectivity_service.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/grocery/grocery_screen.dart';
import 'package:skafferiet/features/grocery/item_history_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_repository.dart';
import 'package:skafferiet/features/pantry/pantry_transfer.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

class _Auth extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _Auth() : super(AuthState());
}

class _Connectivity implements ConnectivityService {
  bool connected = true;
  @override
  Future<bool> isConnected() async => connected;
  @override
  Stream<bool> get onConnectivityChanged => const Stream.empty();
}

class _FailingTransfer extends PantryTransfer {
  @override
  Future<PantryMove> move(String householdId, Iterable<GroceryItem> checked) =>
      Future.error(FirebaseException(plugin: 'x', code: 'unavailable'));
}

void main() {
  late FakeFirebaseFirestore fs;
  late PantryTransfer transfer;

  CollectionReference<Map<String, dynamic>> col(String name) =>
      fs.collection('households').doc('h1').collection(name);

  setUp(() {
    fs = FakeFirebaseFirestore();
    transfer = PantryTransfer(firestore: fs, now: () => DateTime(2027, 1, 2));
  });

  Future<void> grocery(String id, String name, String quantity, String? unit,
          {String category = 'Mejeri',
          bool checked = true,
          Map<String, dynamic> extra = const {}}) =>
      col('grocery_list').doc(id).set({
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'category': category,
        'isChecked': checked,
        'source': 'manual',
        'createdAt': 1,
        'sortOrder': 1,
        ...extra,
      });

  Future<void> pantry(String id, String name, String quantity, String? unit,
          {String category = 'Mejeri'}) =>
      col('pantry_items').doc(id).set({
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'category': category,
        'createdAt': 1,
        'updatedAt': 1,
      });

  Future<List<GroceryItem>> checked() async => [
        for (final d in (await col('grocery_list').get()).docs)
          if (d.data()['isChecked'] == true) GroceryItem.fromMap(d.data(), d.id)
      ];

  Future<PantryMove> move() async => transfer.move('h1', await checked());

  /// Indholdet uden tidsstempler, sorteret.
  Future<List<String>> amounts(String name) async => [
        for (final d in (await col(name).get()).docs)
          '${d['name']} ${d['quantity']} ${d['unit']} ${d['category']}'
      ]..sort();

  Future<Map<String, Map<String, dynamic>>> dump(String name) async =>
      {for (final d in (await col(name).get()).docs) d.id: d.data()};

  group('move', () {
    test('flytter kun afkrydsede, med samme felter', () async {
      await grocery('a', 'Mælk', '2', 'l');
      await grocery('b', 'Ærter', '450', 'g', category: 'Frost');
      await grocery('c', 'Smør', '1', 'stk', checked: false);
      final result = await move();
      expect((result.moved, result.removed), (2, 0));
      expect(await amounts('pantry_items'),
          ['Mælk 2 l Mejeri', 'Ærter 450 g Frost']);
      expect(await amounts('grocery_list'), ['Smør 1 stk Mejeri']);
    });

    test('lægger oveni samme vare og enhed, ellers en ny linje', () async {
      await pantry('p', 'Mælk', '1', 'l');
      await pantry('q', 'Mel', '1', 'kg');
      await pantry('r', 'Persille', '½', 'bdt');
      await grocery('a', 'mælk', '1', 'l');
      await grocery('b', 'Mel', '500', 'g');
      await grocery('c', 'Persille', '1', 'bdt');
      await move();
      expect(await amounts('pantry_items'), [
        'Mel 1 kg Mejeri',
        'Mel 500 g Mejeri',
        'Mælk 2 l Mejeri',
        'Persille 1 bdt Mejeri',
        'Persille ½ bdt Mejeri',
      ]);
    });

    test('ens varer i samme flytning bliver én linje', () async {
      await grocery('a', 'Løg', '1', 'stk');
      await grocery('b', 'Løg', '2', 'stk');
      await grocery('c', 'løg', '1,5', 'stk');
      final result = await move();
      expect(result.moved, 3);
      expect(await amounts('pantry_items'), ['Løg 4,5 stk Mejeri']);
      await transfer.undo('h1', result);
      expect(await amounts('pantry_items'), isEmpty);
    });

    test('Husholdning fjernes kun, også med gammel stavemåde', () async {
      await grocery('a', 'Toiletpapir', '1', 'pk', category: 'husholdning');
      await grocery('b', 'Mælk', '1', 'l');
      final result = await move();
      expect((result.moved, result.removed), (1, 1));
      expect(await amounts('pantry_items'), ['Mælk 1 l Mejeri']);
      expect(await amounts('grocery_list'), isEmpty);
    });

    test('en vare en anden har flyttet eller krydset fra, tælles ikke',
        () async {
      await grocery('a', 'Mælk', '1', 'l');
      await grocery('b', 'Smør', '1', 'stk');
      final stale = await checked();
      await transfer.move('h1', stale.where((i) => i.id == 'a'));
      await col('grocery_list').doc('b').update({'isChecked': false});
      final second = await transfer.move('h1', stale);
      expect(second.groceries, isEmpty);
      expect(await amounts('pantry_items'), ['Mælk 1 l Mejeri']);
      expect(await amounts('grocery_list'), ['Smør 1 stk Mejeri']);
    });

    test('tekster uden for Køleskabets grænser vælter ikke flytningen',
        () async {
      await grocery('a', '🥩' * 50, '', '', category: 'k' * 60);
      await grocery('b', 'Salt', 'efter smag og behag', 'u' * 30);
      await move();
      for (final d in (await dump('pantry_items')).values) {
        expect((d['name'] as String).length, inInclusiveRange(1, 80));
        expect((d['quantity'] as String).length, inInclusiveRange(1, 10));
        expect((d['unit'] as String? ?? '').length, lessThanOrEqualTo(20));
        expect((d['category'] as String).length, inInclusiveRange(1, 40));
      }
    });

    test('en flyttet fast vare kommer stadig på listen næste gang', () async {
      await col('recurring_items').doc('m').set({
        'name': 'Mælk',
        'quantity': '1',
        'unit': 'l',
        'category': 'Mejeri',
        'imageUrl': null,
        'frequency': 'weekly',
        'intervalWeeks': 1,
        'dayOfMonth': null,
        'nextDate': '2027-01-09',
        'lastGroceryItemId': 'rec_m_2027-01-02',
        'createdBy': 'u',
        'createdAt': 1,
      });
      await grocery('rec_m_2027-01-02', 'Mælk', '1', 'l',
          extra: {'source': 'recurring', 'recurringId': 'm'});
      await move();
      await FirestoreRecurringItemsRepository(firestore: fs).processOccurrence(
          'h1', 'm',
          today: DateTime(2027, 1, 8), now: DateTime(2027, 1, 8));
      expect((await dump('grocery_list')).keys, ['rec_m_2027-01-09']);
    });
  });

  group('undo', () {
    test('giver præcis den samme liste og det samme køleskab tilbage',
        () async {
      await pantry('p', 'Mælk', '1,5', 'l');
      await grocery('a', 'Mælk', '0,5', 'l', extra: {'imageUrl': 'http://x'});
      await grocery('b', 'Toiletpapir', '1', 'pk', category: 'Husholdning');
      await grocery('c', 'Persille', 'lidt', null);
      final list = await dump('grocery_list');
      final result = await move();
      expect(await amounts('pantry_items'),
          ['Mælk 2 l Mejeri', 'Persille lidt null Mejeri']);
      await transfer.undo('h1', result);
      expect(await dump('grocery_list'), list);
      expect(await amounts('pantry_items'), ['Mælk 1,5 l Mejeri']);
    });

    test('trækker kun det flyttede fra, når andre har ændret linjen', () async {
      await pantry('p', 'Mælk', '1', 'l');
      await grocery('a', 'Mælk', '2', 'l');
      await grocery('b', 'Smør', '1', 'stk');
      final result = await move();
      await col('pantry_items').doc('p').update({'quantity': '5'});
      final butter = result.lines.firstWhere((l) => l.before == null).id;
      await col('pantry_items').doc(butter).update({'quantity': '4'});
      await transfer.undo('h1', result);
      expect(await amounts('pantry_items'),
          ['Mælk 3 l Mejeri', 'Smør 3 stk Mejeri']);
    });

    test('er varen brugt eller fjernet imens, bliver den ikke negativ',
        () async {
      await pantry('p', 'Mælk', '1', 'l');
      await pantry('s', 'Salt', '0', null);
      await grocery('a', 'Mælk', '2', 'l');
      await grocery('b', 'Smør', '1', 'stk');
      await grocery('c', 'Salt', '1', null);
      final result = await move();
      await col('pantry_items').doc('p').update({'quantity': '1'});
      await col('pantry_items')
          .doc(result.lines.firstWhere((l) => l.before == null).id)
          .delete();
      await transfer.undo('h1', result);
      expect(await amounts('pantry_items'), ['Salt 0 null Mejeri']);
      expect(await checked(), hasLength(3));
    });

    test('to gange trækker kun fra én gang', () async {
      await pantry('p', 'Mælk', '5', 'l');
      await grocery('a', 'Mælk', '2', 'l');
      final result = await move();
      await transfer.undo('h1', result);
      await transfer.undo('h1', result);
      expect(await amounts('pantry_items'), ['Mælk 5 l Mejeri']);
    });
  });

  group('indkøbslisten', () {
    late _Connectivity connectivity;

    Future<void> pump(WidgetTester tester, {PantryTransfer? override}) async {
      connectivity = _Connectivity();
      await tester.binding.setSurfaceSize(const Size(360, 800));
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
          connectivityServiceProvider.overrideWithValue(connectivity),
          pantryTransferProvider.overrideWithValue(override ?? transfer),
        ],
        child: MaterialApp(
            theme: AppTheme.lightTheme, home: const GroceryScreen()),
      ));
      await tester.pumpAndSettle();
    }

    final button = find.text('Flyt til Køleskabet');

    testWidgets('knappen vises kun, når en vare er krydset af', (tester) async {
      await grocery('a', 'Mælk', '1', 'l', checked: false);
      await pump(tester);
      expect(button, findsNothing);
      final before = tester.getTopLeft(find.text('Mælk'));
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      expect(button, findsOneWidget);
      // Rækkerne må ikke flytte sig, mens man krydser af.
      expect(tester.getTopLeft(find.text('Mælk')), before);
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      expect(button, findsNothing);
    });

    testWidgets('flytter, fortæller hvad der skete, og kan fortrydes',
        (tester) async {
      await grocery('a', 'Mælk', '1', 'l');
      await grocery('b', 'Smør', '1', 'stk');
      await grocery('c', 'Sæbe', '1', 'stk', category: 'Husholdning');
      await pump(tester);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
          find.text('2 varer flyttet til Køleskabet. '
              '1 vare er ikke mad og er kun fjernet fra listen.'),
          findsOneWidget);
      expect(await amounts('pantry_items'), hasLength(2));
      expect(button, findsNothing);

      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect(await checked(), hasLength(3));
      expect(await amounts('pantry_items'), isEmpty);
      expect(button, findsOneWidget);
    });

    testWidgets('alle afkrydsede varer flyttes, også dem en søgning skjuler',
        (tester) async {
      await grocery('a', 'Mælk', '1', 'l');
      await grocery('b', 'Smør', '1', 'stk');
      await pump(tester);
      await tester.enterText(find.byType(TextField).first, 'mælk');
      await tester.pumpAndSettle();
      expect(find.text('Smør'), findsNothing);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(await amounts('pantry_items'), hasLength(2));
      expect(await checked(), isEmpty);
    });

    testWidgets('offline sker der intet, og brugeren får besked',
        (tester) async {
      await grocery('a', 'Mælk', '1', 'l');
      await pump(tester);
      connectivity.connected = false;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('Du er offline'), findsOneWidget);
      expect(await checked(), hasLength(1));
      expect(await amounts('pantry_items'), isEmpty);
      // Knappen kan bruges igen.
      connectivity.connected = true;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(await amounts('pantry_items'), hasLength(1));
    });

    testWidgets('fejler serveren, bliver varerne, og brugeren får besked',
        (tester) async {
      await grocery('a', 'Mælk', '1', 'l');
      await pump(tester, override: _FailingTransfer());
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('kunne ikke flyttes'), findsOneWidget);
      expect(await checked(), hasLength(1));
      expect(button, findsOneWidget);
    });
  });
}

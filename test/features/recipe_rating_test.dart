// #32: model, service, providere og visning/stjernevalg for bedømmelser.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/core/models/recipe_rating.dart';
import 'package:skafferiet/core/providers/connectivity_provider.dart';
import 'package:skafferiet/core/services/connectivity_service.dart';
import 'package:skafferiet/core/services/rating_service.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/features/recipes/rating_provider.dart';
import 'package:skafferiet/features/recipes/rating_widgets.dart';
import 'package:skafferiet/features/recipes/recipes_provider.dart';
import 'package:skafferiet/features/recipes/recipes_screen.dart';

class _User extends Mock implements User {}

class _Auth extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _Auth(super.state);
}

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'HH'));
}

class _Recipes extends StreamNotifier<List<Recipe>>
    with Mock
    implements RecipesNotifier {
  final List<Recipe> recipes;
  _Recipes(this.recipes);
  @override
  Stream<List<Recipe>> build() => Stream.value(recipes);
}

class _Net implements ConnectivityService {
  final controller = StreamController<bool>.broadcast();
  bool connected = true;

  void set(bool value) {
    connected = value;
    controller.add(value);
  }

  @override
  Future<bool> isConnected() async => connected;
  @override
  Stream<bool> get onConnectivityChanged => controller.stream;
}

/// Tæller hentninger og kan få dem og skrivningerne til at fejle.
class _Service extends RatingService {
  int fetches = 0;
  bool failFetch = false;
  bool failWrite = false;

  _Service(FirebaseFirestore db, [String? uid = 'me'])
      : super(firestore: db, uid: uid);

  FirebaseException get _error =>
      FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

  @override
  Future<RatingSummary> fetchSummary(String recipeId) {
    fetches++;
    if (failFetch) throw _error;
    return super.fetchSummary(recipeId);
  }

  @override
  Future<void> setRating(String recipeId, int stars,
      {bool exists = false}) async {
    if (failWrite) throw _error;
    await super.setRating(recipeId, stars, exists: exists);
  }
}

Recipe _recipe({
  String id = 'r',
  String createdBy = 'eva',
  String? householdId = 'HH',
  RecipeVisibility visibility = RecipeVisibility.household,
}) =>
    Recipe(
      id: id,
      title: 'Lasagne med det hele og lidt til',
      calories: 400,
      time: '30 min',
      category: RecipeCategory.aftensmad,
      createdBy: createdBy,
      householdId: householdId,
      visibility: visibility,
    );

void main() {
  late FakeFirebaseFirestore db;
  late _Service service;
  late _Net net;

  setUp(() {
    db = FakeFirebaseFirestore();
    service = _Service(db);
    net = _Net();
  });

  Future<void> seed(String id, List<int> stars) async {
    for (var i = 0; i < stars.length; i++) {
      await db
          .doc('recipes/$id/ratings/u$i')
          .set({'uid': 'u$i', 'stars': stars[i]});
    }
  }

  Future<Map<String, dynamic>?> mine([String id = 'r']) async =>
      (await db.doc('recipes/$id/ratings/me').get()).data();

  group('RatingSummary', () {
    test('dansk komma, én decimal, og "Ny" under 3', () {
      const s = RatingSummary(count: 12, average: 4.25);
      expect(s.showsAverage, true);
      expect(s.formattedAverage, '4,3');
      expect(s.semanticLabel, 'Gennemsnit 4,3 af 5, 12 bedømmelser');
      expect(const RatingSummary(count: 2, average: 5).showsAverage, false);
      expect(const RatingSummary(count: 3, average: 5).formattedAverage, '5,0');
      expect(const RatingSummary(count: 0).showsAverage, false);
      expect(const RatingSummary(count: 1, average: 4).semanticLabel,
          'Gennemsnit 4,0 af 5, 1 bedømmelse');
    });

    test('skaberen kan kun bedømme en privat husstandsopskrift', () {
      expect(canRateRecipe(_recipe(createdBy: 'me'), 'me'), true);
      for (final r in [
        _recipe(createdBy: 'me', visibility: RecipeVisibility.public),
        _recipe(createdBy: 'me', visibility: RecipeVisibility.hidden),
        _recipe(createdBy: 'me', householdId: null),
      ]) {
        expect(canRateRecipe(r, 'me'), false);
        expect(canRateRecipe(r, 'bo'), true);
      }
    });
  });

  group('RatingService', () {
    test('beregner antal og gennemsnit', () async {
      expect(await service.fetchSummary('r'), const RatingSummary(count: 0));
      await seed('r', [5, 4, 3, 4]);
      expect(await service.fetchSummary('r'),
          const RatingSummary(count: 4, average: 4));
    });

    test('giver, ændrer (bevarer createdAt) og fjerner', () async {
      await service.setRating('r', 4);
      final first = (await mine())!;
      expect(first.keys.toSet(), {'uid', 'stars', 'createdAt', 'updatedAt'});
      expect(first['uid'], 'me');
      expect(first['stars'], 4);

      await service.setRating('r', 2, exists: true);
      expect((await mine())!['stars'], 2);
      expect((await mine())!['createdAt'], first['createdAt']);

      await service.removeRating('r');
      expect(await mine(), isNull);
      await service.removeRating('r'); // fjernet i forvejen
    });

    test('afviser andet end 1-5', () async {
      expect(() => service.setRating('r', 0), throwsArgumentError);
      expect(() => service.setRating('r', 6), throwsArgumentError);
    });
  });

  group('ratingSummaryProvider', () {
    ProviderContainer container() {
      final c = ProviderContainer(overrides: [
        ratingServiceProvider.overrideWithValue(service),
        connectivityServiceProvider.overrideWithValue(net),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    Future<void> tick() => Future<void>.delayed(Duration.zero);

    test('et vellykket svar huskes, en fejl gør ikke', () async {
      final c = container();
      service.failFetch = true;
      var sub = c.listen(ratingSummaryProvider('r'), (_, __) {});
      await tick();
      expect(c.read(ratingSummaryProvider('r')).valueOrNull, isNull);
      sub.close();
      await tick();

      service.failFetch = false;
      sub = c.listen(ratingSummaryProvider('r'), (_, __) {});
      await tick();
      sub.close();
      await tick();
      c.listen(ratingSummaryProvider('r'), (_, __) {});
      await tick();
      expect(service.fetches, 2);
    });

    test('offline beholdes sidste tal, og der hentes igen online', () async {
      await seed('r', [3, 3, 3]);
      final c = container();
      c.listen(ratingSummaryProvider('r'), (_, __) {});
      await tick();
      net.set(false);
      await tick();
      c.invalidate(ratingSummaryProvider('r'));
      await tick();
      expect(c.read(ratingSummaryProvider('r')).valueOrNull,
          const RatingSummary(count: 3, average: 3));

      await seed('r', [5, 5, 5]);
      net.set(true);
      await tick();
      await tick();
      expect(c.read(ratingSummaryProvider('r')).valueOrNull,
          const RatingSummary(count: 3, average: 5));
      // Lukker "forbundet igen"-timeren.
      c.dispose();
    });
  });

  void phone(WidgetTester tester, {double w = 360, double h = 800}) {
    tester.view.physicalSize = Size(w * 3, h * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpSection(WidgetTester tester, Recipe recipe,
      {double width = 360}) async {
    phone(tester, w: width);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ratingServiceProvider.overrideWithValue(service),
        connectivityServiceProvider.overrideWithValue(net),
        currentUserIdProvider.overrideWithValue('me'),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Padding(
              padding: const EdgeInsets.all(20),
              child: RatingSection(recipe: recipe)),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder filled() => find.byIcon(Icons.star);
  Finder outline() => find.byIcon(Icons.star_border);
  Future<void> tapStar(WidgetTester tester, int i) async {
    await tester.tap(find.byKey(Key('rate-$i')));
    await tester.pumpAndSettle();
  }

  group('Detaljeskærmens vurdering', () {
    testWidgets('giv, ændr og fjern; gennemsnittet hentes igen',
        (tester) async {
      await seed('r', [4, 5]);
      await pumpSection(tester, _recipe());
      expect(find.text('Ny'), findsOneWidget);
      expect(find.textContaining('mindst 3 bedømmelser'), findsOneWidget);
      expect(find.text('Din bedømmelse'), findsOneWidget);
      expect(outline(), findsNWidgets(5));
      expect(filled(), findsNothing);

      await tapStar(tester, 3);
      expect((await mine())!['stars'], 3);
      expect(filled(), findsNWidgets(4)); // 3 valgte + gennemsnittets stjerne
      expect(find.text('4,0 (3)'), findsOneWidget);

      await tapStar(tester, 5);
      expect((await mine())!['stars'], 5);
      expect(find.text('4,7 (3)'), findsOneWidget);

      await tapStar(tester, 5);
      expect(await mine(), isNull);
      expect(outline(), findsNWidgets(5));
      expect(find.text('Ny'), findsOneWidget);
    });

    testWidgets('skærmlæser og 48 dp på en smal skærm', (tester) async {
      final semantics = tester.ensureSemantics();
      await seed('r', [4, 4, 5]);
      await pumpSection(tester, _recipe(), width: 320);
      expect(find.bySemanticsLabel('Gennemsnit 4,3 af 5, 3 bedømmelser'),
          findsOneWidget);
      for (var i = 1; i <= 5; i++) {
        final size = tester.getSize(find.byKey(Key('rate-$i')));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
      // En skærmlæser kan aktivere stjernen.
      tester.semantics.tap(find.semantics.byLabel('Bedøm 4 ud af 5 stjerner'));
      await tester.pumpAndSettle();
      expect((await mine())!['stars'], 4);
      expect(
        tester.getSemantics(find.byKey(const Key('rate-4'))),
        matchesSemantics(
          label: 'Bedøm 4 ud af 5 stjerner',
          isButton: true,
          hasSelectedState: true,
          isSelected: true,
          hasTapAction: true,
        ),
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('forfatteren af en delt opskrift får ingen stjerner',
        (tester) async {
      await pumpSection(tester,
          _recipe(createdBy: 'me', visibility: RecipeVisibility.public));
      expect(find.text('Du kan ikke bedømme din egen delte opskrift.'),
          findsOneWidget);
      expect(find.byKey(const Key('rate-1')), findsNothing);
    });

    testWidgets('ukendt gennemsnit viser intet', (tester) async {
      service.failFetch = true;
      await pumpSection(tester, _recipe());
      expect(find.text('Ny'), findsNothing);
      expect(find.textContaining('unavailable'), findsNothing);
      expect(find.text('Din bedømmelse'), findsOneWidget);
    });

    testWidgets('en fejlet skrivning giver en SnackBar', (tester) async {
      service.failWrite = true;
      await pumpSection(tester, _recipe());
      await tapStar(tester, 2);
      expect(find.textContaining('Kunne ikke gemme din bedømmelse'),
          findsOneWidget);
    });
  });

  group('Kort i Opskrifter', () {
    Future<void> pumpTab(WidgetTester tester, List<Recipe> own,
        {double width = 360, double textScale = 1}) async {
      phone(tester, w: width, h: 900);
      final user = _User();
      when(() => user.displayName).thenReturn('Mette');
      when(() => user.photoURL).thenReturn(null);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => _Auth(AuthState(user: user))),
          householdProvider.overrideWith((ref) => _Household()),
          recipesProvider.overrideWith(() => _Recipes(own)),
          ratingServiceProvider.overrideWithValue(service),
          connectivityServiceProvider.overrideWithValue(net),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const RecipesScreen(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('viser "★ 4,3 (3)" eller "Ny"', (tester) async {
      final semantics = tester.ensureSemantics();
      await seed('a', [4, 4, 5]);
      await seed('b', [1]);
      await pumpTab(tester, [_recipe(id: 'a'), _recipe(id: 'b')]);
      expect(find.text('4,3 (3)'), findsOneWidget);
      expect(find.text('Ny'), findsOneWidget);
      expect(
          find.bySemanticsLabel(RegExp('Gennemsnit 4,3 af 5, 3 bedømmelser')),
          findsOneWidget);
      semantics.dispose();
    });

    testWidgets('ukendt tal viser intet, heller ikke "Ny"', (tester) async {
      service.failFetch = true;
      await pumpTab(tester, [_recipe(id: 'a')]);
      expect(find.text('Ny'), findsNothing);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pull-to-refresh henter tallet igen', (tester) async {
      await pumpTab(tester, [_recipe(id: 'a')]);
      expect(find.text('Ny'), findsOneWidget);
      await seed('a', [2, 2, 2]);
      await tester.fling(
          find.byType(CustomScrollView), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(find.text('2,0 (3)'), findsOneWidget);
    });

    testWidgets('pull-to-refresh offline beholder kendte tal', (tester) async {
      await pumpTab(tester, [_recipe(id: 'a')]);
      net.set(false);
      await tester.pumpAndSettle();
      final before = service.fetches;
      await tester.fling(
          find.byType(CustomScrollView), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(service.fetches, before);
      expect(find.text('Ny'), findsOneWidget);
    });

    testWidgets('pull-to-refresh offline beholder også tal uden for skærmen',
        (tester) async {
      await pumpTab(tester, [for (var i = 0; i < 60; i++) _recipe(id: 'x$i')]);
      final scroll = find.byType(CustomScrollView);
      net.set(false);
      await tester.pumpAndSettle();
      await tester.fling(scroll, const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      await tester.drag(scroll, const Offset(0, -3000));
      await tester.pumpAndSettle();
      await tester.drag(scroll, const Offset(0, 2900));
      await tester.pumpAndSettle();
      expect(find.text('Ny'), findsWidgets);
    });

    testWidgets('et stort antal holdes inde på et smalt kort', (tester) async {
      await seed('a', List.filled(1234, 4));
      await pumpTab(tester, [_recipe(id: 'a')], width: 320, textScale: 2);
      final badge = tester.getRect(find.byType(RatingBadge));
      // Kortet går fra 20 til 152 og har 12 i indre margen.
      expect(badge.right, lessThanOrEqualTo(140.5));
      expect(tester.getRect(find.text('AFTENSMAD')).width, greaterThan(15));
      expect(find.text('4,0 (1234)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Vurderingen må ikke skubbe teksten op i "Delt"-mærket.
    for (final (width, scale) in [
      (320.0, 1.0),
      (360.0, 1.3),
      (390.0, 1.3),
      (320.0, 2.0),
    ]) {
      testWidgets('vurderingen gør ikke kortets tekst højere ($width, $scale)',
          (tester) async {
        final shared = _recipe(id: 'a', visibility: RecipeVisibility.public);
        final category = find.text('AFTENSMAD');
        service.failFetch = true;
        await pumpTab(tester, [shared], width: width, textScale: scale);
        final without = tester.getRect(category);

        await tester.pumpWidget(const SizedBox());
        service.failFetch = false;
        await seed('a', List.filled(12, 4));
        await pumpTab(tester, [shared], width: width, textScale: scale);
        final badge = tester.getRect(find.byIcon(Icons.star));
        final rect = tester.getRect(category);
        expect(rect.top, moreOrLessEquals(without.top, epsilon: 1));
        expect(rect.width, greaterThan(15));
        expect(badge.left, greaterThan(rect.right));
        expect(tester.takeException(), isNull);
      });
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('løber ikke over på 320 px, skriftskala $scale',
          (tester) async {
        await seed('a', List.filled(12, 4));
        await pumpTab(tester, [_recipe(id: 'a'), _recipe(id: 'b')],
            width: 320, textScale: scale);
        expect(find.byType(RatingBadge), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

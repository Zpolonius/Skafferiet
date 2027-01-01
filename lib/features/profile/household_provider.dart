import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/utils/number_format.dart';
import '../../core/models/meal_type.dart';
import '../../core/models/recipe.dart';
import '../../core/services/item_history_writer.dart';
import '../../core/services/meal_plan_dates.dart';

/// Tegn i koder: uden 0/O og 1/I, så de er nemme at læse op og skrive af.
const _codeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// Længden på invitationskoder. 32^10 ≈ 10^15 kombinationer, så de ikke kan
/// gættes. Skal matche reglen for `join_codes` i firestore.rules.
const joinCodeLength = 10;

/// Hvor længe en invitationskode virker (firestore.rules tillader op til 8 dage).
const joinCodeValidity = Duration(days: 7);

/// Kryptografisk tilfældig kode af [length] tegn fra [_codeAlphabet].
String generateSecureCode(int length, {Random? random}) {
  final rnd = random ?? Random.secure();
  return List.generate(
    length,
    (_) => _codeAlphabet[rnd.nextInt(_codeAlphabet.length)],
  ).join();
}

/// Gør brugerens indtastning (fx "abcde-fghjk ") til "ABCDEFGHJK".
String normalizeJoinCode(String input) => input.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// Viser en kode som "ABCDE-FGHJK", så den er nemmere at læse.
String formatJoinCode(String code) =>
    code.length == joinCodeLength ? '${code.substring(0, 5)}-${code.substring(5)}' : code;

/// Firestore tillader 500 skrivninger pr. batch; vi holder god afstand.
const _batchLimit = 400;

class HouseholdState {
  final String? householdId;
  final String? householdName;
  final String? adminUid;
  final List<String> members; // Nu UID'er
  final List<Map<String, dynamic>> invitations;
  final Map<String, String> memberNames; // Map fra UID til Navn
  final Map<String, String?> memberPhotos; // Map fra UID til Foto-URL
  final bool isLoading;
  final String? error;

  /// Besked til brugeren, der ikke er en fejl — fx at man er blevet fjernet
  /// fra en husstand. Vises én gang af appen og ryddes med [HouseholdNotifier.clearNotice].
  final String? notice;
  final bool hasCompletedOnboarding;
  final int adultsCount;
  final int childrenCount;
  final List<String> preferences;

  /// Husstandens faste indkøbsdag (1 = mandag … 7 = søndag), eller `null`
  /// hvis den ikke er valgt endnu.
  final int? shoppingWeekday;

  /// Ugedagen madplanen starter på (1 = mandag … 7 = søndag), eller `null` hvis
  /// den ikke er valgt (så er det mandag). Gælder hele husstanden.
  final int? mealPlanStartWeekday;

  /// Den effektive startdag: mandag når intet er valgt.
  int get planStartWeekday => mealPlanStartWeekday ?? DateTime.monday;

  /// De måltider den indloggede bruger vil se i madplanen. Gemmes på
  /// brugerprofilen (`users/{uid}.mealTypes`), ikke på husstanden, så hvert
  /// medlem kan fravælge fx frokost uden at det påvirker de andre.
  final List<MealType> mealTypes;

  HouseholdState({
    this.householdId,
    this.householdName,
    this.adminUid,
    this.members = const [],
    this.invitations = const [],
    this.memberNames = const {},
    this.memberPhotos = const {},
    this.isLoading = false,
    this.error,
    this.notice,
    this.hasCompletedOnboarding = true,
    this.adultsCount = 2,
    this.childrenCount = 2,
    this.preferences = const [],
    this.shoppingWeekday,
    this.mealPlanStartWeekday,
    this.mealTypes = MealType.values,
  });

  HouseholdState copyWith({
    String? householdId,
    String? householdName,
    String? adminUid,
    List<String>? members,
    List<Map<String, dynamic>>? invitations,
    Map<String, String>? memberNames,
    Map<String, String?>? memberPhotos,
    bool? isLoading,
    String? error,
    bool clearError = false,
    String? notice,
    bool clearNotice = false,
    bool? hasCompletedOnboarding,
    int? adultsCount,
    int? childrenCount,
    List<String>? preferences,
    int? shoppingWeekday,
    bool clearShoppingWeekday = false,
    int? mealPlanStartWeekday,
    bool clearMealPlanStartWeekday = false,
    List<MealType>? mealTypes,
  }) {
    return HouseholdState(
      householdId: householdId ?? this.householdId,
      householdName: householdName ?? this.householdName,
      adminUid: adminUid ?? this.adminUid,
      members: members ?? this.members,
      invitations: invitations ?? this.invitations,
      memberNames: memberNames ?? this.memberNames,
      memberPhotos: memberPhotos ?? this.memberPhotos,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      notice: clearNotice ? null : (notice ?? this.notice),
      hasCompletedOnboarding: hasCompletedOnboarding ?? this.hasCompletedOnboarding,
      adultsCount: adultsCount ?? this.adultsCount,
      childrenCount: childrenCount ?? this.childrenCount,
      preferences: preferences ?? this.preferences,
      shoppingWeekday: clearShoppingWeekday
          ? null
          : (shoppingWeekday ?? this.shoppingWeekday),
      mealPlanStartWeekday: clearMealPlanStartWeekday
          ? null
          : (mealPlanStartWeekday ?? this.mealPlanStartWeekday),
      mealTypes: mealTypes ?? this.mealTypes,
    );
  }
}

class HouseholdNotifier extends StateNotifier<HouseholdState> {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  bool _isCreatingHousehold = false;

  // Lyttere til Firestore. De skal lukkes ved log ud, ellers kører den forrige
  // brugers lyttere videre, når en ny bruger logger ind på samme telefon.
  StreamSubscription<User?>? _authSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _userSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _householdSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _invitationsSub;
  String? _subscribedHouseholdId;
  bool _hasCompletedOnboarding = true;
  List<MealType> _mealTypes = MealType.values;

  // Mens vi selv skifter husstand, venter vi med at følge brugerdokumentet,
  // så vi ikke lytter på den nye husstand, før serveren har gjort os til medlem.
  Map<String, dynamic>? _latestUserData;
  bool _hasUserSnapshot = false;
  bool _membershipChangeInFlight = false;

  // Samme forsinkelse, mens onboardingen gemmes: den lokale skrivning viser
  // straks hasCompletedOnboarding, og så ville routeren forlade onboardingen,
  // før serveren har svaret. Indeholder brugerens uid, så en anden brugers
  // snapshot ikke holdes tilbage.
  String? _onboardingInFlightFor;

  // Husstand vi forgæves prøvede at komme videre fra. Forsøges ikke igen, så
  // en fejl ikke giver en uendelig løkke af nye husstande.
  String? _recoveryFailedFor;

  HouseholdNotifier({FirebaseFirestore? firestore, FirebaseAuth? auth})
      : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance,
        super(HouseholdState(isLoading: true)) {
    _init();
  }

  void _init() {
    _authSub = _auth.authStateChanges().listen((user) {
      _cancelDataSubscriptions();
      if (user != null) {
        // Skift direkte fra én bruger til en anden: vis ikke den forriges data.
        if (state.householdId != null) state = HouseholdState(isLoading: true);
        _listenToUserHousehold(user.uid);
        _listenToInvitations(user.email);
      } else {
        state = HouseholdState();
      }
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _cancelDataSubscriptions();
    super.dispose();
  }

  /// Stopper alle lyttere, før kontoen slettes. Ellers ville sletningen af
  /// profilen få appen til automatisk at oprette en ny husstand, og
  /// lytterne ville fejle, når brugeren meldes ud.
  void pauseForAccountDeletion() {
    _cancelDataSubscriptions();
    state = HouseholdState(isLoading: true);
  }

  /// Starter lytterne igen, hvis sletningen fejlede, og brugeren stadig er
  /// logget ind.
  void resumeAfterFailedAccountDeletion() {
    final user = _auth.currentUser;
    if (user == null || _userSub != null) return;
    _listenToUserHousehold(user.uid);
    _listenToInvitations(user.email);
  }

  void _cancelDataSubscriptions() {
    _userSub?.cancel();
    _userSub = null;
    _invitationsSub?.cancel();
    _invitationsSub = null;
    _latestUserData = null;
    _hasUserSnapshot = false;
    _cancelHouseholdSubscription();
  }

  void _cancelHouseholdSubscription() {
    _householdSub?.cancel();
    _householdSub = null;
    _subscribedHouseholdId = null;
  }

  void _listenToInvitations(String? email) {
    if (email == null) return;
    _invitationsSub = _firestore
        .collection('invitations')
        .where('toUserEmail', isEqualTo: email.trim().toLowerCase())
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .listen((snapshot) {
      final invites = snapshot.docs
          .map((doc) => {
                'id': doc.id,
                ...doc.data(),
              })
          .toList();
      state = state.copyWith(invitations: invites);
    }, onError: (e) {
      developer.log('FEJL i invitations listener', error: e, name: 'household_provider');
    });
  }

  void _listenToUserHousehold(String uid) {
    _userSub = _firestore.collection('users').doc(uid).snapshots().listen((doc) {
      _latestUserData = doc.exists ? doc.data() : null;
      _hasUserSnapshot = true;
      if (!_membershipChangeInFlight && _onboardingInFlightFor != uid) {
        _applyUserData(_latestUserData);
      }
    }, onError: (e) {
      developer.log('FEJL i user household listener', error: e, name: 'household_provider');
      state = state.copyWith(isLoading: false, error: 'Kunne ikke hente brugerdata');
    });
  }

  void _applyUserData(Map<String, dynamic>? data) {
    final householdId = data?['householdId'] as String?;
    _hasCompletedOnboarding = data?['hasCompletedOnboarding'] == true ||
        (householdId != null && data?['hasCompletedOnboarding'] != false);
    _mealTypes = MealType.parseList(data?['mealTypes']);

    if (householdId != null) {
      if (householdId == _subscribedHouseholdId) {
        // Samme husstand — kun profilfelter er ændret (fx navn eller billede).
        // Opdatér brugerens egen linje i medlemslisten med det samme.
        final uid = _auth.currentUser?.uid;
        final names = Map<String, String>.of(state.memberNames);
        final photos = Map<String, String?>.of(state.memberPhotos);
        if (uid != null && names.containsKey(uid)) {
          names[uid] = data?['displayName'] as String? ?? names[uid]!;
          photos[uid] = data?['photoURL'] as String?;
        }
        state = state.copyWith(
          hasCompletedOnboarding: _hasCompletedOnboarding,
          memberNames: names,
          memberPhotos: photos,
          mealTypes: _mealTypes,
        );
      } else {
        if (state.householdId != null && state.householdId != householdId) {
          // Skift til en anden husstand: vis ikke den gamle, mens den nye hentes.
          state = HouseholdState(
            isLoading: true,
            invitations: state.invitations,
            notice: state.notice,
            hasCompletedOnboarding: _hasCompletedOnboarding,
          );
        }
        _listenToHousehold(householdId);
      }
      return;
    }

    if (_subscribedHouseholdId != null) {
      // Brugeren har forladt sin husstand — vis ikke den gamle husstand længere.
      _cancelHouseholdSubscription();
      state = HouseholdState(isLoading: true, invitations: state.invitations);
    }

    // Hvis brugeren ikke har en husstand, opret en automatisk forberedt til onboarding
    final user = _auth.currentUser;
    // state.householdId uden husstand på profilen: onboardingen har oprettet
    // den, men fik ikke gemt resten. Den genbruges ved næste forsøg.
    if (user != null && !_isCreatingHousehold && state.householdId == null) {
      _isCreatingHousehold = true;
      developer.log('Ingen husstand fundet. Opretter automatisk...', name: 'household_provider');
      createHousehold('${user.displayName ?? 'Mit'} Skafferi', completedOnboarding: false)
          .whenComplete(() => _isCreatingHousehold = false);
    } else if (user == null) {
      state = state.copyWith(isLoading: false);
    }
  }

  void _listenToHousehold(String householdId) {
    _cancelHouseholdSubscription();
    _subscribedHouseholdId = householdId;
    _householdSub =
        _firestore.collection('households').doc(householdId).snapshots().listen((doc) async {
      if (doc.exists) {
        final data = doc.data()!;
        final memberUids = List<String>.from(data['members'] ?? []);
        final shoppingWeekday = _parseWeekday(data['shoppingWeekday']);
        final mealPlanStartWeekday = _parseWeekday(data['mealPlanStartWeekday']);

        // Hent navne og billeder for alle medlemmer
        final details = await _fetchMemberDetails(memberUids);

        // Brugeren kan have logget ud eller skiftet husstand, mens vi ventede.
        if (!mounted || _subscribedHouseholdId != householdId) return;

        state = state.copyWith(
          householdId: householdId,
          householdName: data['name'],
          adminUid: data['admin'] as String?,
          members: memberUids,
          memberNames: details.names,
          memberPhotos: details.photos,
          adultsCount: data['adultsCount'] ?? 2,
          childrenCount: data['childrenCount'] ?? 2,
          preferences: List<String>.from(data['preferences'] ?? []),
          // Nulstilles eksplicit, så en tidligere husstands dag ikke hænger ved.
          shoppingWeekday: shoppingWeekday,
          clearShoppingWeekday: shoppingWeekday == null,
          mealPlanStartWeekday: mealPlanStartWeekday,
          clearMealPlanStartWeekday: mealPlanStartWeekday == null,
          hasCompletedOnboarding: _hasCompletedOnboarding,
          mealTypes: _mealTypes,
          isLoading: false,
        );
      } else {
        // Husstanden findes ikke (f.eks. slettet eller ikke oprettet endnu)
        state = state.copyWith(isLoading: false);
      }
    }, onError: (Object e) {
      developer.log('FEJL i household listener', error: e, name: 'household_provider');
      if (!mounted || _subscribedHouseholdId != householdId) return;
      if (e is FirebaseException && e.code == 'permission-denied') {
        // Kun medlemmer må læse en husstand, så brugeren er blevet fjernet
        // (eller husstanden er slettet).
        _cancelHouseholdSubscription();
        if (_recoveryFailedFor == householdId) {
          state = HouseholdState(
            invitations: state.invitations,
            hasCompletedOnboarding: _hasCompletedOnboarding,
            error: 'Du er ikke længere medlem af husstanden',
          );
          return;
        }
        final formerName = state.householdName;
        state = HouseholdState(
          isLoading: true,
          invitations: state.invitations,
          hasCompletedOnboarding: _hasCompletedOnboarding,
        );
        _startOverAfterRemoval(householdId, formerName);
        return;
      }
      state = state.copyWith(isLoading: false, error: 'Kunne ikke hente husstand');
    });
  }

  static int? _parseWeekday(Object? value) =>
      value is int && value >= DateTime.monday && value <= DateTime.sunday ? value : null;

  Future<({Map<String, String> names, Map<String, String?> photos})> _fetchMemberDetails(
      List<String> uids) async {
    final details = await Future.wait(uids.map((uid) async {
      try {
        final userDoc = await _firestore.collection('users').doc(uid).get();
        if (!userDoc.exists) return (uid: uid, name: 'Bruger', photo: null);
        return (
          uid: uid,
          name: userDoc.data()?['displayName'] as String? ?? 'Ukendt bruger',
          photo: userDoc.data()?['photoURL'] as String?,
        );
      } catch (e) {
        // Fx et medlem hvis profil ikke længere peger på denne husstand —
        // så må vi ikke læse den. Vis medlemmet uden navn i stedet for at fejle.
        developer.log('Kunne ikke hente medlem $uid', error: e, name: 'household_provider');
        return (uid: uid, name: 'Bruger', photo: null);
      }
    }));
    return (
      names: {for (final d in details) d.uid: d.name},
      photos: {for (final d in details) d.uid: d.photo},
    );
  }

  /// Skriver en ændring af medlemskab (skift eller forlad husstand).
  ///
  /// Lytteren på den gamle husstand stoppes først — ellers fejler den med
  /// permission-denied, så snart vi ikke er medlem længere. Når skrivningen er
  /// færdig, følger vi brugerdokumentet igen, som nu peger på den nye husstand
  /// (eller den gamle, hvis skrivningen fejlede).
  ///
  /// [householdIdAfter] er den husstand, brugerdokumentet peger på, når
  /// skrivningen er gået igennem. Den bruges, hvis det nye snapshot ikke er
  /// nået frem endnu — ellers ville vi lytte på den husstand, vi lige har forladt.
  Future<void> _commitMembershipChange(
    WriteBatch batch, {
    required String householdIdAfter,
  }) async {
    _membershipChangeInFlight = true;
    _cancelHouseholdSubscription();
    try {
      await batch.commit();
      _latestUserData = {...?_latestUserData, 'householdId': householdIdAfter};
    } finally {
      _membershipChangeInFlight = false;
      // Uden et modtaget brugerdokument ved vi intet — og "ingen husstand"
      // ville fejlagtigt oprette en ny. Det første snapshot klarer det selv.
      if (mounted && _hasUserSnapshot) _applyUserData(_latestUserData);
    }
  }

  /// Fjerner [uid] fra [householdId]. Er brugeren ejer, gives ejerskabet
  /// videre til et andet medlem — reglerne kræver, at ejeren er medlem.
  void _addLeaveToBatch(WriteBatch batch, String householdId, String uid) {
    final update = <String, dynamic>{
      'members': FieldValue.arrayRemove([uid]),
    };
    if (state.adminUid == uid) {
      final successor = state.members.where((m) => m != uid).firstOrNull;
      if (successor != null) update['admin'] = successor;
    }
    batch.update(_firestore.collection('households').doc(householdId), update);
  }

  /// Forlader den nuværende husstand og melder sig ind i [householdId] i ét
  /// samlet batch, så brugeren aldrig ender halvvejs mellem to husstande.
  ///
  /// [proof] fortæller sikkerhedsreglerne, hvorfor brugeren må komme ind:
  /// en gyldig kode (`{'type': 'code', 'id': kode}`) eller en invitation
  /// (`{'type': 'invite', 'id': invitationsId}`).
  Future<void> _switchHousehold(
    String householdId, {
    required Map<String, String> proof,
    String? acceptInvitationId,
  }) async {
    final user = _auth.currentUser;
    if (user == null) return;

    final batch = _firestore.batch();
    final current = state.householdId;
    if (current != null && current != householdId) {
      _addLeaveToBatch(batch, current, user.uid);
    }
    batch.update(_firestore.collection('households').doc(householdId), {
      'members': FieldValue.arrayUnion([user.uid]),
      'joinedWith': proof,
    });
    batch.set(
      _firestore.collection('users').doc(user.uid),
      {'householdId': householdId},
      SetOptions(merge: true),
    );
    if (acceptInvitationId != null) {
      batch.update(
        _firestore.collection('invitations').doc(acceptInvitationId),
        {'status': 'accepted'},
      );
    }
    await _commitMembershipChange(batch, householdIdAfter: householdId);
  }

  /// Lægger en ny, tom husstand med [user] som eneste medlem og ejer i
  /// [batch] og peger brugerens profil på den. Returnerer husstandens ID.
  String _addFreshHouseholdToBatch(WriteBatch batch, User user) {
    final id = _newHouseholdId();
    batch.set(_firestore.collection('households').doc(id), {
      'name': 'Mit Skafferi',
      'members': [user.uid],
      'admin': user.uid,
      'adultsCount': 2,
      'childrenCount': 2,
      'preferences': <String>[],
      'createdAt': FieldValue.serverTimestamp(),
    });
    batch.set(
      _firestore.collection('users').doc(user.uid),
      {'householdId': id},
      SetOptions(merge: true),
    );
    return id;
  }

  /// Brugeren kan ikke længere læse [lostHouseholdId] — ejeren har fjernet
  /// dem, eller husstanden er slettet. Giv dem en ny, tom husstand, så resten
  /// af appen virker, og fortæl hvad der skete.
  Future<void> _startOverAfterRemoval(String lostHouseholdId, String? formerName) async {
    final user = _auth.currentUser;
    if (user == null || _isCreatingHousehold) return;
    _isCreatingHousehold = true;
    developer.log('Ikke længere medlem af $lostHouseholdId — opretter ny husstand',
        name: 'household_provider');
    try {
      final batch = _firestore.batch();
      final newId = _addFreshHouseholdToBatch(batch, user);
      await _commitMembershipChange(batch, householdIdAfter: newId);
      if (!mounted) return;
      state = state.copyWith(
        notice: formerName != null
            ? 'Du er ikke længere medlem af "$formerName". Du har fået din egen husstand i stedet.'
            : 'Du er ikke længere medlem af husstanden. Du har fået din egen husstand i stedet.',
      );
    } catch (e) {
      developer.log('FEJL ved oprettelse af ny husstand efter udmeldelse',
          error: e, name: 'household_provider');
      _recoveryFailedFor = lostHouseholdId;
      if (!mounted) return;
      state = HouseholdState(
        invitations: state.invitations,
        hasCompletedOnboarding: _hasCompletedOnboarding,
        error: 'Du er ikke længere medlem af husstanden',
      );
    } finally {
      _isCreatingHousehold = false;
    }
  }

  void clearNotice() {
    if (state.notice != null) state = state.copyWith(clearNotice: true);
  }

  /// Husstands-ID'et er ikke en hemmelighed længere (reglerne kræver kode
  /// eller invitation for at komme ind), men det skal være tilfældigt nok til
  /// aldrig at ramme en eksisterende husstand.
  String _newHouseholdId() => 'SK-${generateSecureCode(joinCodeLength)}';

  Future<void> renameHousehold(String newName) async {
    if (state.householdId == null) return;
    try {
      await _firestore.collection('households').doc(state.householdId).update({'name': newName});
    } catch (e) {
      developer.log('FEJL ved omdøbning af husstand', error: e, name: 'household_provider');
      state = state.copyWith(error: 'Kunne ikke omdøbe husstanden');
    }
  }

  /// Gemmer hvilke måltider brugeren vil se i madplanen. Mindst ét skal
  /// være valgt (det kræver firestore.rules også).
  ///
  /// Valget vises med det samme og rulles tilbage, hvis serveren afviser det.
  /// Returnerer en fejlbesked eller null — kalderen skal vise den, ellers ser
  /// brugeren bare kontakten hoppe tilbage.
  Future<String?> setMealTypes(Set<MealType> types) async {
    final user = _auth.currentUser;
    if (user == null) return 'Du er ikke logget ind.';
    if (types.isEmpty) return null;

    final ordered = MealType.values.where(types.contains).toList();
    final previous = state.mealTypes;
    state = state.copyWith(mealTypes: ordered);
    try {
      await _firestore.collection('users').doc(user.uid).set({
        'mealTypes': [for (final t in ordered) t.key],
      }, SetOptions(merge: true));
      return null;
    } catch (e) {
      developer.log('FEJL ved valg af måltider', error: e, name: 'household_provider');
      if (mounted) state = state.copyWith(mealTypes: previous);
      return 'Kunne ikke gemme dine måltider. Tjek din forbindelse, og prøv igen.';
    }
  }

  Future<void> createHousehold(String name, {bool completedOnboarding = true}) async {
    try {
      final user = _auth.currentUser;
      if (user == null) return;

      state = state.copyWith(isLoading: true);

      final code = _newHouseholdId();

      final householdData = {
        'name': name,
        'members': [user.uid],
        'admin': user.uid,
        'adultsCount': 2,
        'childrenCount': 2,
        'preferences': <String>[],
        'createdAt': FieldValue.serverTimestamp(),
      };

      await _firestore.collection('users').doc(user.uid).set({
        'displayName': user.displayName ?? user.email,
        'email': user.email,
        'hasCompletedOnboarding': completedOnboarding,
      }, SetOptions(merge: true));

      await _firestore.collection('households').doc(code).set(householdData);
      await _firestore.collection('users').doc(user.uid).set({
        'householdId': code,
      }, SetOptions(merge: true));

      state = state.copyWith(
        householdId: code,
        householdName: name,
        hasCompletedOnboarding: completedOnboarding,
      );
    } catch (e) {
      developer.log('FEJL ved oprettelse af husstand', error: e, name: 'household_provider');
      state = state.copyWith(isLoading: false, error: 'Kunne ikke oprette husstand');
    }
  }

  /// Gemmer onboardingen i ét batch, så en fejl ikke efterlader den halvt
  /// gennemført. Returnerer en fejlbesked eller null — kalderen skal vise den.
  Future<String?> completeOnboarding({
    required String householdName,
    required int adultsCount,
    required int childrenCount,
    required List<String> preferences,
    required Set<MealType> mealTypes,
    Recipe? starterRecipe,
    String? customMeal,
  }) async {
    final user = _auth.currentUser;
    if (user == null) return 'Du er ikke logget ind.';
    if (mealTypes.isEmpty) return 'Vælg mindst ét måltid.';

    final ordered = MealType.values.where(mealTypes.contains).toList();
    final mealTypeKeys = [for (final t in ordered) t.key];
    final slot = firstMealFor(ordered);
    // Starter-opskrifterne er aftensretter.
    final recipe = slot == MealType.dinner ? starterRecipe : null;

    // Er brugeren logget ud eller skiftet, mens vi ventede, må svaret ikke røre
    // den nye brugers data.
    bool isSameUser() => mounted && _auth.currentUser?.uid == user.uid;
    const signedOut = 'Du er ikke længere logget ind.';

    final userDataBefore = _latestUserData;
    var saved = false;
    _onboardingInFlightFor = user.uid;
    try {
      state = state.copyWith(isLoading: true);

      var hId = state.householdId ?? '';
      if (hId.isEmpty) {
        // Skal findes før batchen: reglerne for underkollektionerne slår
        // medlemskabet op i den gemte husstand.
        hId = _newHouseholdId();
        await _firestore.collection('households').doc(hId).set({
          'name': householdName,
          'members': [user.uid],
          'admin': user.uid,
          'adultsCount': adultsCount,
          'childrenCount': childrenCount,
          'preferences': preferences,
          'createdAt': FieldValue.serverTimestamp(),
        });
        if (!isSameUser()) return signedOut;
        state = state.copyWith(householdId: hId);
      }

      final household = _firestore.collection('households').doc(hId);
      final batch = _firestore.batch();
      batch.set(
        household,
        {
          'name': householdName,
          'adultsCount': adultsCount,
          'childrenCount': childrenCount,
          'preferences': preferences,
        },
        SetOptions(merge: true),
      );
      batch.set(
        _firestore.collection('users').doc(user.uid),
        {
          'displayName': user.displayName ?? user.email,
          'email': user.email,
          'householdId': hId,
          'hasCompletedOnboarding': true,
          'mealTypes': mealTypeKeys,
        },
        SetOptions(merge: true),
      );

      // Dagens dokument og dagsnavn i madplanen.
      final loc = locate(DateTime.now());
      void planMeal({String? recipeId, String? directEntry}) {
        batch.set(
          household.collection('meal_plans').doc(loc.weekId),
          {
            'days': {
              loc.dayName: {
                slot.key: {'recipeId': recipeId, 'directEntry': directEntry}
              }
            }
          },
          SetOptions(merge: true),
        );
      }

      void addGrocery({
        required String name,
        required String category,
        required String quantity,
        required String unit,
      }) {
        batch.set(household.collection('grocery_list').doc(), {
          'name': name,
          'category': category,
          'quantity': quantity,
          'unit': unit,
          'source': 'meal_plan',
          'isChecked': false,
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        });
        ItemHistoryWriter.addToBatch(
          batch,
          _firestore,
          hId,
          name: name,
          category: category,
          unit: unit,
          quantity: quantity,
        );
      }

      if (recipe != null) {
        final recipeRef = _firestore.collection('recipes').doc();
        batch.set(recipeRef, {
          'title': recipe.title,
          'imageUrl': recipe.imageUrl,
          'calories': recipe.calories,
          'time': recipe.time,
          'category': recipe.category.toString(),
          'ingredients': recipe.ingredients
              .map((i) => {
                    'name': i.name,
                    'quantity': i.quantity,
                    'unit': i.unit,
                    'category': i.category,
                  })
              .toList(),
          'instructions': recipe.instructions,
          'createdAt': FieldValue.serverTimestamp(),
          'householdId': hId,
          'createdBy': user.uid,
        });
        planMeal(recipeId: recipeRef.id);
        for (final ing in recipe.ingredients) {
          addGrocery(
            name: ing.name,
            category: ing.category,
            quantity: formatQuantity(ing.quantity),
            unit: ing.unit,
          );
        }
      } else if (customMeal != null && customMeal.trim().isNotEmpty) {
        planMeal(directEntry: customMeal.trim());
        addGrocery(name: customMeal.trim(), category: 'Måltider', quantity: '1', unit: 'stk');
      }

      await batch.commit();
      saved = true;
      if (!isSameUser()) return signedOut;

      // Snapshottet med de nye felter er måske ikke nået frem endnu.
      _latestUserData = {
        ...?_latestUserData,
        'householdId': hId,
        'hasCompletedOnboarding': true,
        'mealTypes': mealTypeKeys,
      };
      state = state.copyWith(
        householdId: hId,
        householdName: householdName,
        adultsCount: adultsCount,
        childrenCount: childrenCount,
        preferences: preferences,
        mealTypes: ordered,
        hasCompletedOnboarding: true,
        isLoading: false,
      );
      return null;
    } catch (e) {
      developer.log('FEJL ved gennemførelse af onboarding', error: e, name: 'household_provider');
      if (!isSameUser()) return signedOut;
      state = state.copyWith(isLoading: false);
      return 'Kunne ikke gemme din opsætning. Tjek din forbindelse, og prøv igen.';
    } finally {
      if (_onboardingInFlightFor == user.uid) _onboardingInFlightFor = null;
      if (isSameUser()) {
        if (!saved) {
          // Det afviste batch kan stadig stå i det seneste snapshot; serverens
          // tilbagerulning kommer først efter fejlen.
          _latestUserData = userDataBefore;
        } else if (_hasUserSnapshot) {
          _applyUserData(_latestUserData);
        }
      }
    }
  }

  /// Melder brugeren ind i den husstand, som invitationskoden [input] hører til.
  /// Er brugeren allerede i en husstand, forlades den samtidig.
  Future<void> joinHousehold(String input) async {
    final user = _auth.currentUser;
    if (user == null) return;

    final code = normalizeJoinCode(input);
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      String? householdId;
      if (code.length == joinCodeLength) {
        final codeDoc = await _firestore.collection('join_codes').doc(code).get();
        final expiresAt = codeDoc.data()?['expiresAt'];
        if (expiresAt is Timestamp && expiresAt.toDate().isAfter(DateTime.now())) {
          householdId = codeDoc.data()?['householdId'] as String?;
        }
      }

      if (householdId == null) {
        developer.log('Ugyldig eller udløbet kode', name: 'household_provider');
        state = state.copyWith(isLoading: false, error: 'Koden er ugyldig eller udløbet');
        return;
      }
      if (householdId == state.householdId) {
        state = state.copyWith(isLoading: false);
        return;
      }

      await _switchHousehold(householdId, proof: {'type': 'code', 'id': code});
    } catch (e) {
      developer.log('FEJL ved tilslutning til husstand', error: e, name: 'household_provider');
      state = state.copyWith(isLoading: false, error: 'Kunne ikke tilslutte til husstand');
    }
  }

  /// Laver en invitationskode til den nuværende husstand, som andre kan
  /// indtaste. Returnerer null (og sætter en fejl) hvis det mislykkes.
  Future<String?> createJoinCode() async {
    final user = _auth.currentUser;
    final householdId = state.householdId;
    if (user == null || householdId == null) return null;

    try {
      final code = generateSecureCode(joinCodeLength);
      await _firestore.collection('join_codes').doc(code).set({
        'householdId': householdId,
        'createdBy': user.uid,
        'createdAt': FieldValue.serverTimestamp(),
        'expiresAt': Timestamp.fromDate(DateTime.now().add(joinCodeValidity)),
      });
      return code;
    } catch (e) {
      developer.log('FEJL ved oprettelse af invitationskode', error: e, name: 'household_provider');
      state = state.copyWith(error: 'Kunne ikke lave en invitationskode');
      return null;
    }
  }

  /// Forlader husstanden og giver brugeren en ny, tom husstand i samme
  /// batch. Er brugeren ejer, gives ejerskabet videre.
  ///
  /// Kun muligt, når der er andre medlemmer — ellers ville husstandens
  /// indkøbsliste, madplaner og opskrifter ligge tilbage uden nogen, der kan
  /// se eller slette dem. Returnerer en fejlbesked, eller null hvis det lykkedes.
  Future<String?> leaveHousehold() async {
    final user = _auth.currentUser;
    final hId = state.householdId;
    if (user == null || hId == null) return 'Du er ikke medlem af en husstand.';
    if (!state.members.any((m) => m != user.uid)) {
      return 'Du er eneste medlem af husstanden og kan ikke forlade den.';
    }

    try {
      final batch = _firestore.batch();
      _addLeaveToBatch(batch, hId, user.uid);
      final newId = _addFreshHouseholdToBatch(batch, user);
      await _commitMembershipChange(batch, householdIdAfter: newId);
      return null;
    } catch (e) {
      developer.log('FEJL ved udmeldelse af husstand', error: e, name: 'household_provider');
      return 'Kunne ikke forlade husstanden. Tjek din forbindelse, og prøv igen.';
    }
  }

  /// Ejeren fjerner [uid] fra husstanden. Alle aktive invitationskoder
  /// slettes i samme batch, så den fjernede ikke kan bruge en kode, de har
  /// gemt, til at komme ind igen. Returnerer en fejlbesked eller null.
  Future<String?> removeMember(String uid) async {
    final me = _auth.currentUser;
    final hId = state.householdId;
    if (me == null || hId == null || state.adminUid != me.uid) {
      return 'Kun ejeren kan fjerne medlemmer.';
    }
    if (uid == me.uid || !state.members.contains(uid)) {
      return 'Medlemmet findes ikke i husstanden.';
    }

    try {
      final codes =
          await _firestore.collection('join_codes').where('householdId', isEqualTo: hId).get();
      final codeRefs = codes.docs.map((d) => d.reference).toList();

      var batch = _firestore.batch();
      batch.update(_firestore.collection('households').doc(hId), {
        'members': FieldValue.arrayRemove([uid]),
      });
      // Et batch rummer højst 500 skrivninger. Er der (usandsynligt) flere
      // koder, slettes resten bagefter.
      var inBatch = 1;
      for (final ref in codeRefs) {
        if (inBatch == _batchLimit) {
          await batch.commit();
          batch = _firestore.batch();
          inBatch = 0;
        }
        batch.delete(ref);
        inBatch++;
      }
      await batch.commit();
      return null;
    } catch (e) {
      developer.log('FEJL ved fjernelse af medlem', error: e, name: 'household_provider');
      return 'Kunne ikke fjerne medlemmet. Tjek din forbindelse, og prøv igen.';
    }
  }

  /// Gemmer husstandens størrelse og madpræferencer. Returnerer en
  /// fejlbesked eller null.
  Future<String?> updatePreferences({
    required int adultsCount,
    required int childrenCount,
    required List<String> preferences,
    int? mealPlanStartWeekday,
  }) async {
    final hId = state.householdId;
    if (hId == null) return 'Du er ikke medlem af en husstand.';
    try {
      await _firestore.collection('households').doc(hId).update({
        'adultsCount': adultsCount,
        'childrenCount': childrenCount,
        'preferences': preferences,
        // Skrives kun når den er valgt; ellers røres feltet ikke.
        if (mealPlanStartWeekday != null) 'mealPlanStartWeekday': mealPlanStartWeekday,
      });
      return null;
    } catch (e) {
      developer.log('FEJL ved opdatering af præferencer', error: e, name: 'household_provider');
      return 'Kunne ikke gemme. Tjek din forbindelse, og prøv igen.';
    }
  }

  Future<void> acceptInvitation(String invitationId) async {
    try {
      final user = _auth.currentUser;
      if (user == null) return;

      state = state.copyWith(isLoading: true, clearError: true);

      final inviteRef = _firestore.collection('invitations').doc(invitationId);
      final inviteDoc = await inviteRef.get();
      if (!inviteDoc.exists) {
        state = state.copyWith(isLoading: false, error: 'Invitationen findes ikke længere');
        return;
      }

      final data = inviteDoc.data()!;
      final targetEmail = data['toUserEmail'] as String?;

      if (targetEmail != user.email?.toLowerCase()) {
        throw Exception('Sikkerhedsfejl: Invitation tilhører ikke denne bruger');
      }

      final householdId = data['fromHouseholdId'] as String;

      if (householdId == state.householdId) {
        // Allerede medlem — marker bare invitationen som besvaret.
        await inviteRef.update({'status': 'accepted'});
        state = state.copyWith(isLoading: false);
        return;
      }

      // Skift husstand og accepter invitationen i ét batch. Reglerne tjekker,
      // at invitationen stadig er 'pending', når vi melder os ind.
      await _switchHousehold(
        householdId,
        proof: {'type': 'invite', 'id': invitationId},
        acceptInvitationId: invitationId,
      );
    } catch (e) {
      developer.log('FEJL ved accept af invitation', error: e, name: 'household_provider');
      state = state.copyWith(isLoading: false, error: 'Kunne ikke acceptere invitation');
    }
  }

  Future<void> declineInvitation(String invitationId) async {
    try {
      await _firestore.collection('invitations').doc(invitationId).update({
        'status': 'declined',
      });
    } catch (e) {
      developer.log('FEJL ved afvisning af invitation', error: e, name: 'household_provider');
      state = state.copyWith(error: 'Kunne ikke afvise invitation');
    }
  }
}

final householdProvider = StateNotifierProvider<HouseholdNotifier, HouseholdState>((ref) {
  return HouseholdNotifier();
});

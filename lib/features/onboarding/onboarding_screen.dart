import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:gap/gap.dart';
import '../../core/models/meal_type.dart';
import '../../core/models/recipe.dart';
import '../auth/auth_provider.dart';
import '../meal_plan/meal_type_picker.dart';
import '../profile/household_provider.dart';
import 'household_setup_widgets.dart';
import 'starter_recipes.dart';
import '../../core/theme/theme_context.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  static const _stepCount = 4;
  static const _mealTypesStep = 1;
  static const _lastStep = _stepCount - 1;

  final _pageController = PageController();
  int _currentStep = 0;

  // Step 1 data
  late TextEditingController _householdNameController;
  int _adultsCount = 2;
  int _childrenCount = 2;

  // Step 2 data
  Set<MealType> _mealTypes = {MealType.dinner};

  // Step 3 data
  final Set<String> _selectedPreferences = {'Børnevenligt', 'Hurtigt & nemt (<30 min)'};

  // Step 4 data
  Recipe? _selectedStarterRecipe = starterRecipes.first;
  bool _isCustomMeal = false;
  final _customMealController = TextEditingController();
  final _customMealFocusNode = FocusNode();
  String? _customMealError;
  String? _submitError;
  bool _isSubmitting = false;

  MealType get _firstMeal => firstMealFor(_mealTypes);

  /// Starter-opskrifterne er aftensretter; uden aftensmad skriver man selv.
  bool get _usesCustomMeal => _isCustomMeal || _firstMeal != MealType.dinner;

  bool get _isMissingMealType => _currentStep == _mealTypesStep && _mealTypes.isEmpty;

  @override
  void initState() {
    super.initState();
    final auth = ref.read(authProvider);
    final defaultName = auth.user?.displayName != null
        ? 'Familien ${auth.user!.displayName!.split(' ').last}\'s Skafferi'
        : 'Mit Skafferi';
    _householdNameController = TextEditingController(text: defaultName);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _householdNameController.dispose();
    _customMealController.dispose();
    _customMealFocusNode.dispose();
    super.dispose();
  }

  void _nextPage() {
    if (_currentStep < _lastStep) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _previousPage() {
    if (_currentStep > 0) {
      _pageController.previousPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  /// Afslutter onboardingen. Med [skipMeal] lægges intet i madplanen.
  Future<void> _finishOnboarding({bool skipMeal = false}) async {
    if (_isSubmitting) return;
    final customMeal = _customMealController.text.trim();
    if (!skipMeal && _usesCustomMeal && customMeal.isEmpty) {
      setState(() {
        _customMealError = _firstMeal == MealType.dinner
            ? 'Indtast venligst et måltid, eller vælg en opskrift ovenfor'
            : 'Indtast venligst et måltid, eller tryk på Spring over';
      });
      return;
    }

    // Hentes før ventetiden: routeren kan nå at fjerne skærmen ved succes.
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _isSubmitting = true;
      _submitError = null;
    });
    final householdName = _householdNameController.text.trim();
    final error = await ref.read(householdProvider.notifier).completeOnboarding(
          householdName: householdName.isEmpty ? 'Mit Skafferi' : householdName,
          adultsCount: _adultsCount,
          childrenCount: _childrenCount,
          preferences: _selectedPreferences.toList(),
          mealTypes: _mealTypes,
          starterRecipe: skipMeal || _usesCustomMeal ? null : _selectedStarterRecipe,
          customMeal: skipMeal || !_usesCustomMeal ? null : customMeal,
        );

    if (error != null) {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _submitError = error;
        });
      }
      return;
    }
    if (mounted) {
      setState(() => _isSubmitting = false);
      context.go('/');
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(skipMeal
            ? '🎉 Velkommen til dit Skafferi! Din profil er nu oprettet.'
            : '🎉 Velkommen til dit Skafferi! Vi har gjort madplanen og indkøbslisten klar til dig.'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  /// Stor systemskrift: knapperne i bundlinjen stables.
  bool get _hasLargeText => MediaQuery.textScalerOf(context).scale(1) > 1.3;

  @override
  Widget build(BuildContext context) {
    // Med stor skrift og åbent tastatur ville bundlinjen skjule det felt, man
    // skriver i. Den er tilbage, så snart tastaturet lukkes.
    final hideBottomBar = _hasLargeText && MediaQuery.viewInsetsOf(context).bottom > 0;
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      behavior: HitTestBehavior.translucent,
      child: Scaffold(
        backgroundColor: context.colors.surface,
        body: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  physics: const NeverScrollableScrollPhysics(),
                  onPageChanged: (page) => setState(() {
                    _currentStep = page;
                    _submitError = null;
                  }),
                  children: [
                    _buildHouseholdStep(),
                    _buildMealTypesStep(),
                    _buildPreferencesStep(),
                    _buildFirstMealStep(),
                  ],
                ),
              ),
              if (!hideBottomBar) _buildBottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Wrap: ved stor systemskrift rykker trintallet ned i stedet for at
          // løbe ud af skærmen.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.asset('assets/images/logo.png', height: 28),
                    const Gap(8),
                    Flexible(
                      child: Text(
                        'Skafferiet',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text.titleMedium?.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: context.colors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_currentStep == _lastStep)
                  TextButton(
                    onPressed: _isSubmitting ? null : () => _finishOnboarding(skipMeal: true),
                    child: Text(
                      'Spring over',
                      style: TextStyle(
                        color: context.colors.outline,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                else
                  Text(
                    'Trin ${_currentStep + 1} af $_stepCount',
                    style: context.text.titleSmall?.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.colors.outline,
                    ),
                  ),
              ],
            ),
          ),
          const Gap(16),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: (_currentStep + 1) / _stepCount,
              minHeight: 6,
              backgroundColor: context.colors.surfaceContainerHigh,
              valueColor: AlwaysStoppedAnimation<Color>(context.colors.primary),
            ),
          ),
        ],
      ),
    );
  }

  // ── Step 1: Hvem spiser med? ───────────────────────────────────────────────
  Widget _buildHouseholdStep() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.colors.primaryContainer.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.family_restroom_rounded, color: context.colors.primary, size: 32),
          ),
          const Gap(16),
          Text(
            'Hvem spiser med?',
            style: context.text.headlineLarge?.copyWith(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(8),
          Text(
            'Giv jeres husstand et navn og fortæl, hvor mange I typisk er ved middagsbordet.',
            style: TextStyle(
              fontSize: 15,
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const Gap(28),
          Text(
            'Husstandens navn',
            style: context.text.titleSmall?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(8),
          TextFormField(
            controller: _householdNameController,
            decoration: InputDecoration(
              hintText: 'F.eks. Familien Jensens Skafferi',
              prefixIcon: Icon(Icons.home_outlined, color: context.colors.primary),
              filled: true,
              fillColor: context.colors.surfaceContainerLowest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: context.colors.outlineVariant),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: context.colors.outlineVariant),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: context.colors.primary, width: 2),
              ),
            ),
          ),
          const Gap(28),
          Text(
            'Familiestørrelse',
            style: context.text.titleSmall?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(12),
          CounterCard(
            title: 'Voksne',
            subtitle: '13+ år',
            count: _adultsCount,
            canDecrement: _adultsCount + _childrenCount > 1,
            onChanged: (val) => setState(() => _adultsCount = val),
          ),
          const Gap(12),
          CounterCard(
            title: 'Børn',
            subtitle: '0-12 år',
            count: _childrenCount,
            canDecrement: _adultsCount + _childrenCount > 1,
            onChanged: (val) => setState(() => _childrenCount = val),
          ),
          const Gap(12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: context.colors.primaryContainer.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 18, color: context.colors.primary),
                const Gap(8),
                Expanded(
                  child: Text(
                    'Giver ca. ${_adultsCount + _childrenCount} portioner pr. opskrift',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: context.colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Step 2: Måltider ────────────────────────────────────────────────────────
  Widget _buildMealTypesStep() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.colors.primaryContainer.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.calendar_month_rounded, color: context.colors.primary, size: 32),
          ),
          const Gap(16),
          Text(
            'Hvilke måltider vil du planlægge?',
            style: context.text.headlineLarge?.copyWith(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(8),
          Text(
            'Du kan altid ændre det senere under Mine måltider i madplanen.',
            style: TextStyle(
              fontSize: 15,
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          if (_mealTypes.isEmpty) ...[
            const Gap(16),
            Semantics(
              liveRegion: true,
              child: Text(
                'Vælg mindst ét måltid for at fortsætte.',
                style: context.text.bodyMedium?.copyWith(color: context.colors.error),
              ),
            ),
          ],
          const Gap(24),
          MealTypePicker(
            selected: _mealTypes,
            keepOne: false,
            asCards: true,
            onChanged: (types) => setState(() {
              _mealTypes = types;
              _customMealError = null;
            }),
          ),
        ],
      ),
    );
  }

  // ── Step 3: Familiens madstil ───────────────────────────────────────────────
  Widget _buildPreferencesStep() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.colors.primaryContainer.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.restaurant_menu_rounded, color: context.colors.primary, size: 32),
          ),
          const Gap(16),
          Text(
            'Familiens madstil',
            style: context.text.headlineLarge?.copyWith(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(8),
          Text(
            'Vælg de temaer, der bedst beskriver jeres hverdag. Vælg én, flere eller spring over (valgfrit).',
            style: TextStyle(
              fontSize: 15,
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const Gap(28),
          PreferenceChips(
            selected: _selectedPreferences,
            onToggle: (label) => setState(() {
              if (!_selectedPreferences.remove(label)) _selectedPreferences.add(label);
            }),
          ),
        ],
      ),
    );
  }

  // ── Step 4: Første måltid ───────────────────────────────────────────────────
  Widget _buildFirstMealStep() {
    final meal = _firstMeal;
    final isDinner = meal == MealType.dinner;
    final isCustom = _usesCustomMeal;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.colors.primaryContainer.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(isDinner ? Icons.dinner_dining_rounded : meal.icon, color: context.colors.primary, size: 32),
          ),
          const Gap(16),
          Text(
            isDinner ? 'Hvad skal I have i aften?' : '${meal.label} i dag',
            style: context.text.headlineLarge?.copyWith(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: context.colors.onSurface,
            ),
          ),
          const Gap(8),
          Text(
            isDinner
                ? 'Vælg et måltid, så lægger vi det i madplanen og overfører ingredienserne til indkøbslisten med det samme.'
                : 'Skriv, hvad I skal have, så lægger vi det i madplanen og på indkøbslisten med det samme.',
            style: TextStyle(
              fontSize: 15,
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const Gap(24),
          if (isDinner)
            ...starterRecipes.map((recipe) {
            final isSelected = !_isCustomMeal && _selectedStarterRecipe?.id == recipe.id;

            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: InkWell(
                onTap: () {
                  setState(() {
                    _isCustomMeal = false;
                    _selectedStarterRecipe = recipe;
                  });
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? context.colors.primaryContainer.withValues(alpha: 0.08)
                        : context.colors.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isSelected ? context.colors.primary : context.colors.outlineVariant,
                      width: isSelected ? 2 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.network(
                          recipe.imageUrl ?? '',
                          width: 64,
                          height: 64,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            width: 64,
                            height: 64,
                            color: context.colors.surfaceContainerHigh,
                            child: Icon(Icons.restaurant, color: context.colors.outline),
                          ),
                        ),
                      ),
                      const Gap(14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              recipe.title,
                              style: context.text.titleSmall?.copyWith(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: context.colors.onSurface,
                              ),
                            ),
                            const Gap(4),
                            Text(
                              '🔥 ${recipe.calories} kcal • ⏱️ ${recipe.time}',
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: context.colors.onSurfaceVariant,
                                  ),
                            ),
                            const Gap(4),
                            Text(
                              '${recipe.ingredients.length} ingredienser til indkøb',
                              style: TextStyle(fontSize: 12, color: context.colors.primary),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
                        color: isSelected ? context.colors.primary : context.colors.outline,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
          const Gap(12),
          InkWell(
            // Hele kortet giver fokus til feltet, også når det er eneste valg.
            onTap: () {
              if (isDinner) setState(() => _isCustomMeal = true);
              _customMealFocusNode.requestFocus();
            },
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isCustom
                    ? context.colors.primaryContainer.withValues(alpha: 0.08)
                    : context.colors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isCustom ? context.colors.primary : context.colors.outlineVariant,
                  width: isCustom ? 2 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.colors.secondaryFixed,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.edit_note, color: context.colors.secondary, size: 24),
                      ),
                      const Gap(14),
                      Expanded(
                        child: Text(
                          isDinner ? 'Eller skriv jeres eget måltid' : 'Skriv jeres eget måltid',
                          style: context.text.titleSmall?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: context.colors.onSurface,
                          ),
                        ),
                      ),
                      // Uden andre valg giver en radioknap ingen mening.
                      if (isDinner)
                        Icon(
                          isCustom ? Icons.radio_button_checked : Icons.radio_button_off,
                          color: isCustom ? context.colors.primary : context.colors.outline,
                        ),
                    ],
                  ),
                  if (isCustom) ...[
                    const Gap(14),
                    TextFormField(
                      controller: _customMealController,
                      focusNode: _customMealFocusNode,
                      onChanged: (_) {
                        if (_customMealError != null) {
                          setState(() => _customMealError = null);
                        }
                      },
                      decoration: InputDecoration(
                        hintText: switch (meal) {
                          MealType.breakfast => 'F.eks. Havregrød med æble',
                          MealType.lunch => 'F.eks. Rugbrødsmadder med æg',
                          MealType.dinner => 'F.eks. Hakkebøffer med bløde løg',
                          MealType.snack => 'F.eks. Gulerødder med hummus',
                        },
                        errorText: _customMealError,
                        filled: true,
                        fillColor: context.colors.surfaceContainerLowest,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: context.colors.outlineVariant),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    // Ved stor systemskrift er der ikke plads til to knapper side om side.
    final stacked = _hasLargeText;
    final backButton = OutlinedButton(
      onPressed: _isSubmitting ? null : _previousPage,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: context.colors.outlineVariant),
      ),
      child: const Text('Tilbage'),
    );
    final forwardButton = FilledButton(
      onPressed: _isSubmitting || _isMissingMealType
          ? null
          : () {
              if (_currentStep < _lastStep) {
                _nextPage();
              } else {
                _finishOnboarding();
              }
            },
      style: FilledButton.styleFrom(
        backgroundColor: context.colors.primary,
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: _isSubmitting
          ? SizedBox(
              height: 20,
              width: 20,
              child: CircularProgressIndicator(color: context.colors.onPrimary, strokeWidth: 2),
            )
          : Text(
              _currentStep == _lastStep ? 'Færdiggør og åbn Skafferiet' : 'Næste',
              textAlign: TextAlign.center,
              style: context.text.titleMedium?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: context.colors.surfaceContainerLowest,
              ),
            ),
    );

    return Container(
      // Højst knap halvdelen af skærmen; resten kan rulles frem.
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLowest,
        boxShadow: [
          BoxShadow(
            color: context.colors.shadow.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_submitError != null) ...[
              Semantics(
                liveRegion: true,
                child: Text(
                  _submitError!,
                  style: context.text.bodyMedium?.copyWith(color: context.colors.error),
                ),
              ),
              const Gap(12),
            ],
            if (stacked) ...[
              forwardButton,
              if (_currentStep > 0) ...[const Gap(8), backButton],
            ] else
              Row(
                children: [
                  if (_currentStep > 0) ...[backButton, const Gap(12)],
                  Expanded(child: forwardButton),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

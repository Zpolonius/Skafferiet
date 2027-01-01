import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:go_router/go_router.dart';
import '../moderation/moderation_provider.dart';
import '../moderation/report_recipe_sheet.dart';
import '../profile/household_provider.dart';
import '../recipes/community_recipes_provider.dart';
import '../recipes/recipes_provider.dart';
import '../grocery/grocery_provider.dart';
import '../../core/models/recipe.dart';
import '../../core/services/recipe_sharing.dart';
import '../../core/models/grocery_item.dart';
import '../../shared/widgets/add_to_meal_plan_sheet.dart';
import 'package:uuid/uuid.dart';
import '../../shared/widgets/app_bottom_sheet.dart';
import 'edit_recipe_screen.dart';
import 'rating_widgets.dart';
import 'recipe_form_widgets.dart';
import '../../shared/utils/number_format.dart';
import '../../core/theme/theme_context.dart';

/// Tilføjer opskriftens ingredienser til indkøbslisten og viser en SnackBar.
void addRecipeIngredientsToShoppingList(
  BuildContext context,
  WidgetRef ref,
  Recipe recipe,
) {
  final messenger = ScaffoldMessenger.of(context);
  final colors = context.colors;
  final added = ref.read(groceryListProvider.notifier).addItems([
    for (final ing in recipe.ingredients)
      GroceryItem(
        id: const Uuid().v4(),
        name: ing.name,
        category: ing.category,
        quantity: formatQuantity(ing.quantity),
        unit: ing.unit,
        source: 'recipe',
        createdAt: DateTime.now(),
      ),
  ]);

  messenger.showSnackBar(
    SnackBar(
      content: Text('${recipe.ingredients.length} ingredienser tilføjet til indkøbslisten'),
      backgroundColor: colors.primary,
      behavior: SnackBarBehavior.floating,
    ),
  );
  // Der ventes ikke på serveren (virker også offline); en fejl vises bagefter.
  unawaited(added.catchError((Object e) {
    developer.log('Kunne ikke tilføje ingredienser', error: e, name: 'recipes');
    if (!messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Kunne ikke tilføje ingredienserne. Tjek din forbindelse.'),
        backgroundColor: colors.error,
        behavior: SnackBarBehavior.floating,
      ));
  }));
}

class RecipeDetailScreen extends ConsumerWidget {
  final String recipeId;

  const RecipeDetailScreen({super.key, required this.recipeId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recipes = ref.watch(recipesProvider);
    return Scaffold(
      body: recipes.when(
        data: (recipeList) {
          final own = recipeList.where((r) => r.id == recipeId);
          if (own.isNotEmpty) {
            return _content(context, ref, own.first, recipeList, foreign: false);
          }
          // Ikke i husstandens egen liste: en delt opskrift fra Fællesskab.
          return _SharedRecipeLoader(
            recipeId: recipeId,
            builder: (recipe, foreign, createdByMe) => _content(
                context, ref, recipe, recipeList,
                foreign: foreign, createdByMe: createdByMe),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text('Fejl: $err')),
      ),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref, Recipe recipe, List<Recipe> ownRecipes,
      {required bool foreign, bool createdByMe = false}) {
    return CustomScrollView(
            slivers: [
              // Header with Image
          SliverAppBar(
            expandedHeight: 300,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              background: CachedNetworkImage(
                imageUrl: recipe.imageUrl ?? 'https://via.placeholder.com/400x300',
                fit: BoxFit.cover,
                placeholder: (context, url) => Container(
                  color: context.colors.surfaceContainerHigh,
                  child: const Center(child: CircularProgressIndicator()),
                ),
                errorWidget: (context, url, error) => const Icon(Icons.error),
              ),
            ),
            leading: Padding(
              padding: const EdgeInsets.all(8.0),
              child: CircleAvatar(
                backgroundColor: context.colors.surfaceContainerLowest.withValues(alpha: 0.9),
                child: IconButton(
                  icon: Icon(Icons.arrow_back, color: context.colors.onSurface),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            actions: [
              // Rapportér / blokér: kun på andre husstandes opskrifter (#52).
              if (foreign && !createdByMe)
                Padding(
                  padding: const EdgeInsets.all(4.0),
                  // 48 x 48 dp trykflade.
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: context.colors.surfaceContainerLowest.withValues(alpha: 0.9),
                    ),
                    child: PopupMenuButton<_RecipeMenuAction>(
                      tooltip: 'Flere valg',
                      icon: Icon(Icons.more_vert, color: context.colors.onSurface),
                      onSelected: (action) => switch (action) {
                        _RecipeMenuAction.report => _report(context, ref, recipe),
                        _RecipeMenuAction.block => _confirmBlock(context, ref, recipe),
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: _RecipeMenuAction.report,
                          child: Text('Rapportér opskrift'),
                        ),
                        if (recipe.createdBy != null)
                          PopupMenuItem(
                            value: _RecipeMenuAction.block,
                            child: Text('Blokér ${_authorLabel(recipe)}'),
                          ),
                      ],
                    ),
                  ),
                ),
              if (!foreign)
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: CircleAvatar(
                    backgroundColor: context.colors.surfaceContainerLowest.withValues(alpha: 0.9),
                    child: IconButton(
                      icon: Icon(Icons.edit, color: context.colors.onSurface),
                      tooltip: 'Rediger opskrift',
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (context) => EditRecipeScreen(recipe: recipe)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          
          SliverPadding(
            padding: const EdgeInsets.all(20),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // Wrap i stedet for Row, så tid/portioner ombrydes på smalle skærme.
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: context.colors.primaryContainer.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        recipe.category.name.toUpperCase(),
                        style: context.text.bodySmall?.copyWith(
                          color: context.colors.primary,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                    if (recipe.isShared && !foreign) const SharedBadge(),
                    if (recipe.isHidden && !foreign) const RemovedBadge(),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (recipe.time.trim().isNotEmpty) ...[
                          Icon(Icons.schedule, size: 18, color: context.colors.outline),
                          const SizedBox(width: 4),
                          Text(recipe.time, style: Theme.of(context).textTheme.labelSmall),
                        ],
                        if (recipe.servings != null) ...[
                          const SizedBox(width: 12),
                          Icon(Icons.people_outline, size: 18, color: context.colors.outline),
                          const SizedBox(width: 4),
                          Text(
                            recipe.servings == 1 ? '1 portion' : '${recipe.servings} portioner',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  recipe.title,
                  style: Theme.of(context).textTheme.displayLarge,
                ),
                if (foreign) ...[
                  const SizedBox(height: 8),
                  AuthorLabel(name: recipe.authorName),
                ],
                RatingSection(recipe: recipe),
                if (recipe.hasNutrition) ...[
                  const SizedBox(height: 20),
                  _NutritionSummary(recipe: recipe),
                ],
                const SizedBox(height: 24),
                
                // Action Buttons
                if (foreign) ...[
                  SizedBox(
                    width: double.infinity,
                    child: createdByMe
                        // Skaberen har forladt husstanden: kan stadig stoppe delingen.
                        ? OutlinedButton.icon(
                            key: const Key('stop-sharing-recipe'),
                            onPressed: () => _confirmStopSharing(context, ref, recipe),
                            icon: const Icon(Icons.public_off_outlined),
                            label: const Text('Stop med at dele'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                          )
                        : OutlinedButton.icon(
                            key: const Key('save-shared-recipe'),
                            onPressed: () => _saveCopy(context, ref, recipe, ownRecipes),
                            icon: const Icon(Icons.bookmark_add_outlined),
                            label: const Text('Gem i vores opskrifter'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                          ),
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _addIngredientsToList(context, ref, recipe),
                        icon: const Icon(Icons.shopping_basket),
                        label: const Text('Tilføj til indkøb'),
                        style: FilledButton.styleFrom(
                          backgroundColor: context.colors.primaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _showAddToMealPlan(context, ref, recipe, foreign: foreign),
                        icon: const Icon(Icons.calendar_today),
                        label: const Text('Til madplan'),
                        style: FilledButton.styleFrom(
                          backgroundColor: context.colors.secondaryContainer,
                          foregroundColor: context.colors.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                
                const SizedBox(height: 32),
                Text(
                  'Ingredienser',
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                const SizedBox(height: 16),
                ...recipe.ingredients.map((ing) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: context.colors.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          ing.name,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      Text(
                        formatIngredientAmount(ing),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.colors.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ],
                  ),
                )),
                if (recipe.instructions.isNotEmpty) ...[
                  const SizedBox(height: 32),
                  RecipeInstructions(steps: recipe.instructions),
                ],
                const SizedBox(height: 100),
              ]),
            ),
          ),
        ],
    );
  }

  void _addIngredientsToList(BuildContext context, WidgetRef ref, dynamic recipe) {
    addRecipeIngredientsToShoppingList(context, ref, recipe);
  }

  void _showAddToMealPlan(BuildContext context, WidgetRef ref, Recipe recipe,
      {required bool foreign}) {
    showAppBottomSheet(
      context: context,
      builder: (context) => AddToMealPlanSheet(
        recipe: recipe,
        // En delt opskrift gemmes først som kopi i husstanden, så madplanen
        // aldrig peger på en anden husstands opskrift.
        resolveRecipe: foreign
            ? (r) => ref.read(recipesProvider.notifier).copyToHousehold(r)
            : null,
      ),
    );
  }

  /// Forfatterens fornavn til menu og dialog.
  static String _authorLabel(Recipe recipe) => authorFirstName(recipe.authorName);

  Future<void> _report(BuildContext context, WidgetRef ref, Recipe recipe) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final sent = await showReportRecipeSheet(context, recipeId: recipe.id);
    if (sent != true) return;
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Tak – vi kigger på det'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    // Opskriften er nu skjult for den, der rapporterede.
    if (navigator.canPop()) navigator.pop();
  }

  Future<void> _confirmBlock(BuildContext context, WidgetRef ref, Recipe recipe) async {
    final authorUid = recipe.createdBy;
    if (authorUid == null) return;
    final who = _authorLabel(recipe);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final colors = context.colors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Blokér $who?'),
        content: Text(
          'Alle opskrifter fra $who skjules for dig i Fællesskab og søgning. '
          'Du kan fortryde under Profil → Blokerede brugere. Opskrifter, I '
          'allerede har gemt, bliver hos jer.',
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuller'),
          ),
          FilledButton(
            key: const Key('confirm-block-author'),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Blokér'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(moderationServiceProvider)
          .blockAuthor(authorUid: authorUid, name: recipe.authorName);
      messenger.showSnackBar(
        SnackBar(
          content: Text('$who er blokeret. Fortryd under Profil → Blokerede brugere.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (navigator.canPop()) navigator.pop();
    } catch (_) {
      messenger.showSnackBar(
        SnackBar(
          content: const Text('Kunne ikke blokere. Prøv igen.'),
          backgroundColor: colors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _confirmStopSharing(BuildContext context, WidgetRef ref, Recipe recipe) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final colors = context.colors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop med at dele?'),
        content: const Text(
          'Opskriften bliver skjult for andre brugere, og dit fornavn fjernes fra den. '
          'Kopier, andre allerede har gemt, bliver hos dem.',
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuller'),
          ),
          FilledButton(
            key: const Key('confirm-stop-sharing'),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Stop med at dele'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(recipesProvider.notifier).stopSharing(recipe.id);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Opskriften deles ikke længere'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      // Opskriften tilhører en anden husstand og kan ikke længere læses.
      if (navigator.canPop()) navigator.pop();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Kunne ikke stoppe delingen: $e'),
          backgroundColor: colors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _saveCopy(
      BuildContext context, WidgetRef ref, Recipe recipe, List<Recipe> ownRecipes) async {
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.maybeOf(context);
    final colors = context.colors;
    final alreadySaved = ownRecipes.any((r) => r.copiedFrom == recipe.id);
    try {
      final copy = await ref.read(recipesProvider.notifier).copyToHousehold(recipe);
      messenger.showSnackBar(
        SnackBar(
          content: Text(alreadySaved
              ? 'Opskriften er allerede gemt i jeres opskrifter'
              : 'Gemt i jeres opskrifter'),
          behavior: SnackBarBehavior.floating,
          action: router == null
              ? null
              : SnackBarAction(
                  label: 'Åbn',
                  onPressed: () => router.push('/recipes/${copy.id}'),
                ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Kunne ikke gemme opskriften: $e'),
          backgroundColor: colors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }
}

/// Henter en opskrift der ikke ligger i husstandens egen liste (en delt
/// opskrift fra Fællesskab) og viser den med [builder]. `foreign` er sand, når
/// opskriften tilhører en anden husstand.
class _SharedRecipeLoader extends ConsumerWidget {
  final String recipeId;
  final Widget Function(Recipe recipe, bool foreign, bool createdByMe) builder;

  const _SharedRecipeLoader({required this.recipeId, required this.builder});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fetched = ref.watch(recipeByIdProvider(recipeId));
    return fetched.when(
      data: (recipe) {
        if (recipe == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Opskriften findes ikke længere')),
          );
        }
        final mine = ref.read(householdProvider).householdId;
        final uid = ref.read(currentUserIdProvider);
        return builder(
          recipe,
          recipe.householdId != null && recipe.householdId != mine,
          uid != null && recipe.createdBy == uid,
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) => Center(child: Text('Fejl: $err')),
    );
  }
}

enum _RecipeMenuAction { report, block }

/// Mærket "Fjernet fra Fællesskab" på husstandens egen opskrift, som en
/// moderator har fjernet (#52).
class RemovedBadge extends StatelessWidget {
  const RemovedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: context.colors.errorContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.visibility_off_outlined, size: 14, color: context.colors.onErrorContainer),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              'Fjernet fra Fællesskab af en moderator',
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onErrorContainer,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Mærket "Delt" på en af husstandens egne opskrifter, der er delt med alle.
class SharedBadge extends StatelessWidget {
  const SharedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Delt med alle brugere',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: context.colors.secondaryContainer,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.public, size: 14, color: context.colors.onSecondaryContainer),
            const SizedBox(width: 4),
            Text(
              'Delt',
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSecondaryContainer,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "af Fornavn" på en opskrift fra Fællesskab.
class AuthorLabel extends StatelessWidget {
  final String? name;
  const AuthorLabel({super.key, required this.name});

  @override
  Widget build(BuildContext context) {
    final who = (name == null || name!.trim().isEmpty) ? unknownAuthorName : name!;
    return Semantics(
      label: 'Delt af $who',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.person_outline, size: 18, color: context.colors.outline),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              'af $who',
              overflow: TextOverflow.ellipsis,
              style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fire små felter med næring pr. portion under titlen.
class _NutritionSummary extends StatelessWidget {
  final Recipe recipe;
  const _NutritionSummary({required this.recipe});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    String grams(double? v) => v == null ? '–' : '${formatDanishNumber(v)} g';

    final tiles = [
      ('${recipe.calories}', 'kcal'),
      (grams(recipe.protein), 'protein'),
      (grams(recipe.carbs), 'kulhydrat'),
      (grams(recipe.fat), 'fedt'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (var i = 0; i < tiles.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          tiles[i].$1,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: colors.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        tiles[i].$2,
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Text(
          recipe.nutritionFromIngredients
              ? 'Pr. portion · beregnet ud fra ingredienserne'
              : 'Pr. portion',
          style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Fremgangsmåden som nummererede trin. Tryk på et trin for at markere det
/// som udført mens man laver mad — det huskes kun lokalt og gemmes ikke.
class RecipeInstructions extends StatefulWidget {
  final List<String> steps;
  const RecipeInstructions({super.key, required this.steps});

  @override
  State<RecipeInstructions> createState() => _RecipeInstructionsState();
}

class _RecipeInstructionsState extends State<RecipeInstructions> {
  final Set<int> _done = {};

  @override
  void didUpdateWidget(RecipeInstructions old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.steps, widget.steps)) _done.clear();
  }

  void _toggle(int i) => setState(() => _done.contains(i) ? _done.remove(i) : _done.add(i));

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final text = context.text;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Fremgangsmåde', style: text.headlineLarge),
        const SizedBox(height: 16),
        for (var i = 0; i < widget.steps.length; i++)
          Semantics(
            container: true,
            button: true,
            excludeSemantics: true,
            label: 'Trin ${i + 1}: ${widget.steps[i]}',
            value: _done.contains(i) ? 'udført' : null,
            hint: _done.contains(i) ? 'Tryk for at fjerne markeringen' : 'Tryk for at markere som udført',
            onTap: () => _toggle(i),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _toggle(i),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: _done.contains(i) ? colors.surfaceContainerHigh : colors.primaryContainer,
                        child: _done.contains(i)
                            ? Icon(Icons.check, size: 16, color: colors.onSurfaceVariant)
                            : Text(
                                '${i + 1}',
                                style: text.labelSmall?.copyWith(
                                  color: colors.onPrimaryContainer,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            widget.steps[i],
                            style: text.bodyMedium?.copyWith(
                              decoration: _done.contains(i) ? TextDecoration.lineThrough : null,
                              color: _done.contains(i) ? colors.onSurfaceVariant : colors.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

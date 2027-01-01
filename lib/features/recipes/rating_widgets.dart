import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/recipe.dart';
import '../../core/models/recipe_rating.dart';
import '../../core/theme/theme_context.dart';
import 'rating_provider.dart';
import 'recipes_provider.dart';

/// Vurderingen på et opskriftskort: "★ 4,3 (12)" eller "Ny". Viser intet, så
/// længe tallet er ukendt (henter, fejl eller offline).
class RatingBadge extends ConsumerWidget {
  final String recipeId;
  const RatingBadge({super.key, required this.recipeId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(ratingSummaryProvider(recipeId)).valueOrNull;
    if (summary == null) return const SizedBox.shrink();
    final style = context.text.bodySmall?.copyWith(
      color: context.colors.onSecondaryContainer,
      fontSize: 10,
      fontWeight: FontWeight.w700,
    );
    return Semantics(
      label: summary.showsAverage ? summary.semanticLabel : 'Ny',
      excludeSemantics: true,
      child: Container(
        margin: const EdgeInsets.only(left: 4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: context.colors.secondaryContainer,
          borderRadius: BorderRadius.circular(4),
        ),
        child: summary.showsAverage
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.star,
                      size: 12, color: context.colors.onSecondaryContainer),
                  const SizedBox(width: 2),
                  Text('${summary.formattedAverage} (${summary.count})',
                      style: style),
                ],
              )
            : Text('Ny', style: style),
      ),
    );
  }
}

/// Detaljeskærmens vurdering: gennemsnit og "Din bedømmelse".
class RatingSection extends ConsumerWidget {
  final Recipe recipe;
  const RatingSection({super.key, required this.recipe});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(ratingSummaryProvider(recipe.id)).valueOrNull;
    final uid = ref.watch(currentUserIdProvider);
    final canRate = uid != null && canRateRecipe(recipe, uid);
    // Stjernerne vises først, når egen bedømmelse er kendt.
    final own = canRate ? ref.watch(ownRatingProvider(recipe.id)) : null;
    final ownKnown = own != null && own.hasValue;
    final muted = context.text.bodySmall
        ?.copyWith(color: context.colors.onSurfaceVariant);

    final children = <Widget>[
      if (summary != null) _Average(summary: summary, muted: muted),
      if (uid != null && !canRate)
        Text(
          recipe.isHidden
              ? 'Du kan ikke bedømme din egen opskrift, efter at den er '
                  'fjernet fra Fællesskab.'
              : 'Du kan ikke bedømme din egen delte opskrift.',
          style: muted,
        ),
      if (ownKnown) ...[
        Text('Din bedømmelse', style: context.text.titleMedium),
        _Stars(recipeId: recipe.id, selected: own.valueOrNull),
      ],
    ];
    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _Average extends StatelessWidget {
  final RatingSummary summary;
  final TextStyle? muted;
  const _Average({required this.summary, required this.muted});

  @override
  Widget build(BuildContext context) {
    if (!summary.showsAverage) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Ny', style: context.text.titleMedium),
          Text(
            'Gennemsnittet vises, når der er mindst '
            '$minRatingsForAverage bedømmelser.',
            style: muted,
          ),
        ],
      );
    }
    return Semantics(
      container: true,
      label: summary.semanticLabel,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.star, size: 20, color: context.colors.secondary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              '${summary.formattedAverage} (${summary.count})',
              style: context.text.titleMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _Stars extends ConsumerWidget {
  final String recipeId;
  final int? selected;
  const _Stars({required this.recipeId, required this.selected});

  /// Tryk på den valgte stjerne fjerner bedømmelsen. Der ventes ikke på
  /// serveren (virker også offline); en fejl vises bagefter.
  void _tap(BuildContext context, WidgetRef ref, int stars) {
    final messenger = ScaffoldMessenger.of(context);
    final colors = context.colors;
    final actions = ref.read(ratingActionsProvider);
    final write = stars == selected
        ? actions.remove(recipeId)
        : actions.set(recipeId, stars, exists: selected != null);
    unawaited(write.catchError((Object e) {
      developer.log('Kunne ikke gemme bedømmelsen', error: e, name: 'recipes');
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: const Text(
              'Kunne ikke gemme din bedømmelse. Tjek din forbindelse og prøv igen.'),
          backgroundColor: colors.error,
          behavior: SnackBarBehavior.floating,
        ));
    }));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = minStars; i <= maxStars; i++)
          Semantics(
            key: Key('rate-$i'),
            container: true,
            button: true,
            selected: selected == i,
            label: 'Bedøm $i ud af $maxStars stjerner',
            excludeSemantics: true,
            onTap: () => _tap(context, ref, i),
            child: InkResponse(
              onTap: () => _tap(context, ref, i),
              radius: 24,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Icon(
                  i <= (selected ?? 0) ? Icons.star : Icons.star_border,
                  size: 32,
                  color: context.colors.secondary,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

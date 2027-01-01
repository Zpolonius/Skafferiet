import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gap/gap.dart';
import '../../core/providers/connectivity_provider.dart';
import '../../core/services/meal_plan_dates.dart';
import '../../core/theme/theme_context.dart';
import '../meal_plan/meal_plan_provider.dart';
import 'meal_deduction.dart';

/// Kortet på Hjem, der viser hvad madplanen har trukket fra Køleskabet, med
/// Fortryd for hver ret. Fylder intet, når der intet er at vise.
class MealDeductionCard extends ConsumerStatefulWidget {
  const MealDeductionCard({super.key});

  @override
  ConsumerState<MealDeductionCard> createState() => _MealDeductionCardState();
}

class _MealDeductionCardState extends ConsumerState<MealDeductionCard> {
  /// Flere retter end det foldes ind, så kortet ikke fylder hele Hjem.
  static const _collapsed = 3;

  bool _busy = false;
  bool _showAll = false;

  Future<void> _do(Future<void> Function() action, {String? success}) async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = context.colors.error;
    void show(String text, {bool isError = true}) {
      if (!messenger.mounted) return;
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: Text(text),
          backgroundColor: isError ? errorColor : null,
          behavior: SnackBarBehavior.floating,
        ));
    }

    setState(() => _busy = true);
    try {
      if (!await ref.read(connectivityServiceProvider).isConnected()) {
        show('Du er offline. Prøv igen, når du har net.');
        return;
      }
      await action();
      if (success != null) show(success, isError: false);
    } catch (e) {
      developer.log('Kunne ikke ændre fratrækningen', error: e, name: 'pantry');
      show('Det lykkedes ikke. Tjek din forbindelse, og prøv igen.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(mealDeductionProvider);
    final value = async.isLoading ? null : async.valueOrNull;
    final meals = value?.log?.meals.reversed.toList() ?? const <DeductedMeal>[];
    if (value == null || meals.isEmpty) return const SizedBox.shrink();

    final cs = context.colors;
    final today = ref.watch(todayProvider);
    final service = ref.read(mealDeductionServiceProvider);
    final shown = _showAll ? meals : meals.take(_collapsed).toList();
    final hidden = meals.length - shown.length;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Trukket fra Køleskabet',
              style:
                  context.text.bodyLarge?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              'Blev retten ikke lavet, så tryk Fortryd.',
              style:
                  context.text.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            for (final meal in shown) ...[
              const Gap(12),
              _MealRow(
                meal: meal,
                day: deductedDayLabel(meal.date, today),
                onUndo: _busy
                    ? null
                    : () => _do(
                          () => service.undo(value.householdId, meal),
                          success:
                              '${meal.title} er lagt tilbage i Køleskabet.',
                        ),
              ),
            ],
            const Gap(4),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                if (hidden > 0)
                  TextButton(
                    onPressed: () => setState(() => _showAll = true),
                    child: Text('Vis $hidden mere'),
                  ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () =>
                          _do(() => service.dismiss(value.householdId, shown)),
                  child: const Text('Luk'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MealRow extends StatelessWidget {
  final DeductedMeal meal;
  final String day;
  final VoidCallback? onUndo;

  const _MealRow({required this.meal, required this.day, required this.onUndo});

  @override
  Widget build(BuildContext context) {
    final small = context.text.bodyMedium
        ?.copyWith(color: context.colors.onSurfaceVariant);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${meal.title} · $day',
                style: context.text.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (meal.takes.isNotEmpty)
                Text([for (final t in meal.takes) t.label].join(', '),
                    style: small),
              if (meal.skipped.isNotEmpty)
                Text(
                  'Ikke trukket fra, mængden kan ikke omregnes: '
                  '${meal.skipped.join(', ')}',
                  style: small,
                ),
            ],
          ),
        ),
        // Uden noget trukket fra er der intet at fortryde.
        if (meal.takes.isNotEmpty)
          TextButton(
            onPressed: onUndo,
            child: Text('Fortryd', semanticsLabel: 'Fortryd ${meal.title}'),
          ),
      ],
    );
  }
}

/// "i går", ellers fx "tirsdag 5/1".
String deductedDayLabel(String date, DateTime today) {
  if (date == dateKey(daysBefore(today, 1))) return 'i går';
  final day = DateTime.parse(date);
  return '${dayNameOf(day).toLowerCase()} ${day.day}/${day.month}';
}

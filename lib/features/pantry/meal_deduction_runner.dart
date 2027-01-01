import 'dart:developer' as developer;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/services/meal_plan_dates.dart';
import '../meal_plan/meal_plan_provider.dart';
import 'meal_deduction.dart';

/// Usynlig widget der trækker gårsdagens retter fra Køleskabet, når appen
/// åbnes, når datoen skifter, og når appen kommer tilbage i forgrunden (fx
/// efter et forsøg uden net).
class MealDeductionRunner extends ConsumerStatefulWidget {
  final Widget child;

  const MealDeductionRunner({super.key, required this.child});

  @override
  ConsumerState<MealDeductionRunner> createState() =>
      _MealDeductionRunnerState();
}

class _MealDeductionRunnerState extends ConsumerState<MealDeductionRunner>
    with WidgetsBindingObserver {
  bool _running = false;
  bool _again = false;

  /// Husstande hvis log er set. Forsvinder den, er husstanden ved at blive
  /// slettet, og så må den ikke oprettes igen.
  final _seen = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(mealDeductionProvider, (_, __) => _run(),
        fireImmediately: true);
    ref.listenManual(todayProvider, (_, __) => _run());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _run();
  }

  Future<void> _run() async {
    final current = ref.read(mealDeductionProvider);
    final value = current.valueOrNull;
    // Under skift af husstand er værdien stadig den forriges.
    if (value == null || current.isLoading || current.hasError) return;
    final (:householdId, :log) = value;
    final today = ref.read(todayProvider);
    if (log != null) {
      _seen.add(householdId);
      if (log.through.compareTo(dateKey(daysBefore(today, 1))) >= 0) return;
    } else if (_seen.contains(householdId)) {
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      await ref.read(mealDeductionServiceProvider).run(householdId, today);
    } catch (e) {
      // Uden net eller rettigheder: dagen er ikke markeret og tages næste gang.
      developer.log('Kunne ikke trække madplanen fra Køleskabet',
          error: e, name: 'pantry');
    } finally {
      _running = false;
    }
    if (_again && mounted) {
      _again = false;
      await _run();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

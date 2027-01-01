/// Færre bedømmelser end dette vises som "Ny", så én enkelt 1-stjerne ikke
/// ødelægger en opskrift.
const minRatingsForAverage = 3;

const minStars = 1;
const maxStars = 5;

/// Antal og gennemsnit for en opskrift. Beregnes ud fra de faktiske
/// bedømmelser og gemmes aldrig på opskriften.
class RatingSummary {
  final int count;

  /// Null, når der ingen bedømmelser er.
  final double? average;

  const RatingSummary({required this.count, this.average});

  bool get showsAverage => count >= minRatingsForAverage && average != null;

  /// Én decimal med dansk komma, fx "4,3".
  String get formattedAverage =>
      (average ?? 0).toStringAsFixed(1).replaceAll('.', ',');

  /// Til skærmlæsere.
  String get semanticLabel => 'Gennemsnit $formattedAverage af $maxStars, '
      '$count ${count == 1 ? 'bedømmelse' : 'bedømmelser'}';

  @override
  bool operator ==(Object other) =>
      other is RatingSummary &&
      other.count == count &&
      other.average == average;

  @override
  int get hashCode => Object.hash(count, average);
}

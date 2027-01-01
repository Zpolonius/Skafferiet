import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/services/item_merge.dart';

void main() {
  MergeableItem item(String name, String quantity, String? unit) =>
      (name: name, quantity: quantity, unit: unit);

  void merges(MergeableItem a, MergeableItem b, String? expected) {
    expect(mergedQuantity(a, b), expected);
    expect(mergedQuantity(b, a), expected, reason: 'rækkefølgen er ligegyldig');
  }

  test('samme navn og enhed lægges sammen', () {
    merges(item('Mælk', '1', 'l'), item('Mælk', '2', 'l'), '3');
  });

  test('store/små bogstaver og mellemrum er ligegyldige', () {
    merges(item('Hakket oksekød', '400', 'g'),
        item('  hakket   OKSEKØD ', '100', 'G '), '500');
  });

  test('decimaler skrives på dansk uden overflødige nuller', () {
    merges(item('Mælk', '1,5', 'l'), item('Mælk', '0.25', 'l'), '1,75');
    merges(item('Mælk', '2.0', 'l'), item('Mælk', '1', 'l'), '3');
  });

  test('"1.000" er tusind, som i hurtig-tilføj', () {
    merges(item('Mel', '1.000', 'g'), item('Mel', '500', 'g'), '1500');
  });

  test('enheder uden for opskriftslisten sammenlignes også uden store/små', () {
    merges(item('Te', '1', 'Poser'), item('Te', '1', 'poser'), '2');
  });

  test('begge uden enhed lægges sammen, også når den ene er tom tekst', () {
    merges(item('Æg', '4', null), item('Æg', '6', null), '10');
    merges(item('Æg', '4', null), item('Æg', '6', ''), '10');
  });

  test('andet navn, anden enhed eller kun én enhed giver en ny linje', () {
    merges(item('Mælk', '1', 'l'), item('Kærnemælk', '1', 'l'), null);
    merges(item('Mel', '500', 'g'), item('Mel', '1', 'kg'), null);
    merges(item('Mælk', '1', 'l'), item('Mælk', '1', null), null);
  });

  test('en mængde der ikke er et tal giver en ny linje', () {
    for (final quantity in ['½', 'en rest', '', '-1']) {
      merges(item('Mælk', quantity, 'l'), item('Mælk', '1', 'l'), null);
    }
  });

  test('tomt navn matcher aldrig', () {
    merges(item(' ', '1', 'l'), item('', '1', 'l'), null);
  });

  test('en sum der er for lang at gemme giver en ny linje', () {
    merges(item('Ris', '9999999999', 'g'), item('Ris', '1', 'g'), null);
  });
}

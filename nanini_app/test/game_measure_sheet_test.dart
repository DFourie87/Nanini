import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/features/game_breeding/game_breeding_models.dart';
import 'package:nanini_app/features/game_breeding/game_measure_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Birth date as written on the sheet', () {
    expect(measureBorn('2019-03-04'), '4 Mar 2019');
    expect(measureBorn('2019'), '2019');
    expect(measureBorn(null), '');
  });

  test('The measuring sheet: each animal with tag, birth date and microchip, empty boxes to measure', () async {
    // Made-up animals.
    final animals = [
      for (var i = 0; i < 30; i++)
        GameAnimal(species: 'buffalo', tag: 'T${100 + i}', sex: i.isEven ? 'F' : 'M', born: '2020-0${1 + i % 9}-15', microchip: i % 3 == 0 ? null : '9000000000$i'),
    ];
    expect(kMeasureColumns, ['Tag', 'Birth date', 'RW', 'Tip-Tip', 'Inner Tip-Tip', 'Boss L', 'Boss R', 'SCI', 'Microchip nr']);
    final doc = await buildMeasureSheet(herdName: 'Nanini Boerdery', animals: animals);
    final bytes = await doc.save();
    // 30 animals and the empty rows: over a page.
    expect(RegExp(r'/Type\s*/Page[^s]').allMatches(String.fromCharCodes(bytes)).length, greaterThanOrEqualTo(2));
    final out = Platform.environment['MEASURE_OUT'];
    if (out != null) File(out).writeAsBytesSync(bytes);
  });
}

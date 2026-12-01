import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/features/game_breeding/game_breeding_models.dart';
import 'package:nanini_app/features/game_breeding/game_breeding_repository.dart';
import 'package:nanini_app/features/game_breeding/game_growth_chart.dart';
import 'package:nanini_app/features/game_breeding/game_log_screen.dart';

// Made-up animals and measurements.
class _Repo extends GameBreedingRepository {
  final added = <GameMeasurement>[];
  final updated = <String, Map<String, dynamic>>{};
  final List<GameMeasurement> kept = [
    GameMeasurement(id: 'm1', species: 'Buffalo', tag: 'T1', date: '2024-06-01', rw: 26, tipTip: 20, bossL: 5, bossR: 5, sci: 30),
    GameMeasurement(id: 'm2', species: 'Buffalo', tag: 'T1', date: '2025-06-01', rw: 30.5, tipTip: 24, bossL: 6, bossR: 6, sci: 36),
  ];

  @override
  Stream<List<GameAnimal>> watchAnimals(String species) => Stream.value([
        GameAnimal(id: 'a1', species: 'Buffalo', tag: 'T1', sex: 'M', owner: 'Nanini', measured: '2025-06-01', hasBossColumns: true),
        GameAnimal(id: 'a2', species: 'Buffalo', tag: 'T2', sex: 'F', owner: 'Nanini'),
      ]);
  @override
  Stream<List<GameEvent>> watchEvents() => Stream.value(const []);
  @override
  Stream<List<GameMeasurement>> watchMeasurements(String species) => Stream.value([...kept, ...added]);
  @override
  Future<void> addMeasurement(GameMeasurement m) async => added.add(m);
  @override
  Future<void> updateAnimal(String id, Map<String, dynamic> fields) async => updated[id] = fields;
  final saved = <GameAnimal>[];
  final events = <GameEvent>[];
  @override
  Future<void> saveAnimal(GameAnimal a) async => saved.add(a);
  @override
  Future<void> addEvent(GameEvent e) async => events.add(e);
}

void main() {
  test('Inches as typed in the field, and as the register writes them', () {
    expect(parseInches('30 4/8'), 30.5);
    expect(parseInches('30-4/8"'), 30.5);
    expect(parseInches('30.25'), 30.25);
    expect(parseInches('30,5'), 30.5);
    expect(parseInches('7"'), 7);
    expect(parseInches('3/8'), 0.375);
    expect(parseInches(''), isNull);
    expect(parseInches('abc'), isNull);
    expect(parseInches('4/0'), isNull);
    expect(fmtInches(30.5), '30 4/8"');
    expect(fmtInches(7), '7"');
    expect(fmtInches(28.125), '28 1/8"');
  });

  test('SCI: as typed, or Tip-Tip + Boss L + Boss R; the register gets the latest', () {
    expect(GameMeasurement.sciOf(tipTip: 61.75, bossL: 7, bossR: 7), 75.75);
    expect(GameMeasurement.sciOf(sci: 80, tipTip: 61.75, bossL: 7, bossR: 7), 80);
    expect(GameMeasurement.sciOf(tipTip: 61.75, bossL: 7), isNull);
    final m = GameMeasurement(species: 'Buffalo', tag: 'T1', date: '2026-11-30', rw: 30.5, tipTip: 61.75, bossL: 7, bossR: 7.25, sci: 76);
    expect(m.sciText, '76 (61.75 + 7 + 7.25)');
    expect(m.registerChanges(), {'measured': '2026-11-30', 'horns': '30 4/8"', 'sci': '76 (61.75 + 7 + 7.25)', 'boss_l': '7"', 'boss_r': '7 2/8"'});
    // SCI not the sum: only the number.
    expect(GameMeasurement(species: 'Buffalo', tag: 'T1', date: '2026-11-30', tipTip: 60, bossL: 7, bossR: 7, sci: 80).sciText, '80');
    expect(growthX('2026-07-02'), closeTo(2026.5, 0.01));
  });

  test('Boss L / R on the register: shown when known; sent only once the register has them', () {
    final a = GameAnimal(species: 'Buffalo', tag: 'T1', bossL: '7 2/8"', bossR: '7"');
    expect(a.bosses, '7 2/8" / 7"');
    expect(GameAnimal(species: 'Buffalo', tag: 'T1').bosses, isNull);
    expect(a.toUpsert()['boss_l'], '7 2/8"');
    expect(GameAnimal(species: 'Buffalo', tag: 'T1').toUpsert().containsKey('boss_l'), isFalse);
    expect(GameAnimal(species: 'Buffalo', tag: 'T1', hasBossColumns: true).toUpsert().containsKey('boss_l'), isTrue);
    expect(GameAnimal.fromJson({'tag': 'T1', 'boss_l': '7"', 'boss_r': null}).hasBossColumns, isTrue);
  });

  test('Saving an animal\'s details never touches its photo (it was cleared when the form left it out)', () {
    expect(GameAnimal(species: 'Buffalo', tag: 'T1').toUpsert().containsKey('photo'), isFalse);
    expect(GameAnimal(species: 'Buffalo', tag: 'T1', photo: 'Buffalo/T1.jpg').toUpsert().containsKey('photo'), isFalse);
  });

  testWidgets('Log > Measurement: the animal\'s growth shows; a new one is kept and the register shows it', (tester) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GameLogScreen(repo: repo, species: 'Buffalo'))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Birth').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Measurement').last);
    await tester.pumpAndSettle();
    for (final label in ['RW', 'Tip-Tip', 'Inner Tip-Tip', 'Boss L', 'Boss R', 'SCI']) {
      expect(find.widgetWithText(TextField, label), findsOneWidget);
    }
    await tester.enterText(find.widgetWithText(DropdownMenu<String>, 'Animal'), 'T1');
    await tester.pumpAndSettle();
    expect(find.text('Growth of T1'), findsOneWidget);
    expect(find.byType(GameGrowth), findsOneWidget);
    expect(find.textContaining('RW 30 4/8"'), findsWidgets);

    await tester.enterText(find.widgetWithText(TextField, 'RW'), '32 2/8');
    await tester.enterText(find.widgetWithText(TextField, 'Tip-Tip'), '26');
    await tester.enterText(find.widgetWithText(TextField, 'Boss L'), '7');
    await tester.enterText(find.widgetWithText(TextField, 'Boss R'), '7 1/8');
    await tester.tap(find.text('Log event'));
    await tester.pumpAndSettle();
    final m = repo.added.single;
    expect((m.tag, m.rw, m.tipTip, m.bossL, m.bossR, m.sci), ('T1', 32.25, 26.0, 7.0, 7.125, 40.125));
    expect(repo.updated['a1'], containsPair('horns', '32 2/8"'));
    expect(repo.updated['a1'], containsPair('boss_r', '7 1/8"'));
    expect(find.text('Measurement of T1 kept'), findsOneWidget);
  });

  testWidgets('Log > Measurement: not inches -- not kept', (tester) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GameLogScreen(repo: repo, species: 'Buffalo'))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Birth').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Measurement').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(DropdownMenu<String>, 'Animal'), 'T2');
    await tester.enterText(find.widgetWithText(TextField, 'RW'), 'thirty');
    await tester.tap(find.text('Log event'));
    await tester.pumpAndSettle();
    expect(repo.added, isEmpty);
    expect(find.text('RW: type inches, e.g. 30 4/8 or 30.5'), findsOneWidget);
  });

  testWidgets('Log > Birth: the calf is kept by its tag number and birth year', (tester) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GameLogScreen(repo: repo, species: 'Buffalo'))));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(DropdownMenu<String>, 'Dam (mother)'), 'T2');
    await tester.enterText(find.widgetWithText(TextField, "Calf's tag number"), 'TT2');
    await tester.pumpAndSettle();
    final yy = DateTime.now().year.toString().substring(2);
    expect(find.textContaining('Reference: TT2-$yy'), findsOneWidget);
    await tester.tap(find.text('Log event'));
    await tester.pumpAndSettle();
    expect(repo.saved.single.tag, 'TT2-$yy');
    expect(repo.events.single.tagNumber, 'TT2-$yy');
  });
}

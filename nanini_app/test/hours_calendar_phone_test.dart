import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/capture_app/capture_store.dart';
import 'package:nanini_app/capture_app/flows/hours_calendar_flow.dart';
import 'package:nanini_app/capture_app/ref_data.dart';
import 'package:nanini_app/features/capture/capture_models.dart';
import 'package:nanini_app/features/capture/timesheet_capture.dart';
import 'package:provider/provider.dart';

const farm = RefItem('f2', 'Farm Testvlei');

RefData _ref({bool withDan = false, bool withGrace = false}) => RefData(
      farms: const [RefItem('f1', 'Farm Proefplaas'), farm],
      people: [
        const RefPerson(id: 'p1', name: 'Anna Test', farmId: 'f2'),
        const RefPerson(id: 'p2', name: 'Ben Test', farmId: 'f2'),
        const RefPerson(id: 'p3', name: 'Carl Visitor', farmId: 'f1', idOrPassport: '8001015000000'),
        if (withDan) const RefPerson(id: 'p4', name: 'Dan Test', farmId: 'f2'),
        if (withGrace) const RefPerson(id: 'p5', name: 'Grace Test', farmId: 'f2', idOrPassport: 'XY123456'),
      ],
      groups: const [RefItem('g1', 'Pack', farmId: 'f2'), RefItem('g9', 'Elsewhere', farmId: 'f1')],
      tanks: const [],
      vehicles: const [],
      activities: const [],
      shopItems: const [],
      // Anna paid up to Fri 4 Dec, Ben never: the farm's last pay run 4 Dec.
      payEnds: {'p1': '2026-12-04', if (withDan) 'p4': '2026-12-04'},
      unpaidFrom: const {'p1': '2026-12-07'},
      farmPayEnds: const {'f2': '2026-12-04', 'f1': '2026-11-27'},
      calendarHours: const {
        'p1|2026-12-07|f2': 8.5,
        'p2|2026-12-08|f1': 9, // at the other farm
        'p3|2026-12-08|f2': 4, // the other farm's worker, here
        'p1|2026-12-01|f2': 8, // paid, before the period
      },
    );

void main() {
  test('Phone calendar: the pay period from the farm\'s last pay; hours here, at another farm, and this phone\'s not yet in', () {
    final pending = CaptureEntry(
      id: 'q1',
      module: CaptureModule.timesheet,
      payload: {
        'kind': 'calendar',
        'checked': {
          'farm_id': 'f2',
          'lines': [
            {'employee_id': 'p2', 'date': '2026-12-07', 'hours': 6},
          ],
        },
      },
      summary: '',
      capturedAt: DateTime(2026, 12, 9),
    );
    final g = phoneHoursCalendar(ref: _ref(), farmId: 'f2', today: '2026-12-09', pending: [pending]);
    final c = g.calendar;
    // Up to the end of the month: hours can be typed ahead.
    expect(c.days.take(5), ['2026-12-05', '2026-12-06', '2026-12-07', '2026-12-08', '2026-12-09']);
    expect(c.days.last, '2026-12-31');
    expect(phoneHoursCalendar(ref: _ref(), farmId: 'f2', today: '2027-01-20').calendar.days.last, '2027-01-31');
    expect(g.rows.map((p) => p.id), ['p1', 'p2', 'p3']);
    expect(c.hoursAt('p1', '2026-12-07'), 8.5);
    expect(c.hoursAt('p2', '2026-12-07'), 6);
    expect(c.hoursAt('p3', '2026-12-08'), 4);
    expect(c.otherFarm('p2', '2026-12-08'), ('Farm Proefplaas', 9.0));
    expect(c.paid('p1', '2026-12-04'), isTrue);
    expect(calendarWeeks(c.days).take(2), [
      ['2026-12-05', '2026-12-06'],
      ['2026-12-07', '2026-12-08', '2026-12-09', '2026-12-10', '2026-12-11', '2026-12-12', '2026-12-13'],
    ]);
  });

  test('Phone calendar: a worker last paid months ago with nothing owing does not move the period; old hours not paid do', () {
    RefData ref(Map<String, String> unpaid) => RefData(
          farms: const [farm],
          people: const [RefPerson(id: 'a', name: 'Anna Test', farmId: 'f2'), RefPerson(id: 'z', name: 'Zed Idle', farmId: 'f2')],
          groups: const [],
          tanks: const [],
          vehicles: const [],
          activities: const [],
          shopItems: const [],
          payEnds: const {'a': '2026-12-23', 'z': '2026-08-14'},
          farmPayEnds: const {'f2': '2026-12-23'},
          unpaidFrom: unpaid,
        );
    // The farm paid up to 23 Dec: from 24 Dec, not 10 weeks back for Zed.
    expect(phoneHoursCalendar(ref: ref(const {}), farmId: 'f2', today: '2026-12-27').calendar.days.first, '2026-12-24');
    // Zed back with hours on 20 Dec not paid: from then.
    expect(phoneHoursCalendar(ref: ref(const {'z': '2026-12-20'}), farmId: 'f2', today: '2026-12-27').calendar.days.first, '2026-12-20');
  });

  testWidgets('HOURS CALENDAR: a box typed, same hours for the workers ticked, a new employee, sent as a checked page of the farm', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(_ref());
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: HoursCalendarFlow(farm: farm, today: '2026-12-09'))));
    await tester.pumpAndSettle();
    // This week first: Mon 7 to Sun 13 Dec (the days ahead too); Ben's 8th is at the other farm (locked).
    expect(find.text('7 Dec to 13 Dec'), findsOneWidget);
    expect(find.byKey(const Key('cal_p1_2026-12-11')), findsOneWidget);
    expect(find.byKey(const Key('cal_p2_2026-12-08')), findsNothing);
    expect(tester.widget<TextField>(find.byKey(const Key('cal_p1_2026-12-07'))).controller!.text, '8.5');
    await tester.enterText(find.byKey(const Key('cal_p1_2026-12-07')), '7.5');
    await tester.pump();
    expect(find.text('SEND 1 CHANGE'), findsOneWidget);
    // The keyboard up: SAME HOURS doesn't cover the calendar.
    tester.view.viewInsets = const FakeViewPadding(bottom: 800);
    await tester.pump();
    expect(find.byKey(const Key('same_for_all')), findsNothing);
    // ADD / REMOVE EMPLOYEE are on the Hours page now, not here.
    expect(find.byKey(const Key('add_a_worker')), findsNothing);
    expect(find.byKey(const Key('remove_employee')), findsNothing);
    tester.view.resetViewInsets();
    await tester.pump();
    expect(find.byKey(const Key('same_for_all')), findsOneWidget);
    // Same hours: 8, the whole period, Monday to Friday, empty boxes only, not for Carl.
    expect(find.text('SAME HOURS'), findsOneWidget);
    await tester.tap(find.byKey(const Key('same_for_all')));
    await tester.pumpAndSettle();
    expect(find.text('FILL FOR 3 WORKERS'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('same_hours')), '8');
    await tester.scrollUntilVisible(find.byKey(const Key('same_worker_p3')), 100, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('same_worker_p3')));
    await tester.pump();
    await tester.tap(find.text('FILL FOR 2 WORKERS'));
    await tester.pumpAndSettle();
    // Anna 8 + 9, Ben 7 + 9; Carl untouched.
    expect(find.text('SEND 5 CHANGES'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('cal_p3_2026-12-09'))).controller!.text, '');
    // Last week: Sat and Sun, not filled.
    await tester.tap(find.byKey(const Key('week_back')));
    await tester.pumpAndSettle();
    expect(find.text('5 Dec to 6 Dec'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('cal_p1_2026-12-05'))).controller!.text, '');
    await tester.tap(find.text('SEND 5 CHANGES'));
    await tester.pumpAndSettle();
    final e = store.queue.single;
    expect(e.module, CaptureModule.timesheet);
    final c = (e.payload['checked'] as Map).cast<String, dynamic>();
    expect(c['farm_id'], 'f2');
    final lines = [for (final l in (c['lines'] as List).cast<Map>()) '${l['employee_id']} ${l['date']} ${l['hours']}'];
    expect(lines, unorderedEquals(['p1 2026-12-07 7.5', 'p1 2026-12-08 8.0', 'p1 2026-12-09 8.0', 'p2 2026-12-07 8.0', 'p2 2026-12-09 8.0']));
    expect(c['new_workers'], isEmpty);
    // The hub's Captured list says what it was.
    expect(timesheetDetailLines(e).first, 'Hours calendar Farm Testvlei: 5 days changed, 2 workers');
    // The phone counts these hours as in for that day.
    expect(store.clockedHours('p1', '2026-12-07'), 7.5);
  });

  testWidgets('HOURS CALENDAR typing: the hint and BACK / SEND out of the way, DONE puts the number pad down', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(_ref());
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: HoursCalendarFlow(farm: farm, today: '2026-12-09'))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('cal_p1_2026-12-07')), '7.5');
    // The number pad up (about half the screen).
    tester.view.viewInsets = const FakeViewPadding(bottom: 1100);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('calendar_done_typing')), findsOneWidget);
    expect(find.textContaining('SEND'), findsNothing);
    expect(find.textContaining('Pay period'), findsNothing);
    expect(find.byKey(const Key('same_for_all')), findsNothing);
    // The box typed in is in sight, above the pad.
    expect(tester.getBottomLeft(find.byKey(const Key('cal_p1_2026-12-07'))).dy, lessThan((2280 - 1100) / 2.75));
    bool focused() => tester.widget<EditableText>(find.descendant(of: find.byKey(const Key('cal_p1_2026-12-07')), matching: find.byType(EditableText))).focusNode.hasFocus;
    expect(focused(), isTrue);
    await tester.tap(find.byKey(const Key('calendar_done_typing')));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(focused(), isFalse);
    expect(find.text('SEND 1 CHANGE'), findsOneWidget);
    expect(find.byKey(const Key('same_for_all')), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('cal_p1_2026-12-07'))).controller!.text, '7.5');
  });

  testWidgets('REMOVE EMPLOYEE: only someone with all hours paid, on the day chosen', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(_ref(withDan: true));
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: MaterialApp(home: _hoursPage((c) => removeEmployeeFromHours(c, farm, today: '2026-12-09')))));
    await tester.tap(find.text('GO'));
    await tester.pumpAndSettle();
    // The farm's own workers only; Anna and Ben have hours not paid.
    expect(find.text('Carl Visitor'), findsNothing);
    expect(find.text('Hours from 7 Dec not paid yet: pay first'), findsOneWidget);
    expect(find.text('Hours from 8 Dec not paid yet: pay first'), findsOneWidget);
    expect(find.text('Paid up to Fri 4 Dec 2026'), findsOneWidget);
    await tester.tap(find.text('Anna Test'));
    await tester.pumpAndSettle();
    expect(find.text('Remove Anna Test?'), findsNothing);
    await tester.tap(find.text('Dan Test'));
    await tester.pumpAndSettle();
    expect(find.text('Fri 4 Dec 2026 (last paid day)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('remove_confirm')));
    await tester.pumpAndSettle();
    final e = store.queue.single;
    expect(e.module, CaptureModule.employee);
    expect(e.payload, {'action': 'left', 'employee_id': 'p4', 'employee_name': 'Dan Test', 'farm_id': 'f2', 'farm_name': 'Farm Testvlei', 'left_on': '2026-12-04'});
    // Back on the Hours page; the calendar is without Dan.
    expect(find.text('GO'), findsOneWidget);
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: HoursCalendarFlow(farm: farm, today: '2026-12-09'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cal_p1_2026-12-07')), findsOneWidget);
    expect(find.byKey(const Key('cal_p4_2026-12-07')), findsNothing);
  });

  testWidgets('ADD EMPLOYEE (Hours page): sent at once; in the calendar locked until the office has them', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(_ref());
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: MaterialApp(home: _hoursPage((c) => addEmployeeFromHours(c, farm)))));
    await tester.tap(find.text('GO'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('new_name')), 'Grace');
    await tester.enterText(find.byKey(const Key('new_surname')), 'Test');
    await tester.enterText(find.byKey(const Key('new_full_names')), 'Grace Thandi');
    await tester.enterText(find.byKey(const Key('new_id')), '8001015000000');
    await tester.enterText(find.byKey(const Key('new_tax_no')), '0123456789');
    await tester.tap(find.byKey(const Key('new_group')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pack').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Cash'), 100, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cash'));
    await tester.pump();
    // An ID already someone's is refused.
    await tester.tap(find.text('CONFIRM'));
    await tester.pump();
    expect(find.text("That ID / passport number is already Carl Visitor's."), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const Key('new_id')), -100, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('new_id')), 'XY123456');
    await tester.tap(find.text('CONFIRM'));
    await tester.pumpAndSettle();
    expect(find.text('GO'), findsOneWidget);
    final e = store.queue.single;
    expect(e.module, CaptureModule.timesheet);
    expect(e.summary, 'New employee at Farm Testvlei: Grace Test');
    final c = (e.payload['checked'] as Map).cast<String, dynamic>();
    expect(c['lines'], isEmpty);
    final w = (c['new_workers'] as List).single as Map;
    expect([w['key'], w['name'], w['surname'], w['id_or_passport'], w['income_tax_no'], w['group_id'], w['payment_method']],
        ['new:1', 'Grace', 'Test', 'XY123456', '0123456789', 'g1', 'cash']);
    expect(timesheetDetailLines(e).last, 'New employee: Grace Test (Pack) -- in Employees > List');
    // The calendar: Grace locked, waiting for the office.
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: HoursCalendarFlow(farm: farm, today: '2026-12-09'))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sent, waiting for the office', findRichText: true), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('cal_wait:')), findsNothing);
    // Once the office's list has her: not waiting any more.
    store.ref = _ref(withGrace: true);
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: HoursCalendarFlow(farm: farm, today: '2026-12-10'))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sent, waiting for the office', findRichText: true), findsNothing);
    expect(waitingNewEmployees(store, 'f2'), isEmpty);
  });
}

/// The Hours page stood in by a GO button running [go].
Widget _hoursPage(Future<void> Function(BuildContext) go) =>
    Builder(builder: (c) => Scaffold(body: Center(child: FilledButton(onPressed: () => go(c), child: const Text('GO')))));

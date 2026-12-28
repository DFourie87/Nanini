import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/capture_app/capture_store.dart';
import 'package:nanini_app/capture_app/flows/pickers_flow.dart';
import 'package:nanini_app/capture_app/ref_data.dart';
import 'package:nanini_app/features/capture/capture_models.dart';
import 'package:provider/provider.dart';

// Made-up people, numbers and tags.
const farm = RefItem('fd', 'Doornbult');

RefData _ref() => RefData(
      farms: const [farm],
      people: const [
        RefPerson(id: 'p1', name: 'Anna', surname: 'Test', farmId: 'fd', phoneNumber: '0720000001', idOrPassport: 'AB12345'),
        RefPerson(id: 'p2', name: 'Ben', surname: 'Perm', farmId: 'fd'),
        RefPerson(id: 'p3', name: 'Carl', surname: 'Other', farmId: 'fx'),
      ],
      groups: const [],
      tanks: const [],
      vehicles: const [],
      activities: const [],
      shopItems: const [],
      pickerTags: const [RefPickerTag(farmId: 'fd', tagNo: '101', employeeId: 'p1', givenOn: '2027-01-15')],
    );

CaptureEntry entry(String id, Map<String, dynamic> p, int minute) =>
    CaptureEntry(id: id, module: CaptureModule.pickers, payload: {'farm_id': 'fd', ...p}, summary: '', capturedAt: DateTime(2027, 1, 20, 8, minute));

void main() {
  test('normTag: digits only, no leading zeros', () {
    expect([normTag('007'), normTag(' 26 '), normTag('A1'), normTag('')], ['7', '26', null, null]);
    expect(farmPicks('Farm Doornbult'), isTrue);
    expect(farmPicks('Farm Haaskraal - Swartwater'), isFalse);
  });

  test('pickerTagsNow: the office\'s tags, then what this phone sent on top', () {
    final rows = pickerTagsNow(_ref(), [
      entry('e1', {'action': 'add', 'tag_no': '7', 'full_name': 'Thandi Example', 'phone_number': '0720000009'}, 1),
      entry('e2', {'action': 'give', 'tag_no': '5', 'employee_id': 'p2'}, 2),
      entry('e3', {'action': 'replace', 'employee_id': 'p1', 'old_tag_no': '101', 'new_tag_no': '145'}, 3),
      entry('e4', {'action': 'return', 'employee_id': 'p2', 'tag_no': '5'}, 4),
      entry('e5', {'action': 'give', 'tag_no': '9', 'employee_id': 'p3', 'farm_id': 'fx'}, 5), // another farm
    ], 'fd');
    expect([for (final r in rows) (r.tagNo, r.name, r.waiting)], [('7', 'Thandi Example', true), ('145', 'Anna Test', true)]);
    expect(rows.first.employeeId, 'new:e1');
  });

  testWidgets('PICKERS: add a new picker, give a tag to an employee, replace and return -- each sent at once', (tester) async {
    tester.view.physicalSize = const Size(1080, 5000);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(_ref());
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: PickersFlow(farm: farm, today: '2027-01-20'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('picker_tag_101')), findsOneWidget);
    expect(find.text('1 tag given out'), findsOneWidget);

    // ADD NEW PICKER + TAG: tag 101 is Anna's; then 7.
    await tester.tap(find.byKey(const Key('pickers_add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('picker_name')), 'Thandi  Example');
    await tester.enterText(find.byKey(const Key('picker_id')), 'xy 98765');
    await tester.enterText(find.byKey(const Key('picker_phone')), '072 000 0009');
    await tester.enterText(find.byKey(const Key('picker_tag')), '101');
    await tester.tap(find.text('SAVE PICKER'));
    await tester.pump();
    expect(find.text("Tag 101 is Anna Test's"), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.enterText(find.byKey(const Key('picker_tag')), '007');
    await tester.tap(find.text('SAVE PICKER'));
    await tester.pumpAndSettle();
    expect(store.queue.single.payload, {
      'farm_id': 'fd', 'farm_name': 'Doornbult', 'on': '2027-01-20', 'action': 'add',
      'full_name': 'Thandi Example', 'id_or_passport': 'XY98765', 'phone_number': '072 000 0009', 'tag_no': '7',
    });
    expect(find.byKey(const Key('picker_tag_7')), findsOneWidget);
    expect(find.text('Sent, waiting for the office'), findsOneWidget);

    // GIVE TAG TO EMPLOYEE: only this farm's, without a tag (Ben).
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const Key('pickers_give')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('give_p1')), findsNothing);
    expect(find.byKey(const Key('give_p3')), findsNothing);
    await tester.tap(find.byKey(const Key('give_p2')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('tag_number')), '5');
    await tester.tap(find.text('GIVE TAG'));
    await tester.pumpAndSettle();
    expect(store.queue.last.payload['action'], 'give');
    expect(store.queue.last.payload['employee_id'], 'p2');

    // REPLACE A LOST TAG: Anna's 101 for 145.
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const Key('pickers_replace')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tag_7')), findsNothing); // a new picker's: once the office has it
    await tester.tap(find.byKey(const Key('tag_101')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('tag_number')), '145');
    await tester.tap(find.text('GIVE TAG'));
    await tester.pumpAndSettle();
    expect(store.queue.last.payload, containsPair('old_tag_no', '101'));
    expect(store.queue.last.payload, containsPair('new_tag_no', '145'));
    expect(find.byKey(const Key('picker_tag_101')), findsNothing);
    expect(find.byKey(const Key('picker_tag_145')), findsOneWidget);

    // RETURN TAG: Ben's 5.
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const Key('pickers_return')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tag_5')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('return_confirm')));
    await tester.pumpAndSettle();
    expect(store.queue.last.payload, containsPair('action', 'return'));
    expect(find.byKey(const Key('picker_tag_5')), findsNothing);
    expect(store.queue.length, 4);
  });
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../features/capture/capture_models.dart';
import '../../features/employees/employees_models.dart';
import '../../theme/nanini_theme.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';
import '../farm_icons.dart';

/// Shorter wording for the diesel activities on the phone. The hub and the
/// diesel records keep the full descriptions (the entry still saves the
/// activity's real name); anything not listed shows its full name.
const _shortActivity = <String, (String?, String, Widget?)>{
  // (emoji, label, drawn picture) -- a picture where there's no fitting emoji.
  'spraying and fertilizing': (null, 'Spraying and Fertilizing', SprayerIcon()),
  'ploughing, planting, cultivating, harvesting, baling': ('🚜', 'Land work', null),
  'livestock care (feeding)': ('🐄', 'Feeding animals', null),
  'irrigation pumps and generators': (null, 'Generator', GeneratorIcon()),
  'firebreaks and firefighting': ('🔥', 'Fire', null),
  'road and fence maintenance': (null, 'Maintenance', FenceIcon()),
  'on-farm transport of products and inputs': (null, 'Transport on farm', TractorTrailerIcon()),
  'transport of produce to market': ('🏪', 'Transport to market', null),
  'personal use': ('👤', 'Personal', null),
};

/// (emoji, label, picture) for an activity as shown on the phone.
(String?, String, Widget?) _activityLabel(String name) => _shortActivity[name.trim().toLowerCase()] ?? (null, name, null);

enum _S { kind, tank, vehicle, litres, reading, activity, person, supplier, note, check }

/// Diesel: either diesel given out of a tank into a vehicle/machine, or a
/// delivery of diesel into a tank. Mirrors the hub's Diesel > Log entry.
class DieselFlow extends StatefulWidget {
  const DieselFlow({super.key});
  @override
  State<DieselFlow> createState() => _DieselFlowState();
}

class _DieselFlowState extends State<DieselFlow> {
  bool? isUsage;
  RefItem? tank;
  RefItem? vehicle;
  String litres = '';
  String reading = '';

  /// The vehicle's last meter reading, shown to start from; NEXT needs a
  /// new one (or NO METER).
  String? lastReading;
  bool readingTyped = false;
  RefItem? activity;
  bool activityChosen = false;
  RefPerson? person;
  final supplierCtrl = TextEditingController();
  String deliveryNote = '';
  int i = 0;

  List<_S> get steps => isUsage == false
      ? const [_S.kind, _S.tank, _S.litres, _S.supplier, _S.note, _S.check]
      : const [_S.kind, _S.tank, _S.vehicle, _S.person, _S.activity, _S.reading, _S.litres, _S.check];

  void next() => setState(() => i = (i + 1).clamp(0, steps.length - 1));
  void back() => i == 0 ? Navigator.of(context).pop() : setState(() => i--);

  void _need(String msg) => showNeed(context, msg);

  @override
  Widget build(BuildContext context) {
    final ref = context.watch<CaptureStore>().ref;
    final s = steps[i];
    StepPage page(String q, Widget child, {VoidCallback? onNext, String? hint, String nextLabel = 'NEXT', IconData nextIcon = Icons.arrow_forward}) => StepPage(
      task: 'Diesel',
      step: i + 1,
      steps: steps.length,
      question: q,
      hint: hint,
      onBack: back,
      onNext: onNext,
      nextLabel: nextLabel,
      nextIcon: nextIcon,
      child: child,
    );

    switch (s) {
      case _S.kind:
        return page(
          'What happened?',
          ListView(
            children: [
              BigChoice(
                emoji: '⛽',
                label: 'DIESEL - OUT',
                highlight: 'OUT',
                highlightColor: NaniniColors.red,
                selected: isUsage == true,
                onTap: () {
                  setState(() => isUsage = true);
                  next();
                },
              ),
              BigChoice(
                emoji: '🚚',
                label: 'DIESEL - IN',
                highlight: 'IN',
                highlightColor: NaniniColors.green,
                selected: isUsage == false,
                onTap: () {
                  setState(() => isUsage = false);
                  next();
                },
              ),
            ],
          ),
        );
      case _S.tank:
        return page(
          'Which tank?',
          ref.tanks.isEmpty
              ? const EmptyListNote()
              : ListView(
                  children: [
                    for (final t in ref.tanks)
                      BigChoice(
                        icon: Icons.local_gas_station,
                        label: t.name,
                        selected: tank?.id == t.id,
                        onTap: () {
                          setState(() => tank = t);
                          next();
                        },
                      ),
                  ],
                ),
        );
      case _S.vehicle:
        return page(
          'Which machine or vehicle?',
          ref.vehicles.isEmpty
              ? const EmptyListNote()
              : ListView(
                  children: [
                    for (final v in ref.vehicles)
                      BigChoice(
                        icon: v.unit == 'km' ? Icons.local_shipping : Icons.agriculture,
                        label: v.name,
                        selected: vehicle?.id == v.id,
                        onTap: () {
                          if (vehicle?.id != v.id) {
                            final last = _lastReading(context.read<CaptureStore>(), v);
                            setState(() {
                              vehicle = v;
                              lastReading = last;
                              reading = last ?? '';
                              readingTyped = false;
                            });
                          }
                          next();
                        },
                      ),
                  ],
                ),
        );
      case _S.litres:
        return page(
          isUsage == false ? 'How many litres were delivered?' : 'How many litres?',
          NumberPad(value: litres, unit: 'L', onChanged: (v) => setState(() => litres = v)),
          onNext: () => (padValue(litres) ?? 0) > 0 ? next() : _need('Type the litres'),
        );
      case _S.reading:
        final km = vehicle?.unit == 'km';
        final unchanged = lastReading != null && (!readingTyped || padValue(reading) == padValue(lastReading!));
        return page(
          km ? 'Kilometre reading (km)?' : 'Hour meter reading?',
          Column(
            children: [
              if (lastReading != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    readingTyped ? 'Last reading: ${lastReading!.replaceAll('.', ',')} ${km ? 'km' : 'hrs'}' : 'This is the last reading. Type the new one.',
                    style: const TextStyle(fontSize: 17, color: NaniniColors.muted),
                  ),
                ),
              Expanded(
                child: NumberPad(
                  value: reading,
                  unit: km ? 'km' : 'hrs',
                  replace: lastReading != null && !readingTyped,
                  onChanged: (v) => setState(() {
                    reading = v;
                    readingTyped = true;
                  }),
                ),
              ),
              TextButton(
                onPressed: () {
                  setState(() {
                    reading = '';
                    readingTyped = true;
                  });
                  next();
                },
                child: const Text('NO METER / CAN\'T READ IT', style: TextStyle(fontSize: 18)),
              ),
            ],
          ),
          hint: 'Look at the meter on the ${km ? 'dashboard' : 'machine'}',
          onNext: () async {
            if (reading.isEmpty) return _need('Type the reading, or tap NO METER');
            if (unchanged) return _need('Type the new reading, or tap NO METER');
            // A digit missed (22329 typed for 223291) or one too many: lower than
            // the last reading, or far above it -- check it before going on.
            final doubt = meterDoubt(padValue(reading), lastReading == null ? null : padValue(lastReading!), km: km);
            if (doubt != null && await _checkReading(doubt) != true) return;
            if (mounted) next();
          },
        );
      case _S.activity:
        return page(
          'What work is it for?',
          ListView(
            children: [
              for (final a in ref.activities)
                BigChoice(
                  label: _activityLabel(a.name).$2,
                  emoji: _activityLabel(a.name).$1,
                  leading: _activityLabel(a.name).$3,
                  selected: activityChosen && activity?.id == a.id,
                  onTap: () {
                    setState(() {
                      activity = a;
                      activityChosen = true;
                    });
                    next();
                  },
                ),
            ],
          ),
        );
      case _S.person:
        // The tank's farm (from its name, e.g. "Haaskraal main tank") first;
        // everyone else under FROM OTHER FARM. The members are on every farm's list.
        final tankFarm = ref.farms.where((f) => (tank?.name ?? '').toLowerCase().contains(farmDisplayName(f.name).toLowerCase())).firstOrNull?.id;
        return page(
          'Who filled the diesel?',
          PersonPicker(
            farmId: tankFarm,
            people: ref.peopleWithMembers(tankFarm),
            selectedIds: {?person?.id},
            onPick: (p) {
              setState(() => person = p);
              next();
            },
          ),
        );
      case _S.supplier:
        return page(
          'Supplier name?',
          ListView(
            children: [
              TextField(
                controller: supplierCtrl,
                style: const TextStyle(fontSize: 24),
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(hintText: 'e.g. Total, Engen'),
              ),
            ],
          ),
          hint: 'You may leave it empty',
          onNext: next,
        );
      case _S.note:
        return page(
          'Delivery note number?',
          Column(
            children: [
              Expanded(
                child: NumberPad(value: deliveryNote, decimal: false, onChanged: (v) => setState(() => deliveryNote = v)),
              ),
              TextButton(
                onPressed: () {
                  setState(() => deliveryNote = '');
                  next();
                },
                child: const Text('NO DELIVERY NOTE', style: TextStyle(fontSize: 18)),
              ),
            ],
          ),
          hint: 'The number on the slip from the driver',
          onNext: next,
        );
      case _S.check:
        final l = padValue(litres) ?? 0;
        return page(
          'Is this right?',
          ListView(
            children: [
              if (isUsage == true) ...[
                CheckLine(icon: Icons.water_drop, text: '${fmtNum(l)} L'),
                CheckLine(icon: Icons.local_gas_station, text: tank?.name ?? ''),
                CheckLine(icon: Icons.agriculture, text: vehicle?.name ?? ''),
                CheckLine(
                  icon: Icons.speed,
                  text: reading.isEmpty ? 'No meter reading' : 'Meter: ${reading.replaceAll('.', ',')} ${vehicle?.unit == 'km' ? 'km' : 'hrs'}',
                ),
                CheckLine(icon: Icons.work_outline, text: activity == null ? '' : _activityLabel(activity!.name).$2),
                if (person != null) CheckLine(icon: Icons.person, text: person!.name),
              ] else ...[
                CheckLine(icon: Icons.local_shipping, text: '${fmtNum(l)} L delivered'),
                CheckLine(icon: Icons.local_gas_station, text: tank?.name ?? ''),
                if (supplierCtrl.text.trim().isNotEmpty) CheckLine(icon: Icons.store, text: supplierCtrl.text.trim()),
                if (deliveryNote.isNotEmpty) CheckLine(icon: Icons.receipt, text: 'Delivery note $deliveryNote'),
              ],
            ],
          ),
          hint: 'If something is wrong, press BACK',
          nextLabel: 'SAVE',
          nextIcon: Icons.check,
          onNext: _save,
        );
    }
  }

  /// "Is the reading right?" -- true: it is, go on; otherwise fix it.
  Future<bool?> _checkReading(String doubt) => showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Check the reading', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
          content: Text('$doubt\n\nLook at the meter again: is ${reading.replaceAll('.', ',')} right?', style: const TextStyle(fontSize: 19)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('FIX IT', style: TextStyle(fontSize: 18))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('YES, IT IS RIGHT', style: TextStyle(fontSize: 18))),
          ],
        ),
      );

  /// The latest reading for [v]: from the hub, or one this phone wrote down
  /// since (not yet approved or synced).
  static String? _lastReading(CaptureStore store, RefItem v) {
    String? best = v.lastReading;
    DateTime? at = v.lastReadingAt;
    for (final e in [...store.queue, ...store.sent]) {
      if (e.module != CaptureModule.dieselUsage || e.payload['vehicle_id'] != v.id) continue;
      final r = (e.payload['reading'] as String? ?? '').trim();
      if (r.isEmpty || (at != null && !e.capturedAt.isAfter(at))) continue;
      best = r;
      at = e.capturedAt;
    }
    final clean = best?.replaceAll(',', '.').replaceAll(RegExp(r'[^0-9.]'), '');
    return clean == null || padValue(clean) == null ? null : clean;
  }

  Future<void> _save() async {
    final store = context.read<CaptureStore>();
    final l = padValue(litres) ?? 0;
    final today = dayStr(DateTime.now());
    if (isUsage == true) {
      await store.add(CaptureModule.dieselUsage, {
        'tank_id': tank!.id,
        'tank_name': tank!.name,
        'date': today,
        'litres': l,
        'vehicle_id': vehicle?.id,
        'vehicle_name': vehicle?.name,
        'unit': vehicle?.unit ?? 'hours',
        'reading': reading,
        'activity_id': activity?.id,
        'activity_name': activity?.name,
        'employee_id': person?.id,
        'employee_name': person?.name,
      }, '${fmtNum(l)} L into ${vehicle?.name}');
    } else {
      await store.add(CaptureModule.dieselPurchase, {
        'tank_id': tank!.id,
        'tank_name': tank!.name,
        'date': today,
        'litres': l,
        'supplier': supplierCtrl.text.trim(),
        'delivery_note': deliveryNote,
      }, '${fmtNum(l)} L delivered into ${tank!.name}');
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => SavedScreen(task: 'diesel', another: (_) => const DieselFlow()),
      ),
    );
  }
}

/// Why a new meter reading [now] looks wrong against the [last] one, or null:
/// lower than it (a digit missed: 22329 after 220411), or far above it (a
/// digit too many) -- more than 10 000 km or 1 000 hours on.
String? meterDoubt(double? now, double? last, {required bool km}) {
  if (now == null || last == null || last <= 0) return null;
  String n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
  final unit = km ? 'km' : 'hours';
  if (now < last) return 'It is lower than the last reading (${n(last)} $unit).';
  if (now - last > (km ? 10000 : 1000)) return 'It is ${n(now - last)} $unit more than the last reading (${n(last)} $unit).';
  return null;
}

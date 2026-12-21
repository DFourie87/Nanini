import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../features/capture/capture_models.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';

enum _S { kind, day, block, product, qty, more, target, method, water, safety, person, check }

/// The safety wear on the spray record, numbered as on the sheet.
const _safetyItems = ['Goggles', 'Protective clothing', 'Respiratory mask', 'Dust mask', 'Gloves', 'Boots'];

/// The fertilizer methods, as in the hub.
const _methods = ['Broadcast', 'Band / side dressing', 'Fertigation', 'Foliar', 'Incorporated before planting'];

/// Spray or fertilizer: which field / block / nethouse, the products and how
/// much, who applied it. Approved in the hub (Production) like diesel.
class ProductionFlow extends StatefulWidget {
  const ProductionFlow({super.key});
  @override
  State<ProductionFlow> createState() => _ProductionFlowState();
}

class _ProductionFlowState extends State<ProductionFlow> {
  bool? spray;
  DateTime? day;
  RefBlock? block;
  RefAgroProduct? product;
  String qty = '';
  final lines = <(RefAgroProduct, double)>[];
  final targetCtrl = TextEditingController();
  String? method;
  String water = '';
  final safety = <int>{};
  RefPerson? person;
  int i = 0;

  List<_S> get steps => spray == false
      ? const [_S.kind, _S.day, _S.block, _S.product, _S.qty, _S.more, _S.method, _S.target, _S.person, _S.check]
      : const [_S.kind, _S.day, _S.block, _S.product, _S.qty, _S.more, _S.target, _S.water, _S.safety, _S.person, _S.check];

  void go(_S s) => setState(() => i = steps.indexOf(s));
  void next() => setState(() => i = (i + 1).clamp(0, steps.length - 1));
  void back() {
    if (i == 0) return Navigator.of(context).pop();
    // From "anything else?" back to the last product's amount.
    if (steps[i] == _S.more && lines.isNotEmpty) {
      final (p, q) = lines.removeLast();
      setState(() {
        product = p;
        qty = q == q.roundToDouble() ? q.toInt().toString() : q.toString();
        i--;
      });
      return;
    }
    setState(() => i--);
  }

  void _need(String msg) => showNeed(context, msg);

  @override
  void dispose() {
    targetCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ref = context.watch<CaptureStore>().ref;
    final s = steps[i];
    final task = spray == false ? 'Fertilizer' : 'Spray';
    StepPage page(String q, Widget child, {VoidCallback? onNext, String? hint, String nextLabel = 'NEXT', IconData nextIcon = Icons.arrow_forward}) => StepPage(
          task: task,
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
    final kind = spray == false ? 'fertilizer' : 'chemical';
    final products = ref.agroProducts.where((p) => p.kind == kind).toList();

    switch (s) {
      case _S.kind:
        return page(
          'What was put on?',
          ListView(children: [
            BigChoice(emoji: '💧', label: 'SPRAY (CHEMICAL)', selected: spray == true, onTap: () {
              setState(() => spray = true);
              next();
            }),
            BigChoice(emoji: '🌱', label: 'FERTILIZER', selected: spray == false, onTap: () {
              setState(() => spray = false);
              next();
            }),
          ]),
        );
      case _S.day:
        return page(
          'Which day?',
          DayChoice(
            selected: day,
            onPick: (d) {
              setState(() => day = d);
              next();
            },
          ),
        );
      case _S.block:
        final farms = {for (final f in ref.farms) f.id: f.name};
        final several = ref.blocks.map((b) => b.farmId).toSet().length > 1;
        return page(
          'Which field, block or nethouse?',
          ref.blocks.isEmpty
              ? const EmptyListNote()
              : ListView(children: [
                  for (final b in ref.blocks)
                    BigChoice(
                      icon: b.kind == 'nethouse' ? Icons.house_siding : Icons.grid_on,
                      label: b.name,
                      sub: [if (several && farms[b.farmId] != null) farms[b.farmId]!, if ((b.crop ?? '').isNotEmpty) b.crop!].join(' · '),
                      selected: block?.id == b.id,
                      onTap: () {
                        setState(() => block = b);
                        next();
                      },
                    ),
                ]),
        );
      case _S.product:
        return page(
          spray == false ? 'Which fertilizer?' : 'Which chemical?',
          products.isEmpty
              ? const EmptyListNote()
              : ListView(children: [
                  for (final p in products)
                    BigChoice(
                      icon: spray == false ? Icons.grass : Icons.science,
                      label: p.name,
                      selected: product?.id == p.id,
                      onTap: () {
                        setState(() {
                          if (product?.id != p.id) qty = '';
                          product = p;
                        });
                        next();
                      },
                    ),
                ]),
        );
      case _S.qty:
        final unit = product?.unit ?? 'L';
        return page(
          'How much ${product?.name ?? ''}?',
          NumberPad(value: qty, unit: unit, onChanged: (v) => setState(() => qty = v)),
          hint: 'All of it, for the whole ${block?.kind == 'nethouse' ? 'nethouse' : 'block'} (in $unit)',
          onNext: () {
            final q = padValue(qty) ?? 0;
            if (q <= 0) return _need('Type how much');
            setState(() {
              lines.add((product!, q));
              product = null;
              qty = '';
            });
            next();
          },
        );
      case _S.more:
        return page(
          spray == false ? 'Another fertilizer?' : 'Another chemical in the tank?',
          ListView(children: [
            for (final (p, q) in lines) CheckLine(icon: spray == false ? Icons.grass : Icons.science, text: '${p.name}: ${fmtNum(q)} ${p.unit}'),
            const SizedBox(height: 12),
            BigChoice(icon: Icons.add, label: 'YES, ADD ANOTHER', onTap: () => go(_S.product)),
            BigChoice(icon: Icons.arrow_forward, label: 'NO, THAT IS ALL', onTap: next),
          ]),
        );
      case _S.target:
        return page(
          spray == false ? 'Why? (e.g. top dressing)' : 'What was it sprayed for?',
          ListView(children: [
            TextField(
              controller: targetCtrl,
              style: const TextStyle(fontSize: 24),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(hintText: spray == false ? 'e.g. Top dressing' : 'e.g. Aphids, blight, weeds'),
            ),
          ]),
          hint: spray == false ? 'You may leave it empty' : 'The pest, disease or weed',
          onNext: () => spray == true && targetCtrl.text.trim().isEmpty ? _need('Type what it was sprayed for') : next(),
        );
      case _S.method:
        return page(
          'How did it go on?',
          ListView(children: [
            for (final m in _methods)
              BigChoice(label: m.toUpperCase(), selected: method == m, onTap: () {
                setState(() => method = m);
                next();
              }),
          ]),
        );
      case _S.water:
        return page(
          'How much water in the tank (all loads)?',
          Column(children: [
            Expanded(child: NumberPad(value: water, unit: 'L', onChanged: (v) => setState(() => water = v))),
            TextButton(
              onPressed: () {
                setState(() => water = '');
                next();
              },
              child: const Text('NO WATER / DON\'T KNOW', style: TextStyle(fontSize: 18)),
            ),
          ]),
          onNext: next,
        );
      case _S.safety:
        return page(
          'What safety wear was worn?',
          ListView(children: [
            for (final (n, item) in _safetyItems.indexed)
              BigChoice(
                icon: safety.contains(n + 1) ? Icons.check_box : Icons.check_box_outline_blank,
                label: '${n + 1}. ${item.toUpperCase()}',
                selected: safety.contains(n + 1),
                onTap: () => setState(() => safety.contains(n + 1) ? safety.remove(n + 1) : safety.add(n + 1)),
              ),
          ]),
          hint: 'Tap each one that was worn',
          onNext: () => safety.isEmpty ? _need('Tap the safety wear that was worn') : next(),
        );
      case _S.person:
        return page(
          spray == false ? 'Who put it on?' : 'Who sprayed?',
          PersonPicker(
            farmId: block?.farmId,
            people: ref.people,
            selectedIds: {?person?.id},
            onPick: (p) {
              setState(() => person = p);
              next();
            },
          ),
        );
      case _S.check:
        return page(
          'Is this right?',
          ListView(children: [
            CheckLine(icon: Icons.event, text: day == null ? '' : dayStr(day!)),
            CheckLine(icon: Icons.grid_on, text: '${block?.name ?? ''}${(block?.crop ?? '').isEmpty ? '' : ' (${block!.crop})'}'),
            for (final (p, q) in lines) CheckLine(icon: spray == false ? Icons.grass : Icons.science, text: '${p.name}: ${fmtNum(q)} ${p.unit}'),
            if (targetCtrl.text.trim().isNotEmpty) CheckLine(icon: Icons.bug_report_outlined, text: targetCtrl.text.trim()),
            if (method != null) CheckLine(icon: Icons.agriculture, text: method!),
            if (spray == true && water.isNotEmpty) CheckLine(icon: Icons.water_drop, text: '${water.replaceAll('.', ',')} L water'),
            if (spray == true) CheckLine(icon: Icons.health_and_safety, text: [for (final n in safety.toList()..sort()) _safetyItems[n - 1]].join(', ')),
            if (person != null) CheckLine(icon: Icons.person, text: person!.name),
          ]),
          hint: 'If something is wrong, press BACK',
          nextLabel: 'SAVE',
          nextIcon: Icons.check,
          onNext: _save,
        );
    }
  }

  Future<void> _save() async {
    final store = context.read<CaptureStore>();
    final b = block!;
    final isSpray = spray == true;
    final w = padValue(water);
    await store.add(isSpray ? CaptureModule.spray : CaptureModule.fertilizer, {
      'block_id': b.id,
      'block_name': b.name,
      'planting_id': b.plantingId,
      'crop': b.crop,
      'date': dayStr(day ?? DateTime.now()),
      'target': targetCtrl.text.trim().isEmpty ? null : targetCtrl.text.trim(),
      if (!isSpray) 'method': method,
      if (isSpray && w != null && w > 0) 'water_l': w,
      if (isSpray) 'safety_wear': (safety.toList()..sort()).join(','),
      'employee_id': person?.id,
      'employee_name': person?.name,
      'products': [
        for (final (p, q) in lines) {'product_id': p.id, 'product_name': p.name, 'unit': p.unit, 'quantity': q},
      ],
    }, '${isSpray ? 'Spray' : 'Fertilizer'} on ${b.name}: ${lines.map((l) => l.$1.name).join(', ')}');
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => SavedScreen(task: isSpray ? 'spray' : 'fertilizer', another: (_) => const ProductionFlow())),
    );
  }
}

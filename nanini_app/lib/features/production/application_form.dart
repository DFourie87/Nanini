import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/widgets/date_pick.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'pivot_sketch.dart';

/// Records a spray or fertilizer application (new, or [existing] to change)
/// with everything GLOBALG.A.P. asks for. Returns true when saved.
Future<bool?> showApplicationForm(BuildContext context, ProductionData data,
        {required String kind, required String farmId, String? blockId, AgroApplication? existing}) =>
    Navigator.of(context).push<bool>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ApplicationForm(data: data, kind: existing?.kind ?? kind, farmId: existing?.farmId ?? farmId, blockId: existing?.blockId ?? blockId, existing: existing),
    ));

/// A new instruction to spray / put fertilizer on, or [existing] to change.
/// Returns true when saved.
Future<bool?> showInstructionForm(BuildContext context, ProductionData data,
        {required String kind, required String farmId, String? blockId, AgroInstruction? existing}) =>
    Navigator.of(context).push<bool>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ApplicationForm(
          data: data, kind: existing?.kind ?? kind, farmId: existing?.farmId ?? farmId, blockId: existing?.blockId ?? blockId, instruction: existing, asInstruction: true),
    ));

/// The sprayers the chemicals are applied with (a spray's equipment).
const kSprayers = ['Knapsack - 16L', 'Jacto Condor M12 Spray - 800L', 'Jacto Coral AM14 Spray - 2000L'];

class ApplicationForm extends StatefulWidget {
  const ApplicationForm({super.key, required this.data, required this.kind, required this.farmId, this.blockId, this.existing, this.instruction, this.asInstruction = false});
  final ProductionData data;
  final String kind;
  final String farmId;
  final String? blockId;
  final AgroApplication? existing;

  /// An instruction (what must go on), not the record of what went on: no
  /// times, safety wear, weather, left-over mix or harvest date.
  final bool asInstruction;
  final AgroInstruction? instruction;
  @override
  State<ApplicationForm> createState() => _ApplicationFormState();
}

class _Line {
  _Line({this.productId, String qty = '', String batch = '', this.perWater = false})
      : qty = TextEditingController(text: qty),
        batch = TextEditingController(text: batch);
  String? productId;

  /// How much: on a spray instruction the rate from the label (per ha, or
  /// per 100 L water when [perWater]); else the amount used.
  final TextEditingController qty;
  bool perWater;
  final TextEditingController batch;

  /// The label's crop and pest picked (a spray instruction): fills the rate.
  String? useId;
}

class _ApplicationFormState extends State<ApplicationForm> {
  ProductionData get data => widget.data;
  bool get spray => widget.kind == 'spray';
  bool get instr => widget.asInstruction;

  /// A spray instruction: the chemicals by their label rate, the totals and
  /// the amount per tank / drum worked out.
  bool get byRate => instr && spray;

  /// What the form starts from: the application or the instruction.
  late final AgroApplication? _base = widget.existing ?? widget.instruction?.toDraft();
  late String date = _base?.date ?? todayStr();
  String? blockId;
  String? plantingId;
  late final area = TextEditingController(text: _n(_base?.areaHa));
  late final start = TextEditingController(text: _base?.startTime ?? '');
  late final end = TextEditingController(text: _base?.endTime ?? '');
  late final target = TextEditingController(text: _base?.target ?? '');
  late final water = TextEditingController(text: _n(_base?.waterL));
  late final equipment = TextEditingController(text: _base?.equipment ?? '');
  late final operator = TextEditingController(text: _base?.operatorName ?? '');
  String? operatorId;
  late final recommended = TextEditingController(text: _base?.recommendedBy ?? '');
  late final weather = TextEditingController(text: _base?.weather ?? '');
  late final notes = TextEditingController(text: _base?.notes ?? '');
  late final surplus = TextEditingController(text: _base?.surplus ?? '');
  late String? method = _base?.method;
  late String? endDate = _base?.endDate;
  late String? harvestDate = _base?.harvestDate;
  late final Set<int> safety = {...?_base?.safetyNumbers};
  late final List<_Line> lines = _base == null || _base.products.isEmpty
      ? [_Line()]
      : [for (final l in _base.products) _startLine(l)];
  bool saving = false;

  /// The buyer's spray guide for this farm and crop (Peppadew on
  /// Doornbult): none elsewhere.
  List<SprayGuideLine> get _guide => spray ? guideFor(data.sprayGuide, widget.farmId, data.planting(plantingId)?.crop) : const [];

  _Line _startLine(AppProduct l) {
    if (!byRate) return _Line(productId: l.productId, qty: _n(l.quantity), batch: l.batchNo ?? '');
    final perWater = (l.rateUnit ?? '').endsWith('/100 L');
    final rate = l.rate ?? applicationRate(l.quantity, '', area: _base?.areaHa)?.$1;
    return _Line(productId: l.productId, qty: rate == null ? '' : _n(double.parse(rate.toStringAsFixed(3))), perWater: perWater);
  }

  /// A line's total for the block: worked out from its rate on a spray
  /// instruction (null: the area or water it needs is missing).
  double? _total(_Line l) {
    final v = parseNum(l.qty.text);
    if (v == null || !byRate) return v;
    return sprayTotal(v, perWater: l.perWater, areaHa: parseNum(area.text), waterL: parseNum(water.text));
  }

  static String _n(double? v) => v == null ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString());

  @override
  void initState() {
    super.initState();
    operatorId = _base?.operatorId;
    _setBlock(widget.blockId, keepArea: _base != null);
    if (_base != null) plantingId = _base.plantingId;
  }

  void _setBlock(String? id, {bool keepArea = false}) {
    blockId = id;
    final b = data.block(id);
    plantingId = b == null ? null : currentPlanting(b.id, data.plantings)?.id;
    if (!keepArea && b?.area != null) area.text = b!.area!.toStringAsFixed(2);
  }

  List<AgroProduct> get _products => data.products.where((p) => p.kind == (spray ? 'chemical' : 'fertilizer') && (p.active || lines.any((l) => l.productId == p.id))).toList();

  double? _bookStock(String productId) {
    final p = data.productsById[productId];
    // A chemical's pack sizes are one product in the shed.
    final card = stockCard(widget.farmId, productId, data.moves, data.applications.where((a) => a.id != widget.existing?.id).toList(),
        ids: p == null ? null : packIds(p, data.products));
    return card.isEmpty ? null : card.last.balance;
  }

  AgroApplication? _build() {
    final products = <AppProduct>[];
    final unit = {for (final p in data.products) p.id: p.unit};
    final a = parseNum(area.text);
    for (final l in lines) {
      final q = _total(l);
      if (l.productId == null || q == null || q <= 0) continue;
      if (byRate) {
        products.add(AppProduct(productId: l.productId!, quantity: q, rate: parseNum(l.qty.text), rateUnit: '${unit[l.productId] ?? 'L'}/${l.perWater ? '100 L' : 'ha'}'));
        continue;
      }
      final rate = applicationRate(q, unit[l.productId] ?? 'L', area: a);
      products.add(AppProduct(productId: l.productId!, quantity: q, rate: rate?.$1, rateUnit: rate?.$2, batchNo: l.batch.text.trim().isEmpty ? null : l.batch.text.trim()));
    }
    String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    return AgroApplication(
      id: widget.existing?.id ?? '',
      kind: widget.kind,
      farmId: widget.farmId,
      blockId: blockId ?? '',
      plantingId: plantingId,
      date: date,
      startTime: t(start),
      endTime: t(end),
      areaHa: a,
      target: t(target),
      recommendedBy: t(recommended),
      operatorId: operatorId,
      operatorName: t(operator),
      equipment: t(equipment),
      waterL: spray ? parseNum(water.text) : null,
      method: spray ? null : method,
      weather: spray ? t(weather) : null,
      notes: t(notes),
      captureEntryId: widget.existing?.captureEntryId,
      products: products,
      surplus: spray ? t(surplus) : null,
      endDate: spray && endDate != null && endDate!.compareTo(date) > 0 ? endDate : null,
      safetyWear: spray && safety.isNotEmpty ? (safety.toList()..sort()).join(',') : null,
      harvestDate: spray ? harvestDate : null,
    );
  }

  /// What is still missing for a complete GLOBALG.A.P. record.
  List<String> _missing(AgroApplication a) => [
        if (blockId == null) 'the field, block or nethouse',
        if (a.products.isEmpty) 'a product and how much',
        if ((a.operatorName ?? '').isEmpty) 'who applied it',
        if (spray && (a.target ?? '').isEmpty) 'the pest, disease or weed',
        if ((a.areaHa ?? 0) <= 0) 'the area (ha)',
        if (spray && safety.isEmpty) 'the safety wear',
      ];

  Future<void> _save() async {
    final a = _build()!;
    if (instr) {
      final missing = [
        if (blockId == null) 'the field, block or nethouse',
        if (a.products.isEmpty) 'a product and how much',
        if (spray && (a.target ?? '').isEmpty) 'the pest, disease or weed',
        if ((a.areaHa ?? 0) <= 0) 'the area (ha)',
        if (byRate && (a.waterL ?? 0) <= 0 && lines.any((l) => l.perWater && (parseNum(l.qty.text) ?? 0) > 0)) 'the water (L), for the rates per 100 L',
      ];
      if (missing.isNotEmpty) {
        await showProblem(context, 'Fill in ${missing.join(', ')}.');
        return;
      }
      setState(() => saving = true);
      final ok = await trySave(context, () => data.repo.saveInstruction(AgroInstruction.fromDraft(a, id: widget.instruction?.id ?? '', status: widget.instruction?.status ?? 'open')));
      if (!mounted) return;
      setState(() => saving = false);
      if (ok) Navigator.pop(context, true);
      return;
    }
    final missing = _missing(a);
    if (missing.isNotEmpty) {
      await showProblem(context, 'Fill in ${missing.join(', ')}.');
      return;
    }
    setState(() => saving = true);
    final ok = await trySave(context, () => data.repo.saveApplication(a));
    if (!mounted) return;
    setState(() => saving = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final blocks = data.blocksOf(widget.farmId);
    final plantings = blockId == null ? <Planting>[] : data.plantingsOf(blockId!);
    final products = _products;
    final draft = _build()!;
    final harvest = earliestHarvest(draft, data.productsById, crop: data.planting(plantingId)?.crop);
    final rei = reEntryHours(draft, data.productsById);
    final people = data.peopleOf(widget.farmId);
    return Scaffold(
      appBar: NaniniAppBar(
          title: instr
              ? '${widget.instruction == null ? 'New' : 'Change'} ${spray ? 'spray' : 'fertilizer'} instruction'
              : '${widget.existing == null ? 'New' : 'Change'} ${spray ? 'spray' : 'fertilizer'} application'),
      body: ListView(
        // The phone's navigation bar: the Save button stays above it.
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Section('Where and when', [
                    Wrap(spacing: 12, runSpacing: 12, children: [
                      SizedBox(
                        width: 260,
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          key: const Key('app_block'),
                          initialValue: blocks.any((b) => b.id == blockId) ? blockId : null,
                          decoration: const InputDecoration(labelText: 'Field, block or nethouse'),
                          items: [for (final b in blocks) DropdownMenuItem(value: b.id, child: Text('${b.name} (${ProductionBlock.kindLabel(b.kind)})', overflow: TextOverflow.ellipsis))],
                          onChanged: (v) => setState(() => _setBlock(v)),
                        ),
                      ),
                      SizedBox(
                        width: 260,
                        child: DropdownButtonFormField<String?>(
                          isExpanded: true,
                          initialValue: plantings.any((p) => p.id == plantingId) ? plantingId : null,
                          decoration: const InputDecoration(labelText: 'Crop'),
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('No crop (e.g. before planting)', overflow: TextOverflow.ellipsis)),
                            for (final p in plantings) DropdownMenuItem<String?>(value: p.id, child: Text('${p.label}${p.plantedOn == null ? '' : ', planted ${fmtDateDisplay(p.plantedOn)}'}', overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (v) => setState(() => plantingId = v),
                        ),
                      ),
                      SizedBox(width: 130, child: TextField(controller: area, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Area (ha)'), onChanged: (_) => setState(() {}))),
                      OutlinedButton.icon(
                        key: const Key('app_date'),
                        icon: const Icon(Icons.event),
                        label: Text(instr ? 'To be done on ${fmtDateDisplay(date)}' : fmtDateDisplay(date)),
                        onPressed: () async {
                          final d = await pickDate(context,
                              initialDate: parseDateStr(date) ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(Duration(days: instr ? 365 : 1)));
                          if (d != null) setState(() => date = toDateStr(d));
                        },
                      ),
                      if (spray && !instr)
                        OutlinedButton.icon(
                          icon: const Icon(Icons.event_repeat),
                          label: Text(endDate == null || endDate!.compareTo(date) <= 0 ? 'Finished the same day' : 'Finished ${fmtDateDisplay(endDate)}'),
                          onPressed: () async {
                            final d = await pickDate(context, initialDate: parseDateStr(endDate ?? date) ?? DateTime.now(), firstDate: parseDateStr(date) ?? DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)));
                            if (d != null) setState(() => endDate = toDateStr(d));
                          },
                        ),
                      if (spray && !instr) ...[
                        SizedBox(width: 260, child: TextField(controller: start, decoration: const InputDecoration(labelText: 'Start (07:30)'))),
                        SizedBox(width: 260, child: TextField(controller: end, decoration: const InputDecoration(labelText: 'End (09:15)'))),
                      ],
                    ]),
                  ]),
                  _Section(instr ? (spray ? 'What to spray' : 'What fertilizer to put on') : (spray ? 'What was sprayed' : 'What fertilizer went on'), [
                    if (products.isEmpty)
                      Text('No ${spray ? 'chemicals' : 'fertilizers'} yet: add them under Stock > Products first.', style: const TextStyle(color: NaniniColors.red)),
                    for (final (i, l) in lines.indexed) _lineRow(i, l, products, parseNum(area.text)),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(onPressed: () => setState(() => lines.add(_Line())), icon: const Icon(Icons.add), label: Text(spray ? 'Add another product to the tank mix' : 'Add another fertilizer')),
                    ),
                    if (spray) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 12, runSpacing: 12, children: [
                        SizedBox(width: 320, child: TextField(controller: target, decoration: const InputDecoration(labelText: 'Justification / reason (pest, disease, weed)', hintText: 'e.g. Early blight'))),
                        SizedBox(
                            width: 160,
                            child: TextField(
                                key: const Key('app_water'),
                                controller: water,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(labelText: byRate ? 'Water, total (L)' : 'Water (L)'),
                                onChanged: (_) => setState(() {}))),
                        // How many tanks / 200 L drums that is.
                        if (byRate && (parseNum(water.text) ?? 0) > 0)
                          if (sprayFill(equipment.text) case final fill?)
                            Padding(
                              padding: const EdgeInsets.only(top: 14),
                              child: Text('= ${sprayFillsText(parseNum(water.text)!, fill)}', key: const Key('app_fills'), style: const TextStyle(fontWeight: FontWeight.w700)),
                            )
                          else
                            const Padding(padding: EdgeInsets.only(top: 14), child: Text('Pick the sprayer to see the tanks / drums', style: TextStyle(color: NaniniColors.muted))),
                      ]),
                    ] else ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 12, runSpacing: 12, children: [
                        SizedBox(
                          width: 280,
                          child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: method,
                            decoration: InputDecoration(labelText: instr ? 'How to put it on' : 'How it went on'),
                            items: [for (final m in {...AgroApplication.fertilizerMethods, ?method}) DropdownMenuItem(value: m, child: Text(m))],
                            onChanged: (v) => setState(() => method = v),
                          ),
                        ),
                        // Broadcast: the spreader from the list.
                        if (method == 'Broadcast')
                          SizedBox(
                            width: 280,
                            child: DropdownButtonFormField<String>(
                              key: const Key('app_spreader'),
                              isExpanded: true,
                              initialValue: equipment.text.trim().isEmpty ? null : equipment.text.trim(),
                              decoration: const InputDecoration(labelText: 'Spreader'),
                              items: [
                                for (final e in [
                                  ...kSpreaders,
                                  if (equipment.text.trim().isNotEmpty && !kSpreaders.contains(equipment.text.trim())) equipment.text.trim(),
                                ])
                                  DropdownMenuItem(value: e, child: Text(e, overflow: TextOverflow.ellipsis)),
                              ],
                              onChanged: (v) => setState(() => equipment.text = v ?? ''),
                            ),
                          ),
                        SizedBox(width: 320, child: TextField(controller: target, decoration: const InputDecoration(labelText: 'Why (e.g. top dressing, soil analysis)'))),
                      ]),
                    ],
                    if (harvest != null || rei != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: _Banner(
                          icon: Icons.timer_outlined,
                          color: NaniniColors.amber,
                          text: [
                            if (harvest != null) 'Withholding period: harvest from ${fmtDateDisplay(harvest)} at the earliest.',
                            if (rei != null) 'Re-entry: nobody in the ${blockLabel()} for $rei hours after spraying.',
                          ].join('\n'),
                        ),
                      ),
                    ..._labelWarnings(draft),
                    if (draft.products.isNotEmpty) _costLine(draft),
                    if (!spray && method == 'Broadcast' && equipment.text.trim() == kViconRoM) _spreadSetup(draft),
                    if (spray && !instr) ...[
                      const SizedBox(height: 12),
                      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        OutlinedButton.icon(
                          key: const Key('app_harvest'),
                          icon: const Icon(Icons.agriculture),
                          label: Text(harvestDate == null ? 'Actual harvest date: not yet' : 'Actual harvest date: ${fmtDateDisplay(harvestDate)}'),
                          onPressed: () async {
                            final d = await pickDate(context, initialDate: parseDateStr(harvestDate ?? harvest ?? date) ?? DateTime.now(), firstDate: parseDateStr(date) ?? DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 365)));
                            if (d != null) setState(() => harvestDate = toDateStr(d));
                          },
                        ),
                        if (harvestDate != null) TextButton(onPressed: () => setState(() => harvestDate = null), child: const Text('Clear')),
                        if (harvestDate != null && harvest != null && harvestDate!.compareTo(harvest) < 0)
                          Text('Before the withholding period ended (${fmtDateDisplay(harvest)})', style: const TextStyle(color: NaniniColors.red, fontWeight: FontWeight.w700)),
                      ]),
                    ],
                  ]),
                  _Section('Who and how', [
                    if (spray && !instr) ...[
                      Text('Safety wear', style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final (i, item) in AgroApplication.safetyItems.indexed)
                          FilterChip(
                            key: Key('app_safety_${i + 1}'),
                            label: Text('${i + 1}. $item'),
                            selected: safety.contains(i + 1),
                            onSelected: (v) => setState(() => v ? safety.add(i + 1) : safety.remove(i + 1)),
                          ),
                      ]),
                      const SizedBox(height: 12),
                    ],
                    Wrap(spacing: 12, runSpacing: 12, children: [
                      SizedBox(
                        width: 300,
                        child: Autocomplete<String>(
                          initialValue: TextEditingValue(text: operator.text),
                          optionsBuilder: (v) => [for (final p in people) p.displayName].where((n) => n.toLowerCase().contains(v.text.toLowerCase())),
                          onSelected: (n) {
                            operator.text = n;
                            operatorId = people.where((p) => p.displayName == n).firstOrNull?.id;
                          },
                          fieldViewBuilder: (ctx, c, focus, submit) => TextField(
                            key: const Key('app_operator'),
                            controller: c,
                            focusNode: focus,
                            decoration: InputDecoration(labelText: instr ? 'Who must do it (full name)' : 'Operator (full name)'),
                            onChanged: (v) {
                              operator.text = v;
                              operatorId = null;
                            },
                          ),
                        ),
                      ),
                      if (spray)
                        SizedBox(
                          width: 300,
                          child: DropdownButtonFormField<String>(
                            key: const Key('app_equipment'),
                            isExpanded: true,
                            initialValue: equipment.text.trim().isEmpty ? null : equipment.text.trim(),
                            decoration: const InputDecoration(labelText: 'Sprayer'),
                            items: [
                              // One typed in before the list (kept when the spray is edited).
                              for (final e in [
                                ...kSprayers,
                                if (equipment.text.trim().isNotEmpty && !kSprayers.contains(equipment.text.trim())) equipment.text.trim(),
                              ])
                                DropdownMenuItem(value: e, child: Text(e, overflow: TextOverflow.ellipsis)),
                            ],
                            onChanged: (v) => setState(() => equipment.text = v ?? ''),
                          ),
                        )
                      else if (method != 'Broadcast')
                        SizedBox(width: 260, child: TextField(controller: equipment, decoration: const InputDecoration(labelText: 'Spreader / equipment'))),
                      SizedBox(width: 300, child: TextField(controller: recommended, decoration: const InputDecoration(labelText: 'Authorised by (full name)'))),
                      if (spray && !instr) SizedBox(width: 300, child: TextField(controller: weather, decoration: const InputDecoration(labelText: 'Weather (wind, temperature)'))),
                      if (spray && !instr)
                        SizedBox(width: 400, child: TextField(controller: surplus, decoration: const InputDecoration(labelText: 'Mix left over / tank washings: what was done with it'))),
                    ]),
                    const SizedBox(height: 12),
                    TextField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notes')),
                  ]),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    key: const Key('app_save'),
                    onPressed: saving ? null : _save,
                    icon: const Icon(Icons.check),
                    label: Text(saving ? 'Saving…' : 'Save'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// What the products applied cost, in total and per ha.
  /// The Vicon RO-M's setup for each fertilizer: the rate and what must come
  /// out per minute at the farm's 18 m and 7 km/h (the catch test).
  Widget _spreadSetup(AgroApplication a) {
    final area = a.areaHa ?? 0;
    final rows = <String>[
      for (final l in a.products)
        if (data.productsById[l.productId] case final p?)
          area > 0
              ? '${p.isChemical ? p.name : shedName(p.name)}: ${fmtQty(l.quantity / area, 'kg')}/ha -- ${fmtQty(spreadKgPerMin(l.quantity / area), 'kg')} a minute must come out'
              : '${shedName(p.name)}: fill in the area to work out the rate',
    ];
    final pivot = pivotPlan(data, a);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Banner(
          icon: Icons.agriculture_outlined,
          color: NaniniColors.green,
          text: [
            'Vicon RO-M setup: ${fmtQty(kSpreadWidthM, 'm')} wide at ${fmtQty(kSpreadSpeedKmh, 'km/h')}',
            ...rows,
            'Check: run the spreader for 1 minute and weigh what came out.',
          ].join('\n'),
          key: const Key('spread_setup'),
        ),
        // A pivot on Limpopodraai: the loads per half.
        if (pivot != null)
          for (final (p, loads) in pivot) Padding(padding: const EdgeInsets.only(top: 12), child: PivotSketch(product: p, loads: loads)),
      ]),
    );
  }

  Widget _costLine(AgroApplication a) {
    final c = applicationCost(a, data.productsById);
    final area = a.areaHa ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        [
          '${instr ? 'Cost of what is to go on' : 'Cost of what was applied'}: ${fmtRCents(c.total)} excl. VAT${area > 0 ? ' (${fmtRCents(c.total / area)}/ha)' : ''}',
          if (c.unpriced.isNotEmpty) 'No price yet for ${c.unpriced.join(', ')} -- not counted',
        ].join('\n'),
        key: const Key('app_cost'),
        style: TextStyle(fontWeight: FontWeight.w700, color: c.unpriced.isEmpty ? NaniniColors.ink : NaniniColors.amber),
      ),
    );
  }

  String blockLabel() => ProductionBlock.kindLabel(data.block(blockId)?.kind ?? 'field').toLowerCase();

  /// A chemical not registered for the crop (its "registered for" list
  /// doesn't name it) -- GLOBALG.A.P. wants products registered for the crop.
  List<Widget> _labelWarnings(AgroApplication a) {
    final crop = data.planting(plantingId)?.crop.trim().toLowerCase();
    if (!spray || crop == null || crop.isEmpty) return const [];
    final off = [
      for (final l in a.products)
        if (data.productsById[l.productId] case final p? when (p.crops ?? '').trim().isNotEmpty && !p.crops!.toLowerCase().contains(crop)) p.name,
    ];
    if (off.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _Banner(icon: Icons.warning_amber, color: NaniniColors.red, text: '${off.join(', ')}: not registered for ${data.planting(plantingId)!.crop} on its list -- check the label.'),
      ),
    ];
  }

  /// The pests and diseases on [p]'s label for the planting's crop: picking
  /// one fills in its rate (the highest of the label's range; per ha or per
  /// 100 L water), which can still be changed.
  List<Widget> _labelUse(int i, _Line l, AgroProduct p) {
    final uses = labelUsesForCrop(labelUsesFor(p, data.products, data.labelUses), data.planting(plantingId)?.crop);
    if (uses.isEmpty) return const [];
    final u = uses.where((u) => u.id == l.useId).firstOrNull;
    final fills = u != null && u.perWater != null && u.rate != null && (u.rateUnit ?? '').startsWith('${p.unit}/');
    return [
      SizedBox(
        width: 300,
        child: DropdownButtonFormField<String>(
          key: Key('app_label_use_$i'),
          isExpanded: true,
          initialValue: u?.id,
          decoration: const InputDecoration(labelText: 'Pest / disease (label)'),
          items: [for (final x in uses) DropdownMenuItem(value: x.id, child: Text('${x.crop}: ${x.pest}', overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() {
            l.useId = v;
            final x = uses.where((x) => x.id == v).firstOrNull;
            if (x != null && x.perWater != null && x.rate != null && (x.rateUnit ?? '').startsWith('${p.unit}/')) {
              l.qty.text = _n(x.rate!);
              l.perWater = x.perWater!;
            }
          }),
        ),
      ),
      if (u != null)
        Text(
          'Label: ${u.rateText}${fills ? '' : ' -- fill in the rate'}${(u.remarks ?? '').isEmpty ? '' : '  (${u.remarks})'}',
          key: Key('app_label_rate_$i'),
          style: const TextStyle(color: NaniniColors.muted),
        ),
    ];
  }

  Widget _lineRow(int i, _Line l, List<AgroProduct> products, double? area) {
    final p = data.productsById[l.productId];
    final q = _total(l);
    final w = parseNum(water.text);
    final rate = byRate || p == null || q == null ? null : applicationRate(q, p.unit, area: area);
    final per100 = byRate || p == null || q == null || !spray ? null : applicationRate(q, p.unit, waterL: w, perWater: true);
    final fill = byRate ? sprayFill(equipment.text) : null;
    final stock = p == null || !p.inShed ? null : _bookStock(p.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 300,
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              key: Key('app_product_$i'),
              initialValue: l.productId,
              decoration: InputDecoration(labelText: spray ? 'Chemical' : 'Fertilizer'),
              items: [for (final x in products) DropdownMenuItem(value: x.id, child: Text(x.name, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() {
                l.productId = v;
                l.useId = null;
              }),
            ),
          ),
          if (byRate && p != null) ..._labelUse(i, l, p),
          SizedBox(
            width: 140,
            child: TextField(
              key: Key('app_qty_$i'),
              controller: l.qty,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: byRate ? 'Label rate (${p?.unit ?? 'L / kg'})' : '${instr ? 'To put on' : 'Used'} (${p?.unit ?? 'L / kg'})'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (byRate) ...[
            SizedBox(
              width: 170,
              child: DropdownButtonFormField<bool>(
                key: Key('app_rate_basis_$i'),
                isExpanded: true,
                initialValue: l.perWater,
                decoration: const InputDecoration(labelText: 'Per'),
                items: const [DropdownMenuItem(value: false, child: Text('per ha')), DropdownMenuItem(value: true, child: Text('per 100 L water'))],
                onChanged: (v) => setState(() => l.perWater = v ?? false),
              ),
            ),
            if ((parseNum(l.qty.text) ?? 0) > 0)
              Chip(
                key: Key('app_total_$i'),
                label: Text(q == null ? (l.perWater ? 'Fill in the water for the total' : 'Fill in the area for the total') : 'Total: ${fmtQty(q, p?.unit ?? '')}'),
              ),
            if (q != null && q > 0 && fill != null && (w ?? 0) > 0) Chip(key: Key('app_per_fill_$i'), label: Text(sprayPerFillText(q, p?.unit ?? '', w!, fill))),
          ],
          if (rate != null) Chip(label: Text('${fmtQty(rate.$1, rate.$2)}${per100 == null ? '' : '  ·  ${fmtQty(per100.$1, per100.$2)}'}')),
          if (p != null && q != null && q > 0)
            Text(p.price == null ? 'No price yet' : fmtRCents(q * p.price!),
                style: TextStyle(fontWeight: FontWeight.w700, color: p.price == null ? NaniniColors.muted : NaniniColors.ink)),
          if (stock != null)
            Text('In the shed: ${fmtQty(stock, p!.unit)}',
                style: TextStyle(color: q != null && q > stock ? NaniniColors.red : NaniniColors.muted, fontWeight: q != null && q > stock ? FontWeight.w700 : null)),
          if (lines.length > 1) IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => setState(() => lines.removeAt(i))),
          // The buyer's guide: its dose, or a red warning when not on it.
          if (p != null && _guide.isNotEmpty)
            if (data.productsById[p.globalGapAs] case final shownAs?)
              Text('GLOBAL GAP spray report: shown as ${shownAs.name}', key: Key('app_guide_$i'), style: const TextStyle(color: NaniniColors.green, fontWeight: FontWeight.w700))
            else if (guideLineFor(p, _guide) case final g?)
              Text('${g.guide}: ${g.dose ?? ''}', key: Key('app_guide_$i'), style: const TextStyle(color: NaniniColors.green, fontWeight: FontWeight.w700))
            else
              Text('Not on the ${_guide.first.guide} -- banned for GLOBAL GAP', key: Key('app_guide_$i'), style: const TextStyle(color: NaniniColors.red, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 14),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            ...children,
          ]),
        ),
      );
}

class _Banner extends StatelessWidget {
  const _Banner({super.key, required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8), border: Border.all(color: color)),
        child: Row(children: [Icon(icon, color: color), const SizedBox(width: 8), Expanded(child: Text(text))]),
      );
}

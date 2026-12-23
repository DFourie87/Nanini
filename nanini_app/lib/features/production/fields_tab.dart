import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../core/formatters.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../../core/widgets/date_pick.dart';
import '../../core/widgets/dialog_error.dart';
import '../../theme/nanini_theme.dart';
import 'application_form.dart';
import 'farm_map.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'spray_reports.dart';

/// A farm's fields, blocks and nethouses: the map, and the one tapped with
/// its crops and applications beside it.
class FieldsTab extends StatefulWidget {
  const FieldsTab({super.key, required this.data, required this.farmId, this.mapTiles = true});
  final ProductionData data;
  final String farmId;
  final bool mapTiles;
  @override
  State<FieldsTab> createState() => _FieldsTabState();
}

class _FieldsTabState extends State<FieldsTab> {
  String? selected;
  ProductionData get data => widget.data;

  @override
  void didUpdateWidget(FieldsTab old) {
    super.didUpdateWidget(old);
    if (old.farmId != widget.farmId) selected = null;
  }

  String _label(ProductionBlock b) {
    final p = currentPlanting(b.id, data.plantings);
    return p == null ? b.name : '${b.name}\n${p.label}';
  }

  Future<void> _addBlock() async {
    final b = await showBlockForm(context, data, farmId: widget.farmId);
    if (b != null && mounted) setState(() => selected = b);
  }

  @override
  Widget build(BuildContext context) {
    final blocks = data.blocksOf(widget.farmId);
    final sel = blocks.where((b) => b.id == selected).firstOrNull;
    final map = FarmMap(
      blocks: blocks,
      labelOf: _label,
      selectedId: sel?.id,
      tiles: widget.mapTiles,
      centre: farmPoint(data.farms.where((f) => f.id == widget.farmId).firstOrNull?.name),
      onSelect: (b) => setState(() => selected = b?.id),
    );
    // inPage: under the map, in the page's own scroll (a phone) -- the
    // panel then doesn't scroll by itself, so a swipe on it scrolls the page.
    Widget side({required bool inPage}) => sel == null
        ? _BlockList(data: data, blocks: blocks, onPick: (b) => setState(() => selected = b.id), onAdd: _addBlock, inPage: inPage)
        : BlockPanel(key: ValueKey(sel.id), data: data, block: sel, onClose: () => setState(() => selected = null), mapTiles: widget.mapTiles, inPage: inPage);
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth >= 900) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: map),
            const SizedBox(width: 12),
            SizedBox(width: 430, child: side(inPage: false)),
          ]),
        );
      }
      return ListView(padding: const EdgeInsets.all(12), children: [
        SizedBox(height: 380, child: map),
        const SizedBox(height: 12),
        side(inPage: true),
      ]);
    });
  }
}

/// Every block of the farm (none tapped yet): tap one to open it.
class _BlockList extends StatelessWidget {
  const _BlockList({required this.data, required this.blocks, required this.onPick, required this.onAdd, this.inPage = false});
  final ProductionData data;
  final List<ProductionBlock> blocks;
  final ValueChanged<ProductionBlock> onPick;
  final VoidCallback onAdd;

  /// In the page's own scroll: doesn't scroll by itself.
  final bool inPage;

  @override
  Widget build(BuildContext context) {
    final total = blocks.fold(0.0, (s, b) => s + (b.area ?? 0));
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Row(children: [
              Expanded(child: Text('Fields, blocks & nethouses', style: Theme.of(context).textTheme.titleMedium)),
              if (total > 0) Text(fmtHa(total), style: const TextStyle(color: NaniniColors.muted)),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Tap one here or on the map.', style: TextStyle(color: NaniniColors.muted)),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              physics: inPage ? const NeverScrollableScrollPhysics() : null,
              children: [
                for (final b in blocks)
                  () {
                    final p = currentPlanting(b.id, data.plantings);
                    return ListTile(
                      key: Key('block_${b.id}'),
                      leading: CircleAvatar(backgroundColor: blockColor(b.kind), radius: 8),
                      title: Text(b.name),
                      subtitle: Text([
                        ProductionBlock.kindLabel(b.kind),
                        if (b.area != null) fmtHa(b.area),
                        if (p != null) '${p.label} -- ${Planting.stageLabel(p.stage).toLowerCase()}' else 'Nothing planted',
                        if (b.boundary.length < 3) 'not drawn yet',
                      ].join(' · ')),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => onPick(b),
                    );
                  }(),
                if (blocks.isEmpty)
                  const Padding(padding: EdgeInsets.all(16), child: Text('No fields yet for this farm.', style: TextStyle(color: NaniniColors.muted))),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(key: const Key('add_block'), onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Add field, block or nethouse')),
          ),
        ],
      ),
    );
  }
}

/// The block tapped: what's planted (planted, harvest started, harvest
/// ended), its sprays and fertilizer, and quick buttons.
class BlockPanel extends StatelessWidget {
  const BlockPanel({super.key, required this.data, required this.block, required this.onClose, this.mapTiles = true, this.inPage = false});
  final ProductionData data;
  final ProductionBlock block;
  final VoidCallback onClose;
  final bool mapTiles;

  /// In the page's own scroll (a phone): doesn't scroll by itself, so a
  /// swipe on it scrolls the page down to its buttons.
  final bool inPage;

  Future<void> _draw(BuildContext context) async {
    final pts = await Navigator.of(context).push<List<LatLng>>(MaterialPageRoute(
      builder: (_) => BlockDrawPage(
        name: block.name,
        kind: block.kind,
        start: block.boundary,
        others: data.blocksOf(block.farmId).where((b) => b.id != block.id).toList(),
        tiles: mapTiles,
        centre: farmPoint(data.farms.where((f) => f.id == block.farmId).firstOrNull?.name),
      ),
    ));
    if (pts == null || !context.mounted) return;
    await trySave(
        context,
        () => data.repo.saveBlock(ProductionBlock(
              id: block.id,
              farmId: block.farmId,
              name: block.name,
              kind: block.kind,
              areaHa: block.areaHa,
              boundary: pts,
              notes: block.notes,
              active: block.active,
            )));
  }

  @override
  Widget build(BuildContext context) {
    final plantings = data.plantingsOf(block.id);
    final apps = data.applicationsOf(block.id);
    final products = data.productsById;
    final today = todayStr();
    // Still in a withholding period: the latest "harvest from" still to come.
    final waits = [for (final a in apps) earliestHarvest(a, products, crop: cropOf(data, a))].whereType<String>().where((d) => d.compareTo(today) > 0).toList()..sort();
    return Card(
      child: ListView(
        shrinkWrap: true,
        physics: inPage ? const NeverScrollableScrollPhysics() : null,
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            CircleAvatar(backgroundColor: blockColor(block.kind), radius: 9),
            const SizedBox(width: 10),
            Expanded(child: Text(block.name, style: Theme.of(context).textTheme.titleLarge)),
            IconButton(tooltip: 'Change', icon: const Icon(Icons.edit_outlined), onPressed: () => showBlockForm(context, data, farmId: block.farmId, existing: block)),
            IconButton(key: const Key('close_block'), tooltip: 'Close', icon: const Icon(Icons.close), onPressed: onClose),
          ]),
          Text(
            [ProductionBlock.kindLabel(block.kind), if (block.area != null) fmtHa(block.area), if (block.areaHa == null && block.area != null) '(from the map)'].join(' · '),
            style: const TextStyle(color: NaniniColors.muted),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              key: const Key('quick_spray'),
              onPressed: () => showApplicationForm(context, data, kind: 'spray', farmId: block.farmId, blockId: block.id),
              icon: const Icon(Icons.water_drop_outlined),
              label: const Text('Spray'),
            ),
            FilledButton.icon(
              key: const Key('quick_fertilizer'),
              onPressed: () => showApplicationForm(context, data, kind: 'fertilizer', farmId: block.farmId, blockId: block.id),
              icon: const Icon(Icons.grass),
              label: const Text('Fertilizer'),
            ),
            OutlinedButton.icon(
              key: const Key('add_planting'),
              onPressed: () => showPlantingForm(context, data, blockId: block.id),
              icon: const Icon(Icons.spa_outlined),
              label: const Text('Plant'),
            ),
            OutlinedButton.icon(
              onPressed: () => _draw(context),
              icon: const Icon(Icons.draw_outlined),
              label: Text(block.boundary.length >= 3 ? 'Redraw on map' : 'Draw on map'),
            ),
          ]),
          if (waits.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: NaniniColors.red.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8), border: Border.all(color: NaniniColors.red)),
              child: Row(children: [
                const Icon(Icons.do_not_disturb_on_outlined, color: NaniniColors.red),
                const SizedBox(width: 8),
                Expanded(child: Text('Withholding period: no harvest before ${fmtDateDisplay(waits.last)}.', style: const TextStyle(fontWeight: FontWeight.w600))),
              ]),
            ),
          ],
          const SizedBox(height: 16),
          Text('Crops', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          if (plantings.isEmpty) const Text('Nothing planted yet -- tap Plant.', style: TextStyle(color: NaniniColors.muted)),
          for (final p in plantings) _PlantingCard(data: data, planting: p),
          const SizedBox(height: 16),
          Text('Sprays & fertilizer', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          if (apps.isEmpty) const Text('None recorded yet.', style: TextStyle(color: NaniniColors.muted)),
          for (final a in apps.take(30)) ApplicationTile(data: data, app: a),
        ],
      ),
    );
  }
}

/// A crop: planted -> harvest started -> harvest ended, with a button for
/// the next step (today, or pick the day).
class _PlantingCard extends StatelessWidget {
  const _PlantingCard({required this.data, required this.planting});
  final ProductionData data;
  final Planting planting;

  Future<void> _set(BuildContext context, String field) async {
    final d = await pickDate(context, initialDate: DateTime.now(), firstDate: DateTime(2015), lastDate: DateTime.now().add(const Duration(days: 365)),
        helpText: switch (field) { 'planted' => 'Planted on', 'start' => 'Harvest started on', _ => 'Last harvested on' });
    if (d == null || !context.mounted) return;
    final s = toDateStr(d);
    final p = planting;
    if (field == 'start' && !await harvestAllowed(context, data, p.blockId, s)) return;
    if (!context.mounted) return;
    if (field == 'end' && !await _confirmEnd(context, data, p, s)) return;
    if (!context.mounted) return;
    final ended = Planting(
              id: p.id,
              blockId: p.blockId,
              crop: p.crop,
              variety: p.variety,
              areaHa: p.areaHa,
              plantedOn: field == 'planted' ? s : p.plantedOn,
              harvestStart: field == 'start' ? s : p.harvestStart,
              harvestEnd: field == 'end' ? s : p.harvestEnd,
              notes: p.notes,
              seedSource: p.seedSource,
              seedBatch: p.seedBatch,
            );
    final ok = await trySave(context, () => data.repo.savePlanting(ended));
    // The last harvest: the spray report ends, a copy is kept.
    if (ok && field == 'end' && context.mounted) await endSprayReports(context, data, ended);
  }

  @override
  Widget build(BuildContext context) {
    final p = planting;
    final days = p.daysIn(DateTime.now());
    final next = switch (p.stage) { 'planned' => ('planted', 'Planted'), 'growing' => ('start', 'Harvest started'), 'harvesting' => ('end', 'Last harvest'), _ => null };
    final colour = switch (p.stage) { 'harvesting' => NaniniColors.amber, 'done' => NaniniColors.muted, 'growing' => NaniniColors.green, _ => NaniniColors.muted };
    Widget step(String label, String? date, bool done) => Expanded(
          child: Column(children: [
            Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, color: done ? colour : NaniniColors.line),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 12, color: NaniniColors.muted)),
            Text(date == null ? '--' : fmtDateDisplay(date), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ]),
        );
    return Card(
      key: Key('planting_${p.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () => showPlantingForm(context, data, blockId: p.blockId, existing: p),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(p.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
              Chip(
                label: Text(Planting.stageLabel(p.stage), style: const TextStyle(color: NaniniColors.paper)),
                backgroundColor: colour,
                visualDensity: VisualDensity.compact,
              ),
            ]),
            if (days != null) Text('$days days${p.harvestEnd == null ? ' in the ground' : ' from planting to the end of the harvest'}', style: const TextStyle(color: NaniniColors.muted)),
            const SizedBox(height: 8),
            Row(children: [
              step('Planted', p.plantedOn, p.plantedOn != null),
              step('Harvest started', p.harvestStart, p.harvestStart != null),
              step('Last harvest', p.harvestEnd, p.harvestEnd != null),
            ]),
            const SizedBox(height: 8),
            Wrap(alignment: WrapAlignment.end, spacing: 10, runSpacing: 8, children: [
              OutlinedButton.icon(
                key: Key('planting_spray_report_${p.id}'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => SprayReportsPage(data: data, farmId: data.block(p.blockId)?.farmId ?? '', plantingId: p.id),
                )),
                icon: const Icon(Icons.description_outlined),
                label: const Text('Spray report'),
              ),
              if (next != null)
                FilledButton.tonalIcon(
                  key: Key('planting_next_${p.id}'),
                  onPressed: () => _set(context, next.$1),
                  icon: const Icon(Icons.event_available),
                  label: Text('${next.$2}…'),
                ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// A spray or fertilizer application in a list: tap to change it.
class ApplicationTile extends StatelessWidget {
  const ApplicationTile({super.key, required this.data, required this.app, this.showBlock = false});
  final ProductionData data;
  final AgroApplication app;
  final bool showBlock;

  @override
  Widget build(BuildContext context) {
    final products = data.productsById;
    final harvest = earliestHarvest(app, products, crop: cropOf(data, app));
    final what = [for (final l in app.products) '${products[l.productId]?.name ?? '?'} ${fmtQty(l.quantity, products[l.productId]?.unit ?? '')}'].join(', ');
    final block = data.block(app.blockId);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: (app.isSpray ? NaniniColors.rust : NaniniColors.green).withValues(alpha: 0.15),
        child: Icon(app.isSpray ? Icons.water_drop_outlined : Icons.grass, color: app.isSpray ? NaniniColors.rust : NaniniColors.green),
      ),
      title: Text('${fmtDateDisplay(app.date)}${showBlock && block != null ? ' · ${block.name}' : ''}${(app.target ?? '').isEmpty ? '' : ' · ${app.target}'}'),
      subtitle: Text([
        what.isEmpty ? 'No products' : what,
        if ((app.operatorName ?? '').isNotEmpty) 'by ${app.operatorName}',
        if (harvest != null) 'harvest from ${fmtDateDisplay(harvest)}',
      ].join(' · ')),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (applicationCost(app, products) case final c when c.total > 0 || c.unpriced.isEmpty)
          Text('${fmtRCents(c.total)}${c.unpriced.isEmpty ? '' : '+'}', style: const TextStyle(fontWeight: FontWeight.w700)),
        const Icon(Icons.chevron_right),
      ]),
      onTap: () => showApplicationForm(context, data, kind: app.kind, farmId: app.farmId, existing: app),
    );
  }
}

/// Add or change a field, block or nethouse. Returns its id when saved.
Future<String?> showBlockForm(BuildContext context, ProductionData data, {required String farmId, ProductionBlock? existing}) => showDialog<String>(
      context: context,
      builder: (_) => _BlockForm(data: data, farmId: farmId, existing: existing),
    );

class _BlockForm extends StatefulWidget {
  const _BlockForm({required this.data, required this.farmId, this.existing});
  final ProductionData data;
  final String farmId;
  final ProductionBlock? existing;
  @override
  State<_BlockForm> createState() => _BlockFormState();
}

class _BlockFormState extends State<_BlockForm> {
  late final name = TextEditingController(text: widget.existing?.name ?? '');
  late final area = TextEditingController(text: widget.existing?.areaHa?.toString() ?? '');
  late final notes = TextEditingController(text: widget.existing?.notes ?? '');
  late String kind = widget.existing?.kind ?? 'field';

  @override
  Widget build(BuildContext context) {
    final e = widget.existing;
    final mapArea = e != null && e.boundary.length >= 3 ? polygonAreaHa(e.boundary) : null;
    return AlertDialog(
      title: Text(e == null ? 'New field, block or nethouse' : 'Change ${e.name}'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
            segments: [for (final k in ProductionBlock.kinds) ButtonSegment(value: k, label: Text(ProductionBlock.kindLabel(k)))],
            selected: {kind},
            onSelectionChanged: (s) => setState(() => kind = s.first),
          ),
          const SizedBox(height: 12),
          TextField(key: const Key('block_name'), controller: name, autofocus: e == null, decoration: const InputDecoration(labelText: 'Name (e.g. Land 3, Block A, Nethouse 2)')),
          const SizedBox(height: 12),
          TextField(
            controller: area,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Area (ha)',
              helperText: mapArea == null ? 'Or leave it empty and draw it on the map: the area is worked out.' : 'From the map: ${fmtHa(mapArea)} (leave empty to use it)',
            ),
          ),
          const SizedBox(height: 12),
          TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes (e.g. irrigation, soil)')),
        ]),
      ),
      actions: [
        if (e != null)
          TextButton(
            onPressed: () async {
              if (!await confirmDialog(context, message: 'Remove ${e.name} with its crops, sprays and fertilizer records?', confirmLabel: 'Remove', danger: true)) return;
              if (!context.mounted) return;
              if (await trySave(context, () => widget.data.repo.deleteBlock(e.id)) && context.mounted) Navigator.pop(context);
            },
            child: const Text('Remove', style: TextStyle(color: NaniniColors.red)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('block_save'),
          onPressed: () async {
            if (name.text.trim().isEmpty) {
              await showProblem(context, 'Give it a name.');
              return;
            }
            String? id;
            final ok = await trySave(
                context,
                () async => id = await widget.data.repo.saveBlock(ProductionBlock(
                      id: e?.id ?? '',
                      farmId: widget.farmId,
                      name: name.text.trim(),
                      kind: kind,
                      areaHa: parseNum(area.text),
                      boundary: e?.boundary ?? const [],
                      notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
                    )));
            if (ok && context.mounted) Navigator.pop(context, id);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Add or change a crop in a block.
Future<void> showPlantingForm(BuildContext context, ProductionData data, {required String blockId, Planting? existing}) => showDialog<void>(
      context: context,
      builder: (_) => _PlantingForm(data: data, blockId: blockId, existing: existing),
    );

class _PlantingForm extends StatefulWidget {
  const _PlantingForm({required this.data, required this.blockId, this.existing});
  final ProductionData data;
  final String blockId;
  final Planting? existing;
  @override
  State<_PlantingForm> createState() => _PlantingFormState();
}

class _PlantingFormState extends State<_PlantingForm> {
  late final crop = TextEditingController(text: widget.existing?.crop ?? '');
  late final variety = TextEditingController(text: widget.existing?.variety ?? '');
  late final area = TextEditingController(text: widget.existing?.areaHa?.toString() ?? '');
  late final notes = TextEditingController(text: widget.existing?.notes ?? '');
  late final seedSource = TextEditingController(text: widget.existing?.seedSource ?? '');
  late final seedBatch = TextEditingController(text: widget.existing?.seedBatch ?? '');
  late String? planted = widget.existing?.plantedOn ?? (widget.existing == null ? todayStr() : null);
  late String? start = widget.existing?.harvestStart;
  late String? end = widget.existing?.harvestEnd;

  Widget _date(String label, String? value, ValueChanged<String?> set) => Row(children: [
        Expanded(child: Text(label)),
        OutlinedButton(
          onPressed: () async {
            final d = await pickDate(context, initialDate: parseDateStr(value) ?? DateTime.now(), firstDate: DateTime(2015), lastDate: DateTime.now().add(const Duration(days: 365)), helpText: label);
            if (d != null) setState(() => set(toDateStr(d)));
          },
          child: Text(value == null ? 'Pick the day' : fmtDateDisplay(value)),
        ),
        IconButton(tooltip: 'Clear', icon: const Icon(Icons.clear), onPressed: value == null ? null : () => setState(() => set(null))),
      ]);

  @override
  Widget build(BuildContext context) {
    final e = widget.existing;
    final crops = {for (final p in widget.data.plantings) p.crop}.toList()..sort();
    return AlertDialog(
      title: Text(e == null ? 'Plant' : 'Change ${e.label}'),
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Autocomplete<String>(
            initialValue: TextEditingValue(text: crop.text),
            optionsBuilder: (v) => crops.where((c) => c.toLowerCase().contains(v.text.toLowerCase())),
            onSelected: (c) => crop.text = c,
            fieldViewBuilder: (ctx, c, focus, submit) => TextField(
              key: const Key('planting_crop'),
              controller: c,
              focusNode: focus,
              decoration: const InputDecoration(labelText: 'Crop (e.g. Potatoes)'),
              onChanged: (v) => crop.text = v,
            ),
          ),
          const SizedBox(height: 12),
          TextField(controller: variety, decoration: const InputDecoration(labelText: 'Variety / cultivar')),
          const SizedBox(height: 12),
          TextField(controller: area, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Area planted (ha), if not all of it')),
          const SizedBox(height: 12),
          TextField(controller: seedSource, decoration: const InputDecoration(labelText: 'Seed / plants from (supplier)')),
          const SizedBox(height: 12),
          _date('Planted', planted, (v) => planted = v),
          _date('Harvest started', start, (v) => start = v),
          _date('Last harvest (ends the spray report)', end, (v) => end = v),
          const SizedBox(height: 8),
          TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes')),
        ]),
      ),
      actions: [
        if (e != null)
          TextButton(
            onPressed: () async {
              if (!await confirmDialog(context, message: 'Remove ${e.label}?', confirmLabel: 'Remove', danger: true)) return;
              if (!context.mounted) return;
              if (await trySave(context, () => widget.data.repo.deletePlanting(e.id)) && context.mounted) Navigator.pop(context);
            },
            child: const Text('Remove', style: TextStyle(color: NaniniColors.red)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('planting_save'),
          onPressed: () async {
            if (crop.text.trim().isEmpty) {
              await showProblem(context, 'Type the crop.');
              return;
            }
            if (start != null && start != e?.harvestStart && !await harvestAllowed(context, widget.data, widget.blockId, start!)) return;
            if (!context.mounted) return;
            // The last harvest entered here: the spray report ends too.
            final ending = e != null && e.harvestEnd == null && end != null;
            if (ending && !await _confirmEnd(context, widget.data, e, end!)) return;
            if (!context.mounted) return;
            final saved = Planting(
                      id: e?.id ?? '',
                      blockId: widget.blockId,
                      crop: crop.text.trim(),
                      variety: variety.text.trim().isEmpty ? null : variety.text.trim(),
                      areaHa: parseNum(area.text),
                      plantedOn: planted,
                      harvestStart: start,
                      harvestEnd: end,
                      notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
                      seedSource: seedSource.text.trim().isEmpty ? null : seedSource.text.trim(),
                      seedBatch: seedBatch.text.trim().isEmpty ? null : seedBatch.text.trim(),
                    );
            final ok = await trySave(context, () => widget.data.repo.savePlanting(saved));
            if (ok && ending && context.mounted) await endSprayReports(context, widget.data, saved);
            if (ok && context.mounted) Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// The last harvest of [p] on [day]: no crop left on its block; its spray
/// report ends and a copy is kept. True to go on.
Future<bool> _confirmEnd(BuildContext context, ProductionData data, Planting p, String day) => confirmDialog(
      context,
      title: 'Last harvest ${fmtDateDisplay(day)}',
      message: 'No ${p.label} left on ${data.block(p.blockId)?.name ?? 'the block'}. Its spray report ends on ${fmtDateDisplay(day)} and a copy is kept.',
      confirmLabel: 'End and keep',
    );

/// GLOBALG.A.P.: no harvest inside a withholding period. When [day] is
/// inside one on [blockId], says which spray and asks; true to go on.
Future<bool> harvestAllowed(BuildContext context, ProductionData data, String blockId, String day) async {
  final open = withholdingOn(blockId, day, data.applications, data.productsById, cropOf: (a) => cropOf(data, a));
  if (open.isEmpty) return true;
  final products = data.productsById;
  final (a, from) = open.first;
  final what = [for (final l in a.products) products[l.productId]?.name ?? '?'].join(', ');
  final farm = data.farms.where((f) => f.id == data.block(blockId)?.farmId).firstOrNull?.name;
  return confirmDialog(
    context,
    title: 'Inside the withholding period',
    message: '$what was sprayed on ${fmtDateDisplay(a.date)}: no harvest before ${fmtDateDisplay(from)}.\n\n'
        'Harvesting on ${fmtDateDisplay(day)} breaks the withholding period${isGlobalGapFarm(farm) ? ' (GLOBALG.A.P.)' : ''}. Save it anyway?',
    confirmLabel: 'Save anyway',
    danger: true,
  );
}

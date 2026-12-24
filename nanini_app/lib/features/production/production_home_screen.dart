import 'package:flutter/material.dart';
import '../../core/auth/session.dart';
import '../../core/auth/app_modules.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import '../capture/capture_models.dart';
import '../capture/captured_review_screen.dart';
import '../hours/hours_payslip_preview.dart' show showPdfPreview;
import 'application_form.dart';
import 'chemical_finder.dart';
import 'fields_tab.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'instruction_pdf.dart';
import 'spray_reports.dart';
import 'stock_tab.dart';

/// Production: per farm, the fields / blocks / nethouses on the map with
/// their crops, the spray and fertilizer records (GLOBALG.A.P. v6), and the
/// chemical and fertilizer sheds' stock.
class ProductionHomeScreen extends StatefulWidget {
  const ProductionHomeScreen({super.key, this.data, this.mapTiles = true});

  /// For tests: the data to show (otherwise it is loaded live).
  final ProductionData? data;

  /// For tests: false leaves the map pictures out.
  final bool mapTiles;
  @override
  State<ProductionHomeScreen> createState() => _ProductionHomeScreenState();
}

class _ProductionHomeScreenState extends State<ProductionHomeScreen> {
  late final ProductionData data = widget.data ?? ProductionData();
  String? farmId;
  int tab = 0;

  @override
  void dispose() {
    if (widget.data == null) data.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: data,
      builder: (context, _) {
        final farms = data.farms;
        if (farmId == null || !farms.any((f) => f.id == farmId)) farmId = usersFarm(myDefaultFarm(context), farms, (f) => f.name)?.id ?? farms.firstOrNull?.id;
        final farm = farms.where((f) => f.id == farmId).firstOrNull;
        return Scaffold(
          appBar: NaniniAppBar(
            title: 'Production',
            actions: const [CapturedInboxButton(title: 'Spray & fertilizer', modules: CaptureModule.productionModules)],
          ),
          bottomNavigationBar: BottomNavigationBar(
            currentIndex: tab,
            type: BottomNavigationBarType.fixed,
            onTap: (i) => setState(() => tab = i),
            items: const [
              BottomNavigationBarItem(icon: Icon(Icons.map_outlined), label: 'Fields'),
              BottomNavigationBarItem(icon: Icon(Icons.water_drop_outlined), label: 'Spray'),
              BottomNavigationBarItem(icon: Icon(Icons.grass), label: 'Fertilizer'),
              BottomNavigationBarItem(icon: Icon(Icons.warehouse_outlined), label: 'Stock'),
            ],
          ),
          body: Column(children: [
            if (farms.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<String>(
                    key: const Key('production_farm'),
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
                    segments: [for (final f in farms) ButtonSegment(value: f.id, label: Text(f.name))],
                    selected: {?farmId},
                    onSelectionChanged: (s) => setState(() => farmId = s.first),
                  ),
                ),
              ),
            if (data.error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text('Could not load: ${data.error}', style: const TextStyle(color: NaniniColors.red)),
              ),
            Expanded(
              child: farm == null
                  ? Center(child: data.loaded || farms.isNotEmpty ? const Text('No farms yet.') : const CircularProgressIndicator())
                  : switch (tab) {
                      0 => FieldsTab(key: ValueKey('fields_${farm.id}'), data: data, farmId: farm.id, mapTiles: widget.mapTiles),
                      1 => RegisterTab(key: ValueKey('spray_${farm.id}'), data: data, farmId: farm.id, farmName: farm.name, kind: 'spray'),
                      2 => RegisterTab(key: ValueKey('fert_${farm.id}'), data: data, farmId: farm.id, farmName: farm.name, kind: 'fertilizer'),
                      _ => StockTab(key: ValueKey('stock_${farm.id}'), data: data, farmId: farm.id, farmName: farm.name),
                    },
            ),
          ]),
        );
      },
    );
  }
}

/// A farm's spray or fertilizer applications for a month, newest first,
/// with "New" and the printed record.
class RegisterTab extends StatefulWidget {
  const RegisterTab({super.key, required this.data, required this.farmId, required this.farmName, required this.kind});
  final ProductionData data;
  final String farmId;
  final String farmName;
  final String kind;
  @override
  State<RegisterTab> createState() => _RegisterTabState();
}

class _RegisterTabState extends State<RegisterTab> {
  late DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  bool get spray => widget.kind == 'spray';

  static const _names = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final from = toDateStr(month);
    final to = toDateStr(DateTime(month.year, month.month + 1, 0));
    final apps = data.applications.where((a) => a.kind == widget.kind && a.farmId == widget.farmId && a.date.compareTo(from) >= 0 && a.date.compareTo(to) <= 0).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    final missingHarvest = spray ? apps.where((a) => a.harvestDate == null).length : 0;
    final costs = [for (final a in apps) applicationCost(a, data.productsById)];
    final monthCost = costs.fold<double>(0, (s, c) => s + c.total);
    final unpriced = {for (final c in costs) ...c.unpriced};
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          IconButton(tooltip: 'Month before', onPressed: () => setState(() => month = DateTime(month.year, month.month - 1)), icon: const Icon(Icons.chevron_left)),
          Text('${_names[month.month - 1]} ${month.year}', style: Theme.of(context).textTheme.titleMedium),
          IconButton(tooltip: 'Next month', onPressed: () => setState(() => month = DateTime(month.year, month.month + 1)), icon: const Icon(Icons.chevron_right)),
          FilledButton.icon(
            key: Key('new_${widget.kind}'),
            onPressed: () => showApplicationForm(context, data, kind: widget.kind, farmId: widget.farmId),
            icon: const Icon(Icons.add),
            label: Text(spray ? 'New spray' : 'New fertilizer application'),
          ),
          OutlinedButton.icon(
            key: Key('new_instruction_${widget.kind}'),
            onPressed: () => showInstructionForm(context, data, kind: widget.kind, farmId: widget.farmId),
            icon: const Icon(Icons.assignment_outlined),
            label: const Text('New instruction'),
          ),
          if (!spray)
            OutlinedButton.icon(
              key: const Key('nutrient_report'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => NutrientReportPage(data: data, farmId: widget.farmId, farmName: widget.farmName),
              )),
              icon: const Icon(Icons.science_outlined),
              label: const Text('N, P, K and elements report'),
            ),
          // Each field / block and crop, from planting to the last harvest.
          OutlinedButton.icon(
            key: Key(spray ? 'spray_reports' : 'fertilizer_reports'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SprayReportsPage(data: data, farmId: widget.farmId, fertilizer: !spray))),
            icon: const Icon(Icons.description_outlined),
            label: Text(spray ? 'Spray reports per field and crop' : 'Fertilizer reports per field and crop'),
          ),
          // Pick a crop and the pest or disease on it: the chemicals for it.
          if (spray)
            OutlinedButton.icon(
              key: const Key('chemical_finder'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChemicalFinderPage(data: data, farmId: widget.farmId, farmName: widget.farmName))),
              icon: const Icon(Icons.manage_search),
              label: const Text('Find a chemical'),
            ),
        ]),
        InstructionsCard(data: data, farmId: widget.farmId, farmName: widget.farmName, kind: widget.kind),
        if (apps.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Cost this month: ${fmtRCents(monthCost)} excl. VAT${unpriced.isEmpty ? '' : ' -- no price yet for ${unpriced.join(', ')}'}',
              key: Key('month_cost_${widget.kind}'),
              style: TextStyle(fontWeight: FontWeight.w700, color: unpriced.isEmpty ? NaniniColors.ink : NaniniColors.amber),
            ),
          ),
        if (missingHarvest > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('$missingHarvest ${missingHarvest == 1 ? 'spray has' : 'sprays have'} no actual harvest date yet.', style: const TextStyle(color: NaniniColors.amber, fontWeight: FontWeight.w600)),
          ),
        const SizedBox(height: 8),
        if (apps.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: Text('No ${spray ? 'sprays' : 'fertilizer applications'} on ${widget.farmName} in ${_names[month.month - 1]}.', style: const TextStyle(color: NaniniColors.muted))),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Column(children: [
                for (final (i, a) in apps.indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  ApplicationTile(data: data, app: a, showBlock: true),
                ],
              ]),
            ),
          ),
        if (!spray && apps.isNotEmpty) _NpkTotals(data: data, apps: apps),
      ],
    );
  }
}

/// The instructions not completed yet (open, or done on a phone and
/// waiting for approval): print, change or remove one.
class InstructionsCard extends StatelessWidget {
  const InstructionsCard({super.key, required this.data, required this.farmId, required this.farmName, required this.kind});
  final ProductionData data;
  final String farmId;
  final String farmName;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final list = data.instructions.where((i) => i.kind == kind && i.farmId == farmId && i.status != 'completed').toList()
      ..sort((a, b) => a.plannedOn.compareTo(b.plannedOn));
    if (list.isEmpty) return const SizedBox.shrink();
    final products = data.productsById;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Instructions to do (${list.length})', style: Theme.of(context).textTheme.titleSmall),
          for (final i in list)
            ListTile(
              key: Key('instruction_${i.id}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(i.status == 'submitted' ? Icons.hourglass_top : Icons.assignment_outlined, color: i.status == 'submitted' ? NaniniColors.amber : NaniniColors.rust),
              title: Text('${data.block(i.blockId)?.name ?? '?'} -- to be done ${fmtDateDisplay(i.plannedOn)}'),
              subtitle: Text([
                for (final l in i.products) '${products[l.productId]?.name ?? '?'} ${fmtQty(l.quantity, products[l.productId]?.unit ?? '')}',
                if ((i.operatorName ?? '').isNotEmpty) 'by ${i.operatorName}',
                AgroInstruction.statusLabel(i.status),
              ].join(' · ')),
              onTap: i.status == 'open'
                  ? () => showInstructionForm(context, data, kind: kind, farmId: farmId, existing: i)
                  : () => showProblem(context, 'This one was done on a phone: approve it under Captured -- to approve, then it is on the record and off the stock.', title: 'Waiting for approval'),
              trailing: Wrap(children: [
                IconButton(
                  key: Key('print_instruction_${i.id}'),
                  tooltip: 'Print',
                  icon: const Icon(Icons.print_outlined),
                  onPressed: () => runOnce('production.instruction_pdf', () => showPdfPreview(
                        context,
                        () => buildInstructionPdf(data: data, instruction: i, farmName: farmName),
                        title: '${kind == 'spray' ? 'Spray' : 'Fertilizer'} instruction -- ${data.block(i.blockId)?.name ?? ''}',
                      )),
                ),
                if (i.status == 'open')
                  IconButton(
                    tooltip: 'Remove',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      if (!await confirmDialog(context, message: 'Remove this instruction?', confirmLabel: 'Remove', danger: true)) return;
                      if (context.mounted) await trySave(context, () => data.repo.deleteInstruction(i.id));
                    },
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// The month's N, P and K per block (kg).
class _NpkTotals extends StatelessWidget {
  const _NpkTotals({required this.data, required this.apps});
  final ProductionData data;
  final List<AgroApplication> apps;
  @override
  Widget build(BuildContext context) {
    final products = data.productsById;
    final by = <String, (double, double, double)>{};
    for (final a in apps) {
      final k = nutrientsKg(a, products);
      final t = by[a.blockId] ?? (0, 0, 0);
      by[a.blockId] = (t.$1 + k.n, t.$2 + k.p, t.$3 + k.k);
    }
    String kg(double v) => '${v.toStringAsFixed(v < 10 ? 1 : 0)} kg';
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('N, P and K this month', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          for (final e in by.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('${data.block(e.key)?.name ?? '?'}:  N ${kg(e.value.$1)}   P ${kg(e.value.$2)}   K ${kg(e.value.$3)}'),
            ),
        ]),
      ),
    );
  }
}

/// How much N, P, K and the other elements went on a field / block's crop
/// from planting to the last harvest (to today while it grows), from the
/// fertilizer applications -- and the foliar fertilizers sprayed with the
/// chemicals -- and each product's analysis: kg, and kg per ha of the block.
class NutrientReportPage extends StatefulWidget {
  const NutrientReportPage({super.key, required this.data, required this.farmId, required this.farmName});
  final ProductionData data;
  final String farmId;
  final String farmName;
  @override
  State<NutrientReportPage> createState() => _NutrientReportPageState();
}

class _NutrientReportPageState extends State<NutrientReportPage> {
  String? plantingId;

  static String _kg(double v) => v.toStringAsFixed(v < 10 ? 2 : 1);

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final products = data.productsById;
    final today = todayStr();
    final blocks = {for (final b in data.blocks.where((b) => b.farmId == widget.farmId)) b.id: b};
    // The crops still growing first, then by field / block.
    final crops = data.plantings.where((p) => blocks.containsKey(p.blockId)).toList()
      ..sort((a, b) {
        final open = (a.harvestEnd == null ? 0 : 1).compareTo(b.harvestEnd == null ? 0 : 1);
        if (open != 0) return open;
        final c = blocks[a.blockId]!.name.toLowerCase().compareTo(blocks[b.blockId]!.name.toLowerCase());
        return c != 0 ? c : (b.plantedOn ?? '').compareTo(a.plantedOn ?? '');
      });
    final planting = crops.where((p) => p.id == plantingId).firstOrNull ?? crops.firstOrNull;
    final block = planting == null ? null : blocks[planting.blockId];
    final apps = planting == null ? const <AgroApplication>[] : plantingFeedings(data.applications, products, planting, today);
    final total = elementsKg(apps, products);
    final noAnalysis = {
      for (final a in apps)
        for (final l in a.products)
          if ((products[l.productId]?.allElements ?? const {}).isEmpty) products[l.productId]?.name ?? '?',
    };
    String cropName(Planting p) => '${blocks[p.blockId]!.name} -- ${p.label}';
    Widget head(String t) => Text(t, style: const TextStyle(fontWeight: FontWeight.w700));
    final area = block?.area;
    return Scaffold(
      appBar: NaniniAppBar(title: 'N, P, K and elements -- ${widget.farmName}'),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (crops.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('No crops yet.', style: TextStyle(color: NaniniColors.muted))),
            )
          else ...[
            DropdownButtonFormField<String>(
              key: const Key('nutrient_crop'),
              isExpanded: true,
              initialValue: planting!.id,
              decoration: const InputDecoration(labelText: 'Field / block and crop'),
              items: [for (final p in crops) DropdownMenuItem(value: p.id, child: Text(cropName(p), overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => plantingId = v),
            ),
            const SizedBox(height: 10),
            Text(
              [
                planting.plantedOn == null ? 'Not planted yet' : 'Planted ${fmtDateDisplay(planting.plantedOn)}',
                planting.harvestEnd == null ? 'to today ${fmtDateDisplay(today)} (still growing)' : 'to last harvest ${fmtDateDisplay(planting.harvestEnd)}',
                '${apps.length} ${apps.length == 1 ? 'application' : 'applications'}',
                if ((area ?? 0) > 0) fmtHa(area),
              ].join(' · '),
              key: const Key('nutrient_period'),
              style: const TextStyle(color: NaniniColors.muted),
            ),
            const SizedBox(height: 12),
            if (apps.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Center(child: Text('No fertilizer on ${cropName(planting)} yet.', style: const TextStyle(color: NaniniColors.muted))),
              )
            else ...[
              if (total.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text('The fertilizers used have no analysis yet: add their N, P, K and elements under Stock > Fertilizers.', style: TextStyle(color: NaniniColors.red)),
                )
              else
                Card(
                  child: DataTable(
                    key: const Key('nutrient_table'),
                    columns: [
                      DataColumn(label: head('Element')),
                      DataColumn(label: head('Applied'), numeric: true),
                      DataColumn(label: head('Per ha'), numeric: true),
                    ],
                    rows: [
                      for (final e in total.entries)
                        DataRow(cells: [
                          DataCell(Text(e.key, style: const TextStyle(fontWeight: FontWeight.w600))),
                          DataCell(Text('${_kg(e.value)} kg')),
                          DataCell(Text((area ?? 0) > 0 ? '${_kg(e.value / area!)} kg/ha' : '-', style: const TextStyle(color: NaniniColors.muted))),
                        ]),
                    ],
                  ),
                ),
              if (noAnalysis.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text('Not counted (no analysis yet): ${noAnalysis.join(', ')} -- add it under Stock > Fertilizers.', style: const TextStyle(color: NaniniColors.amber, fontWeight: FontWeight.w600)),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

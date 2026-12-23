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
import 'fields_tab.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'instruction_pdf.dart';
import 'production_pdf.dart';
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
                builder: (_) => NutrientReportPage(data: data, farmId: widget.farmId, farmName: widget.farmName, from: from, to: to),
              )),
              icon: const Icon(Icons.science_outlined),
              label: const Text('N, P, K and elements report'),
            ),
          OutlinedButton.icon(
            key: Key('print_${widget.kind}'),
            onPressed: () => runOnce('production.register_pdf', () async {
              final period = await pickPrintPeriod(context);
              if (period == null || !context.mounted) return;
              await showPdfPreview(
                context,
                () => spray
                    ? buildSprayRegister(data: data, farmId: widget.farmId, farmName: widget.farmName, from: period.$1, to: period.$2)
                    : buildFertilizerRegister(data: data, farmId: widget.farmId, farmName: widget.farmName, from: period.$1, to: period.$2),
                landscape: true,
                title: '${spray ? 'Chemical spraying record' : 'Fertilizer application record'} -- ${widget.farmName}',
              );
            }),
            icon: const Icon(Icons.print_outlined),
            label: Text(spray ? 'Print spraying record' : 'Print fertilizer record'),
          ),
          // Each field / block and crop, from planting to the last harvest.
          if (spray)
            OutlinedButton.icon(
              key: const Key('spray_reports'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SprayReportsPage(data: data, farmId: widget.farmId))),
              icon: const Icon(Icons.description_outlined),
              label: const Text('Spray reports per field and crop'),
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

/// How much N, P, K and the other elements went on each field / block in
/// a period (from the fertilizer applications and each product's
/// analysis): kg, and kg per ha of the block.
class NutrientReportPage extends StatefulWidget {
  const NutrientReportPage({super.key, required this.data, required this.farmId, required this.farmName, required this.from, required this.to});
  final ProductionData data;
  final String farmId;
  final String farmName;
  final String from;
  final String to;
  @override
  State<NutrientReportPage> createState() => _NutrientReportPageState();
}

class _NutrientReportPageState extends State<NutrientReportPage> {
  late String from = widget.from;
  late String to = widget.to;

  static String _kg(double v) => v.toStringAsFixed(v < 10 ? 2 : 1);

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final products = data.productsById;
    // The fertilizer applications, and the foliar fertilizers sprayed with the chemicals.
    final apps = feedingApplications(data.applications.where((a) => a.farmId == widget.farmId && a.date.compareTo(from) >= 0 && a.date.compareTo(to) <= 0), products);
    final byBlock = <String, List<AgroApplication>>{};
    for (final a in apps) {
      (byBlock[a.blockId] ??= []).add(a);
    }
    final rows = [
      for (final e in byBlock.entries) (data.block(e.key), e.value, elementsKg(e.value, products)),
    ]..sort((a, b) => (a.$1?.name ?? '').toLowerCase().compareTo((b.$1?.name ?? '').toLowerCase()));
    final total = elementsKg(apps, products);
    final elements = total.keys.toList();
    final noAnalysis = {
      for (final a in apps)
        for (final l in a.products)
          if ((products[l.productId]?.allElements ?? const {}).isEmpty) products[l.productId]?.name ?? '?',
    };
    Widget head(String t) => Text(t, style: const TextStyle(fontWeight: FontWeight.w700));
    Widget amount(double? kg, double? area) => kg == null
        ? const Text('-', style: TextStyle(color: NaniniColors.muted))
        : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${_kg(kg)} kg', style: const TextStyle(fontWeight: FontWeight.w600)),
            if ((area ?? 0) > 0) Text('${_kg(kg / area!)} kg/ha', style: const TextStyle(color: NaniniColors.muted, fontSize: 12)),
          ]);
    return Scaffold(
      appBar: NaniniAppBar(title: 'N, P, K and elements -- ${widget.farmName}'),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${fmtDateDisplay(from)} to ${fmtDateDisplay(to)}', style: Theme.of(context).textTheme.titleMedium),
            OutlinedButton.icon(
              key: const Key('nutrient_period'),
              onPressed: () async {
                final p = await pickPrintPeriod(context,
                    helpText: 'Period for the report', initial: DateTimeRange(start: parseDateStr(from) ?? DateTime.now(), end: parseDateStr(to) ?? DateTime.now()));
                if (p != null) {
                  setState(() {
                    from = p.$1;
                    to = p.$2;
                  });
                }
              },
              icon: const Icon(Icons.date_range),
              label: const Text('Change period'),
            ),
          ]),
          const SizedBox(height: 12),
          if (apps.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text('No fertilizer applications on ${widget.farmName} in this period.', style: const TextStyle(color: NaniniColors.muted))),
            )
          else ...[
            if (elements.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('The fertilizers used have no analysis yet: add their N, P, K and elements under Stock > Fertilizers.', style: TextStyle(color: NaniniColors.red)),
              ),
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  key: const Key('nutrient_table'),
                  dataRowMinHeight: 52,
                  dataRowMaxHeight: 60,
                  columns: [
                    DataColumn(label: head('Field / block')),
                    DataColumn(label: head('Area'), numeric: true),
                    DataColumn(label: head('Applications'), numeric: true),
                    for (final e in elements) DataColumn(label: head(e), numeric: true),
                  ],
                  rows: [
                    for (final (b, list, kg) in rows)
                      DataRow(cells: [
                        DataCell(Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(b?.name ?? '?', style: const TextStyle(fontWeight: FontWeight.w600)),
                          Text(
                            {for (final a in list) data.planting(a.plantingId)?.label ?? 'No crop'}.join(', '),
                            style: const TextStyle(color: NaniniColors.muted, fontSize: 12),
                          ),
                        ])),
                        DataCell(Text(fmtHa(b?.area))),
                        DataCell(Text('${list.length}')),
                        for (final e in elements) DataCell(amount(kg[e], b?.area)),
                      ]),
                    DataRow(color: WidgetStatePropertyAll(NaniniColors.line.withValues(alpha: 0.4)), cells: [
                      DataCell(head('Total')),
                      DataCell(Text(fmtHa(rows.fold<double>(0, (s, r) => s + (r.$1?.area ?? 0))))),
                      DataCell(Text('${apps.length}')),
                      for (final e in elements) DataCell(amount(total[e], null)),
                    ]),
                  ],
                ),
              ),
            ),
            if (noAnalysis.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text('Not counted (no analysis yet): ${noAnalysis.join(', ')} -- add it under Stock > Fertilizers.', style: const TextStyle(color: NaniniColors.amber, fontWeight: FontWeight.w600)),
              ),
          ],
        ],
      ),
    );
  }
}

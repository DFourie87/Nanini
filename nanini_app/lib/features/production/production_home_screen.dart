import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import '../capture/capture_models.dart';
import '../capture/captured_review_screen.dart';
import '../hours/hours_payslip_preview.dart' show showPdfPreview;
import 'application_form.dart';
import 'fields_tab.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'production_pdf.dart';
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
        if (farmId == null || !farms.any((f) => f.id == farmId)) farmId = farms.firstOrNull?.id;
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
        ]),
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

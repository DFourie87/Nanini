import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import '../hours/hours_payslip_preview.dart' show showPdfPreview;
import '../hours/pdf_view_page.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'production_pdf.dart';

/// The farm's name for [farmId] (Doornbult has the GLOBAL GAP report too).
String farmNameOf(ProductionData data, String? farmId) => data.farms.where((f) => f.id == farmId).firstOrNull?.name ?? '';

/// The spray reports crop [p] has: 'actual' (every spray), and on
/// Doornbult with a buyer's guide for the crop also 'globalgap'.
List<String> sprayReportKinds(ProductionData data, Planting p) =>
    ['actual', if (hasGlobalGapSprayReport(data, farmNameOf(data, data.block(p.blockId)?.farmId), p)) 'globalgap'];

/// Every report crop [p] has: its spray reports and the fertilizer one.
List<String> cropReportKinds(ProductionData data, Planting p) => [...sprayReportKinds(data, p), 'fertilizer'];

String sprayReportTitle(ProductionData data, Planting p, String kind) => switch (kind) {
      'fertilizer' => 'Fertilizer report',
      'globalgap' => 'GLOBAL GAP spray report',
      _ => isGlobalGapFarm(farmNameOf(data, data.block(p.blockId)?.farmId)) ? 'Actual spray report' : 'Spray report',
    };

/// Crop [p]'s [kind] report as it stands on [today].
Future<pw.Document> buildCropReport(ProductionData data, Planting p, String kind, {String? today}) {
  final farmName = farmNameOf(data, data.block(p.blockId)?.farmId);
  return kind == 'fertilizer'
      ? buildPlantingFertilizerReport(data: data, farmName: farmName, planting: p, today: today)
      : buildPlantingSprayReport(data: data, farmName: farmName, planting: p, globalGap: kind == 'globalgap', today: today);
}

/// The kept copy of crop [p]'s [kind] report (the latest), if any.
SprayReportCopy? keptSprayReport(ProductionData data, Planting p, String kind) =>
    data.sprayReports.where((c) => c.plantingId == p.id && c.kind == kind).lastOrNull;

/// The last harvest of [ended] is in: no crop left on its block, so its
/// spray and fertilizer reports end and a copy of each is kept ([kinds]:
/// only those). False when a copy could not be kept (the harvest date
/// itself is saved).
Future<bool> endSprayReports(BuildContext context, ProductionData data, Planting ended, {List<String>? kinds}) async {
  final block = data.block(ended.blockId);
  final today = todayStr();
  for (final kind in kinds ?? cropReportKinds(data, ended)) {
    final ok = await trySave(context, () async {
      final pdf = await (await buildCropReport(data, ended, kind, today: today)).save();
      final what = switch (kind) { 'fertilizer' => 'fertilizer-report', 'globalgap' => 'globalgap-spray-report', _ => 'spray-report' };
      final name = '$what-${block?.name ?? 'block'}-${ended.label}-${ended.harvestEnd ?? today}'
          .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-')
          .toLowerCase();
      await data.repo.keepSprayReport(
          SprayReportCopy(
            id: '',
            farmId: block?.farmId ?? '',
            blockId: ended.blockId,
            plantingId: ended.id,
            kind: kind,
            blockName: block?.name ?? '',
            crop: ended.label,
            periodFrom: ended.plantedOn,
            periodTo: ended.harvestEnd ?? today,
            path: '',
            fileName: '$name.pdf',
          ),
          pdf);
    });
    if (!ok) return false;
    if (!context.mounted) return true;
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${block?.name ?? 'The block'}: ${ended.label} ended -- its spray and fertilizer reports are kept.')));
  }
  return true;
}

/// Opens crop [p]'s [kind] report: the kept copy once its last harvest is
/// in, else made from the sprays or fertilizers (to today).
Future<void> openSprayReport(BuildContext context, ProductionData data, Planting p, String kind) async {
  final title = '${sprayReportTitle(data, p, kind)} -- ${data.block(p.blockId)?.name ?? ''} ${p.label}';
  final kept = keptSprayReport(data, p, kind);
  if (kept != null) {
    await Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PdfViewPage(title: '$title (kept copy)', pdf: () => data.repo.downloadSprayReport(kept.path), fileName: kept.fileName, landscape: true),
    ));
    return;
  }
  await showPdfPreview(
    context,
    () => buildCropReport(data, p, kind),
    landscape: true,
    title: title,
  );
}

/// Every field / block / nethouse and crop of the farm with its spray
/// reports ([fertilizer]: its fertilizer report), from planting to the last
/// harvest ([plantingId]: that crop only). The ones still growing first.
class SprayReportsPage extends StatelessWidget {
  const SprayReportsPage({super.key, required this.data, required this.farmId, this.plantingId, this.fertilizer = false});
  final ProductionData data;
  final String farmId;
  final String? plantingId;
  final bool fertilizer;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: NaniniAppBar(title: fertilizer ? 'Fertilizer reports' : 'Spray reports'),
        body: ListenableBuilder(
          listenable: data,
          builder: (context, _) {
            final blocks = {for (final b in data.blocks.where((b) => b.farmId == farmId)) b.id: b};
            final crops = data.plantings.where((p) => blocks.containsKey(p.blockId) && (plantingId == null || p.id == plantingId)).toList()
              ..sort((a, b) {
                final open = (a.harvestEnd == null ? 0 : 1).compareTo(b.harvestEnd == null ? 0 : 1);
                if (open != 0) return open;
                final c = (blocks[a.blockId]!.name.toLowerCase()).compareTo(blocks[b.blockId]!.name.toLowerCase());
                return c != 0 ? c : (b.plantedOn ?? '').compareTo(a.plantedOn ?? '');
              });
            if (crops.isEmpty) return const Center(child: Text('No crops yet.', style: TextStyle(color: NaniniColors.muted)));
            return ListView(padding: const EdgeInsets.all(12), children: [
              for (final p in crops) _CropReports(data: data, planting: p, blockName: blocks[p.blockId]!.name, fertilizer: fertilizer),
            ]);
          },
        ),
      );
}

class _CropReports extends StatelessWidget {
  const _CropReports({required this.data, required this.planting, required this.blockName, required this.fertilizer});
  final ProductionData data;
  final Planting planting;
  final String blockName;
  final bool fertilizer;

  @override
  Widget build(BuildContext context) {
    final p = planting;
    final today = todayStr();
    final count = fertilizer ? plantingFeedings(data.applications, data.productsById, p, today).length : plantingSprays(data.applications, p, today).length;
    final kinds = fertilizer ? const ['fertilizer'] : sprayReportKinds(data, p);
    final ended = p.harvestEnd != null;
    final missing = [if (ended) ...kinds.where((k) => keptSprayReport(data, p, k) == null)];
    return Card(
      key: Key('${fertilizer ? 'fertilizer' : 'spray'}_reports_${p.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('$blockName -- ${p.label}', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 2),
          Text(
            [
              p.plantedOn == null ? 'Not planted yet' : 'Planted ${fmtDateDisplay(p.plantedOn)}',
              ended ? 'last harvest ${fmtDateDisplay(p.harvestEnd)} -- ended' : 'still growing',
              fertilizer ? '$count ${count == 1 ? 'application' : 'applications'}' : '$count ${count == 1 ? 'spray' : 'sprays'}',
            ].join(' · '),
            style: const TextStyle(color: NaniniColors.muted),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 10, runSpacing: 8, children: [
            for (final k in kinds)
              OutlinedButton.icon(
                key: Key('spray_report_${k}_${p.id}'),
                onPressed: () => runOnce('production.spray_report', () => openSprayReport(context, data, p, k)),
                icon: Icon(keptSprayReport(data, p, k) == null ? Icons.description_outlined : Icons.inventory_2_outlined),
                label: Text('${sprayReportTitle(data, p, k)}${keptSprayReport(data, p, k) == null ? '' : ' (kept copy)'}'),
              ),
            // Ended, but no copy kept (before this, or it could not be saved).
            if (missing.isNotEmpty)
              FilledButton.icon(
                key: Key('${fertilizer ? 'fertilizer' : 'spray'}_report_keep_${p.id}'),
                onPressed: () => runOnce('production.spray_report_keep', () async {
                  await endSprayReports(context, data, p, kinds: missing);
                }),
                icon: const Icon(Icons.save_outlined),
                label: const Text('Keep a copy'),
              ),
          ]),
        ]),
      ),
    );
  }
}

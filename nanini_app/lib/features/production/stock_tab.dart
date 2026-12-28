import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../../core/widgets/date_pick.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../core/widgets/toast.dart';
import '../../core/run_once.dart';
import '../hours/hours_payslip_preview.dart' show showPdfPreview;
import '../hours/pdf_view_page.dart';
import '../suppliers/suppliers_photo.dart' show photosToPdf;
import '../../theme/nanini_theme.dart';
import 'label_uses.dart';
import 'orders.dart';
import 'production_data.dart';
import 'production_models.dart';
import 'production_pdf.dart';
import 'recommendation.dart';

/// A farm's chemical shed and fertilizer shed: each product's stock (what
/// came in, less what the applications used and what was thrown away), and
/// the stock counts against it.
class StockTab extends StatefulWidget {
  const StockTab({super.key, required this.data, required this.farmId, required this.farmName});
  final ProductionData data;
  final String farmId;
  final String farmName;
  @override
  State<StockTab> createState() => _StockTabState();
}

class _StockTabState extends State<StockTab> {
  var kind = 'chemical';
  ProductionData get data => widget.data;

  void _openCard(AgroProduct p) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => StockCardPage(data: data, farmId: widget.farmId, productId: p.id),
      ));

  @override
  Widget build(BuildContext context) {
    final rows = shedStock(widget.farmId, kind, data.products, data.moves, data.applications);
    final shed = kind == 'chemical' ? 'Chemical shed' : 'Fertilizer shed';
    final short = rows.where((r) => r.book < -0.0005).length;
    final off = rows.where((r) => (r.lastCount?.difference ?? 0).abs() > 0.0005).length;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
            segments: const [
              ButtonSegment(value: 'chemical', label: Text('Chemical shed'), icon: Icon(Icons.science_outlined)),
              ButtonSegment(value: 'fertilizer', label: Text('Fertilizer shed'), icon: Icon(Icons.grass)),
            ],
            selected: {kind},
            onSelectionChanged: (s) => setState(() => kind = s.first),
          ),
          FilledButton.icon(
            key: const Key('stock_receive'),
            onPressed: () => showMoveForm(context, data, farmId: widget.farmId, kind: 'received', productKind: kind),
            icon: const Icon(Icons.move_to_inbox_outlined),
            label: const Text('Received'),
          ),
          FilledButton.icon(
            key: const Key('stock_count'),
            onPressed: () => showMoveForm(context, data, farmId: widget.farmId, kind: 'count', productKind: kind),
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Stock count'),
          ),
          OutlinedButton.icon(
            onPressed: () => showMoveForm(context, data, farmId: widget.farmId, kind: 'disposed', productKind: kind),
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('Thrown away / returned'),
          ),
          OutlinedButton.icon(
            key: const Key('stock_products'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductsPage(data: data, kind: kind, farmName: widget.farmName, farmId: widget.farmId))),
            icon: const Icon(Icons.inventory_2_outlined),
            label: Text(kind == 'chemical' ? 'Chemical list' : 'Fertilizers'),
          ),
          OutlinedButton.icon(
            key: const Key('stock_orders'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrdersPage(data: data, farmId: widget.farmId))),
            icon: const Icon(Icons.request_quote_outlined),
            label: const Text('Quotations & orders'),
          ),
          OutlinedButton.icon(
            onPressed: () => runOnce('production.stock_pdf', () async {
              final period = await pickPrintPeriod(context);
              if (period == null || !context.mounted) return;
              await showPdfPreview(
                context,
                () => buildStockSheet(data: data, farmId: widget.farmId, farmName: widget.farmName, kind: kind, from: period.$1, to: period.$2),
                landscape: true,
                title: '$shed -- ${widget.farmName}',
              );
            }),
            icon: const Icon(Icons.print_outlined),
            label: const Text('Stock sheet'),
          ),
        ]),
        const SizedBox(height: 12),
        if (short > 0 || off > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: NaniniColors.red.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8), border: Border.all(color: NaniniColors.red)),
              child: Text([
                if (short > 0) '$short product${short == 1 ? '' : 's'}: more used than came in -- a delivery not captured, or an application with the wrong amount.',
                if (off > 0) '$off product${off == 1 ? '' : 's'}: the last stock count differs from the book stock.',
              ].join('\n')),
            ),
          ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('No ${kind == 'chemical' ? 'chemicals' : 'fertilizers'} yet: add them under ${kind == 'chemical' ? 'Chemical list' : 'Fertilizers'}, then capture what was received.',
                style: const TextStyle(color: NaniniColors.muted)),
          ),
        // The chemical shed by type: fungicides, insecticides, herbicides,
        // foliar fertilizers, other, then those without a type yet.
        for (final (type, title, group) in kind == 'chemical'
            ? [
                for (final t in [...kChemTypes.keys, null])
                  (t, t == null ? 'Type not set' : kChemTypes[t]!, rows.where((r) => r.product.shedGroup == t).toList()),
              ]
            : [(null, '', rows)])
          if (group.isNotEmpty) ...[
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: Text('$title (${group.length})', key: Key('shed_group_${type ?? 'none'}'), style: Theme.of(context).textTheme.titleMedium),
              ),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final r in group)
                SizedBox(
                  width: 300,
                  child: _StockCardTile(
                    row: r,
                    // A chemical: its label (the stock card from there or the
                    // tile's button); a fertilizer: its stock card.
                    onTap: r.product.isChemical ? () => openChemicalLabel(context, data, widget.farmId, r.product) : () => _openCard(r.product),
                    onStockCard: r.product.isChemical ? () => _openCard(r.product) : null,
                    onRates: labelUsesFor(r.product, data.products, data.labelUses).isEmpty
                        ? null
                        : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => LabelUsesPage(data: data, product: r.product))),
                  ),
                ),
            ]),
            const SizedBox(height: 12),
          ],
      ],
    );
  }
}

class _StockCardTile extends StatelessWidget {
  const _StockCardTile({required this.row, required this.onTap, this.onStockCard, this.onRates});
  final ShedStock row;
  final VoidCallback onTap;

  /// Opens what the label registers it for (when there is something).
  final VoidCallback? onRates;

  /// Opens the stock card when a tap on the tile opens something else.
  final VoidCallback? onStockCard;
  @override
  Widget build(BuildContext context) {
    final p = row.product;
    final diff = row.lastCount?.difference;
    final negative = row.book < -0.0005;
    // How much of what came in since the last count is left.
    final start = (row.lastCount?.counted ?? 0) + row.received;
    final left = start <= 0 ? 0.0 : (row.book / start).clamp(0.0, 1.0);
    return Card(
      key: Key('stock_${p.id}'),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(row.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16), maxLines: 1, overflow: TextOverflow.ellipsis),
            if ((p.activeIngredient ?? p.nutrients ?? '').isNotEmpty)
              Text(p.activeIngredient ?? p.nutrients!, style: const TextStyle(color: NaniniColors.muted, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            // A fertilizer in bags: the total and how it is made up, "500 kg (10 x 50 kg)".
            Wrap(crossAxisAlignment: WrapCrossAlignment.end, spacing: 6, children: [
              Text(fmtQty(row.book, p.unit), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: negative ? NaniniColors.red : NaniniColors.ink)),
              if (p.bagKg != null && fmtBags(row.book, p.bagKg!) != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('(${fmtBags(row.book, p.bagKg!)})', key: Key('stock_bags_${p.id}'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: left,
                minHeight: 8,
                backgroundColor: NaniniColors.disabledBg,
                color: left < 0.2 ? NaniniColors.amber : NaniniColors.green,
              ),
            ),
            const SizedBox(height: 6),
            Text('In ${fmtQty(row.received, p.unit)} · used ${fmtQty(row.used, p.unit)}${row.lastCount == null ? '' : ' since the count'}',
                style: const TextStyle(fontSize: 12, color: NaniniColors.muted)),
            const SizedBox(height: 4),
            if (row.lastCount == null)
              const Text('Not counted yet', style: TextStyle(fontSize: 12, color: NaniniColors.amber, fontWeight: FontWeight.w600))
            else
              Text(
                'Counted ${fmtDateDisplay(row.lastCount!.date)}: ${(diff ?? 0).abs() < 0.0005 ? 'as the book' : '${diff! > 0 ? '+' : ''}${fmtQty(diff, p.unit)} against the book'}',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: (diff ?? 0).abs() < 0.0005 ? NaniniColors.green : NaniniColors.red),
              ),
            if (onStockCard != null)
              Row(children: [
                Icon(p.hasLabel ? Icons.description_outlined : Icons.report_gmailerrorred_outlined, size: 16, color: p.hasLabel ? NaniniColors.green : NaniniColors.amber),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(p.hasLabel ? 'Click for the label' : 'No label yet',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.hasLabel ? NaniniColors.green : NaniniColors.amber)),
                ),
                TextButton(key: Key('stock_card_${p.id}'), onPressed: onStockCard, child: const Text('Stock card')),
              ]),
            if (onRates != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(key: Key('stock_rates_${p.id}'), onPressed: onRates, child: const Text('Label rates')),
              ),
          ]),
        ),
      ),
    );
  }
}

/// A product's stock card in a farm's shed: every movement, the book stock
/// after it, and each count's difference.
class StockCardPage extends StatelessWidget {
  const StockCardPage({super.key, required this.data, required this.farmId, required this.productId});
  final ProductionData data;
  final String farmId;
  final String productId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: data,
      builder: (context, _) {
        final p = data.productsById[productId];
        if (p == null) return const Scaffold(body: Center(child: Text('Not found')));
        // A chemical's pack sizes are one product in the shed.
        final card = stockCard(farmId, productId, data.moves, data.applications, blockNames: data.blockNames, ids: packIds(p, data.products)).reversed.toList();
        return Scaffold(
          appBar: NaniniAppBar(title: p.isChemical ? shedName(p.name) : p.name),
          body: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Wrap(spacing: 10, runSpacing: 10, children: [
                for (final (k, label, icon) in [
                  ('received', 'Received', Icons.move_to_inbox_outlined),
                  ('count', 'Stock count', Icons.fact_check_outlined),
                  ('disposed', 'Thrown away / returned', Icons.delete_sweep_outlined),
                ])
                  OutlinedButton.icon(
                    onPressed: () => showMoveForm(context, data, farmId: farmId, kind: k, productKind: p.kind, productId: p.id),
                    icon: Icon(icon),
                    label: Text(label),
                  ),
              ]),
              const SizedBox(height: 12),
              Card(
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Date')),
                    DataColumn(label: Text('What')),
                    DataColumn(label: Text('In / out'), numeric: true),
                    DataColumn(label: Text('Book stock'), numeric: true),
                    DataColumn(label: Text('Difference'), numeric: true),
                  ],
                  rows: [
                    for (final l in card)
                      DataRow(
                        onSelectChanged: l.move == null ? null : (_) => showMoveForm(context, data, farmId: farmId, kind: l.move!.kind, productKind: p.kind, existing: l.move),
                        cells: [
                          DataCell(Text(fmtDateDisplay(l.date))),
                          DataCell(Text([
                            l.what,
                            if ((l.move?.invoiceNo ?? '').isNotEmpty) 'inv. ${l.move!.invoiceNo}',
                            if ((l.move?.doneBy ?? '').isNotEmpty) 'by ${l.move!.doneBy}',
                          ].join(' · '))),
                          DataCell(Text(l.counted != null ? 'counted ${fmtQty(l.counted, p.unit)}' : '${l.change > 0 ? '+' : ''}${fmtQty(l.change, p.unit)}')),
                          DataCell(Text(fmtQty(l.balance, p.unit), style: TextStyle(color: l.balance < 0 ? NaniniColors.red : null))),
                          DataCell(l.difference == null
                              ? const Text('')
                              : Text('${l.difference! > 0 ? '+' : ''}${fmtQty(l.difference, p.unit)}',
                                  style: TextStyle(color: l.difference!.abs() < 0.0005 ? NaniniColors.green : NaniniColors.red, fontWeight: FontWeight.w700))),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Stock received, thrown away / returned, or counted, in a farm's shed.
Future<void> showMoveForm(BuildContext context, ProductionData data,
        {required String farmId, required String kind, required String productKind, String? productId, StockMove? existing}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _MoveForm(data: data, farmId: farmId, kind: existing?.kind ?? kind, productKind: productKind, productId: existing?.productId ?? productId, existing: existing),
    );

class _MoveForm extends StatefulWidget {
  const _MoveForm({required this.data, required this.farmId, required this.kind, required this.productKind, this.productId, this.existing});
  final ProductionData data;
  final String farmId;
  final String kind;
  final String productKind;
  final String? productId;
  final StockMove? existing;
  @override
  State<_MoveForm> createState() => _MoveFormState();
}

class _MoveFormState extends State<_MoveForm> {
  // A chemical's pack sizes are one product in the shed: the one standing for them.
  late String? productId = widget.data.productsById[widget.productId] == null
      ? widget.productId
      : shedProduct(widget.data.productsById[widget.productId]!, widget.data.products).id;
  late String date = widget.existing?.date ?? todayStr();
  late final qty = TextEditingController(text: widget.existing == null ? '' : _n(widget.existing!.quantity));
  late final supplier = TextEditingController(text: widget.existing?.supplier ?? '');
  late final invoice = TextEditingController(text: widget.existing?.invoiceNo ?? '');
  late final batch = TextEditingController(text: widget.existing?.batchNo ?? '');
  late final doneBy = TextEditingController(text: widget.existing?.doneBy ?? '');
  late final notes = TextEditingController(text: widget.existing?.notes ?? '');
  late String? expiry = widget.existing?.expiryDate;
  late String? ordered = widget.existing?.orderDate;

  static String _n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  @override
  Widget build(BuildContext context) {
    final all = widget.data.products;
    final products = <AgroProduct>[];
    final seen = <String>{};
    for (final x in all.where((x) => x.kind == widget.productKind && x.inShed && (x.active || x.id == productId))) {
      final r = shedProduct(x, all);
      if (seen.add(r.id)) products.add(r);
    }
    final p = widget.data.productsById[productId];
    final title = switch (widget.kind) { 'received' => 'Stock received', 'count' => 'Stock count', _ => 'Thrown away / returned' };
    final book = p == null
        ? null
        : stockCard(widget.farmId, p.id, widget.data.moves.where((m) => m.id != widget.existing?.id).toList(), widget.data.applications, ids: packIds(p, all))
            .where((l) => l.date.compareTo(date) <= 0)
            .lastOrNull
            ?.balance;
    final counted = parseNum(qty.text);
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              key: const Key('move_product'),
              initialValue: productId,
              decoration: const InputDecoration(labelText: 'Product'),
              items: [for (final x in products) DropdownMenuItem(value: x.id, child: Text(x.isChemical ? shedName(x.name) : x.name))],
              onChanged: (v) => setState(() => productId = v),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('move_qty'),
              controller: qty,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: '${widget.kind == 'count' ? 'On the shelf' : 'Quantity'} (${p?.unit ?? 'L / kg'})'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.event),
              label: Text(fmtDateDisplay(date)),
              onPressed: () async {
                final d = await pickDate(context, initialDate: parseDateStr(date) ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)));
                if (d != null) setState(() => date = toDateStr(d));
              },
            ),
            if (widget.kind == 'count' && book != null && p != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Book stock on ${fmtDateDisplay(date)}: ${fmtQty(book, p.unit)}${counted == null ? '' : ' -- difference ${counted - book > 0 ? '+' : ''}${fmtQty(counted - book, p.unit)}'}',
                  style: TextStyle(color: counted == null || (counted - book).abs() < 0.0005 ? NaniniColors.muted : NaniniColors.red, fontWeight: FontWeight.w600),
                ),
              ),
            if (widget.kind == 'received') ...[
              const SizedBox(height: 12),
              TextField(controller: supplier, decoration: const InputDecoration(labelText: 'Supplier')),
              const SizedBox(height: 12),
              TextField(controller: invoice, decoration: const InputDecoration(labelText: 'Invoice / delivery note no.')),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.event),
                onPressed: () async {
                  final d = await pickDate(context, initialDate: parseDateStr(ordered ?? date) ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 1)), helpText: 'Order date');
                  if (d != null) setState(() => ordered = toDateStr(d));
                },
                label: Text(ordered == null ? 'Order date' : 'Ordered ${fmtDateDisplay(ordered)}'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.event),
                onPressed: () async {
                  final d = await pickDate(context, initialDate: parseDateStr(expiry) ?? DateTime.now().add(const Duration(days: 365)), firstDate: DateTime(2020), lastDate: DateTime(2040), helpText: 'Expiry date');
                  if (d != null) setState(() => expiry = toDateStr(d));
                },
                label: Text(expiry == null ? 'Expiry date' : 'Expires ${fmtDateDisplay(expiry)}'),
              ),
            ],
            const SizedBox(height: 12),
            TextField(controller: doneBy, decoration: InputDecoration(labelText: widget.kind == 'count' ? 'Counted by' : 'Who')),
            const SizedBox(height: 12),
            TextField(controller: notes, decoration: InputDecoration(labelText: widget.kind == 'disposed' ? 'Why (expired, returned to supplier, spilled...)' : 'Notes')),
          ]),
        ),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            onPressed: () async {
              if (!await confirmDialog(context, message: 'Remove this ${title.toLowerCase()}?', confirmLabel: 'Remove', danger: true)) return;
              if (!context.mounted) return;
              if (await trySave(context, () => widget.data.repo.deleteMove(widget.existing!.id)) && context.mounted) Navigator.pop(context);
            },
            child: const Text('Remove', style: TextStyle(color: NaniniColors.red)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('move_save'),
          onPressed: () async {
            final q = parseNum(qty.text);
            if (productId == null || q == null || q < 0 || (q == 0 && widget.kind != 'count')) {
              await showProblem(context, 'Pick the product and type the quantity.');
              return;
            }
            String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
            final ok = await trySave(
                context,
                () => widget.data.repo.saveMove(StockMove(
                      id: widget.existing?.id ?? '',
                      farmId: widget.farmId,
                      productId: productId!,
                      date: date,
                      kind: widget.kind,
                      quantity: q,
                      supplier: t(supplier),
                      invoiceNo: t(invoice),
                      batchNo: t(batch),
                      expiryDate: expiry,
                      doneBy: t(doneBy),
                      notes: t(notes),
                      orderDate: widget.kind == 'received' ? ordered : null,
                    )));
            if (ok && context.mounted) Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// The chemicals or fertilizers (every farm uses the same list).
/// A chemical's label, full screen; without one yet: upload it.
Future<void> openChemicalLabel(BuildContext context, ProductionData data, String farmId, AgroProduct p) async {
  if (!p.hasLabel) {
    final upload = await confirmDialog(context,
        title: 'No label for ${shedName(p.name)} yet', message: 'Upload its label (a PDF, or a photo of it) to open it from the shed.', confirmLabel: 'Upload label');
    if (upload && context.mounted) await uploadChemicalLabel(context, data, p);
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) => PdfViewPage(
      key: const Key('label_view'),
      title: 'Label -- ${shedName(p.name)}',
      pdf: () => data.repo.downloadLabel(p.labelPath!),
      fileName: p.labelName ?? 'label.pdf',
      bottom: Padding(
        padding: const EdgeInsets.all(8),
        child: Wrap(spacing: 10, alignment: WrapAlignment.center, children: [
          OutlinedButton.icon(
            key: const Key('label_stock_card'),
            onPressed: () => Navigator.of(ctx).pushReplacement(MaterialPageRoute(builder: (_) => StockCardPage(data: data, farmId: farmId, productId: p.id))),
            icon: const Icon(Icons.list_alt_outlined),
            label: const Text('Stock card'),
          ),
          OutlinedButton.icon(
            onPressed: () => runOnce('production.label_replace', () async {
              if (await uploadChemicalLabel(ctx, data, p) && ctx.mounted) Navigator.of(ctx).pop();
            }),
            icon: const Icon(Icons.upload_file),
            label: const Text('Replace label'),
          ),
        ]),
      ),
    ),
  ));
}

/// Picks [p]'s label (a PDF, or a photo made into one) and uploads it;
/// true when uploaded.
Future<bool> uploadChemicalLabel(BuildContext context, ProductionData data, AgroProduct p) async {
  final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'], withData: true);
  final f = picked?.files.firstOrNull;
  if (f == null || !context.mounted) return false;
  if (f.bytes == null) {
    await showProblem(context, 'Could not read that file -- try again.');
    return false;
  }
  if (f.size > 15 * 1024 * 1024) {
    await showProblem(context, 'That file is over 15 MB.');
    return false;
  }
  final isPdf = f.name.toLowerCase().endsWith('.pdf');
  final pdf = isPdf ? f.bytes! : await photosToPdf([f.bytes!]);
  final name = isPdf ? f.name : '${f.name.replaceAll(RegExp(r'\.[^.]+$'), '')}.pdf';
  if (!context.mounted) return false;
  final ok = await trySave(context, () => data.repo.uploadLabel(p, pdf, name));
  if (ok && context.mounted) showToast(context, 'Label uploaded for ${p.name}');
  return ok;
}

class ProductsPage extends StatelessWidget {
  const ProductsPage({super.key, required this.data, required this.kind, required this.farmName, this.farmId = '', this.group});
  final ProductionData data;
  final String kind;

  /// The farm whose shed the Recommendation shows.
  final String farmId;

  /// Chemicals: the Chemical list's button tapped -- a type of
  /// [kChemListButtons], or [notSorted]; null: the buttons.
  final String? group;
  static const notSorted = 'none';

  /// The farm the approved list is printed for.
  final String farmName;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: data,
        builder: (context, _) {
          final all = data.products.where((p) => p.kind == kind).toList();
          final buttons = kind == 'chemical' && group == null;
          String? typeOf(AgroProduct p) => kChemListButtons.containsKey(p.shedGroup) ? p.shedGroup : null;
          final list = kind != 'chemical' || group == null
              ? all
              : [for (final p in all) if ((typeOf(p) ?? notSorted) == group) p];
          return Scaffold(
            appBar: NaniniAppBar(
              title: kind != 'chemical'
                  ? 'Fertilizers'
                  : group == null
                      ? 'Chemicals'
                      : 'Chemicals: ${group == notSorted ? 'Not sorted yet' : kChemListButtons[group]!.$2}',
              actions: [
                if (kind == 'chemical')
                  IconButton(
                    tooltip: 'Print the approved chemicals list',
                    icon: const Icon(Icons.print_outlined),
                    onPressed: () => runOnce('production.approved_pdf', () => showPdfPreview(context, () => buildApprovedChemicals(data: data, farmName: farmName), landscape: true, title: 'Approved chemicals -- $farmName')),
                  ),
              ],
            ),
            floatingActionButton: FloatingActionButton.extended(
              key: const Key('product_add'),
              onPressed: () => showProductForm(context, data, kind: kind),
              icon: const Icon(Icons.add),
              label: Text(kind == 'chemical' ? 'Add chemical' : 'Add fertilizer'),
            ),
            body: buttons
                ? _ChemicalButtons(
                    counts: {for (final t in [...kChemListButtons.keys, notSorted]) t: all.where((p) => (typeOf(p) ?? notSorted) == t).length},
                    onRecommend: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecommendationCropPage(data: data, farmId: farmId))),
                    onTap: (t) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductsPage(data: data, kind: kind, farmName: farmName, farmId: farmId, group: t))),
                  )
                : ListView(
              padding: const EdgeInsets.only(bottom: 90),
              children: [
                for (final p in list)
                  ListTile(
                    title: Text(p.name, style: TextStyle(color: p.active ? null : NaniniColors.muted)),
                    subtitle: Text([
                      if ((p.manufacturer ?? '').isNotEmpty) p.manufacturer!,
                      if ((p.activeIngredient ?? '').isNotEmpty) p.activeIngredient!,
                      if ((p.nutrients ?? '').isNotEmpty) p.nutrients!,
                      if (p.allElements.isNotEmpty) [for (final e in p.allElements.entries) '${e.key} ${fmtPct(e.value)}'].join(' '),
                      if (p.organic != null) p.organic! ? 'organic' : 'inorganic',
                      if ((p.registrationNo ?? '').isNotEmpty) 'Reg. ${p.registrationNo}',
                      if ((p.crops ?? '').isNotEmpty) 'for ${p.crops}',
                      if (p.phiByCrop.isNotEmpty) 'PHI ${p.phiByCropText} days' else if (p.phiDays != null) 'PHI ${p.phiDays} days',
                      if (p.reiHours != null) 'REI ${p.reiHours} h',
                      'per ${p.unit}',
                      if (p.price != null) '${fmtRCents(p.price)}/${p.unit}',
                      if (p.isFoliarFeed) 'foliar fertilizer',
                      if (!p.inShed) 'not kept in the shed',
                      if ((p.supplier ?? '').isNotEmpty) 'from ${p.supplier} invoices',
                      if (!p.active) 'not used any more',
                    ].join(' · ')),
                    onTap: () => showProductForm(context, data, kind: kind, existing: p),
                    trailing: labelUsesFor(p, data.products, data.labelUses).isEmpty
                        ? null
                        : IconButton(
                            key: Key('product_rates_${p.id}'),
                            tooltip: 'Label rates',
                            icon: const Icon(Icons.list_alt_outlined),
                            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => LabelUsesPage(data: data, product: p))),
                          ),
                  ),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('None yet.', style: TextStyle(color: NaniniColors.muted))),
              ],
            ),
          );
        },
      );
}

/// The Chemical list: a button per type (Fungicide ... Others), with how
/// many chemicals it has, and Not sorted yet while some have no type.
class _ChemicalButtons extends StatelessWidget {
  const _ChemicalButtons({required this.counts, required this.onRecommend, required this.onTap});
  final Map<String, int> counts;
  final VoidCallback onRecommend;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    Widget button(String key, String emoji, String label) {
      final n = counts[key] ?? 0;
      return SizedBox(
        width: 280,
        height: 76,
        child: OutlinedButton(
          key: Key('chem_group_$key'),
          style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 16)),
          onPressed: () => onTap(key),
          child: Row(children: [
            Text(emoji, style: const TextStyle(fontSize: 26)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                Text('$n ${n == 1 ? 'chemical' : 'chemicals'}', style: const TextStyle(fontSize: 13, color: NaniniColors.muted)),
              ]),
            ),
          ]),
        ),
      );
    }

    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 90), children: [
      // Crop, then target: the chemicals for it and their label rates.
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 574),
        child: FilledButton(
          key: const Key('chem_recommendation'),
          style: FilledButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14)),
          onPressed: onRecommend,
          child: const Row(children: [
            Icon(Icons.manage_search, size: 28),
            SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Recommendation', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                Text('Crop, then target: the chemicals and their label rates', style: TextStyle(fontSize: 13)),
              ]),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 14),
      Wrap(spacing: 14, runSpacing: 14, children: [
        for (final e in kChemListButtons.entries) button(e.key, e.value.$1, e.value.$2),
        if ((counts[ProductsPage.notSorted] ?? 0) > 0) button(ProductsPage.notSorted, '❔', 'Not sorted yet'),
      ]),
    ]);
  }
}

Future<void> showProductForm(BuildContext context, ProductionData data, {required String kind, AgroProduct? existing}) =>
    showDialog<void>(context: context, builder: (_) => _ProductForm(data: data, kind: kind, existing: existing));

class _ProductForm extends StatefulWidget {
  const _ProductForm({required this.data, required this.kind, this.existing});
  final ProductionData data;
  final String kind;
  final AgroProduct? existing;
  @override
  State<_ProductForm> createState() => _ProductFormState();
}

class _ProductFormState extends State<_ProductForm> {
  late final name = TextEditingController(text: widget.existing?.name ?? '');
  late final ingredient = TextEditingController(text: widget.existing?.activeIngredient ?? '');
  late final maker = TextEditingController(text: widget.existing?.manufacturer ?? '');
  late final reg = TextEditingController(text: widget.existing?.registrationNo ?? '');
  late final phi = TextEditingController(text: widget.existing?.phiDays?.toString() ?? '');
  late final phiCrops = TextEditingController(text: widget.existing?.phiByCropText ?? '');
  late final rei = TextEditingController(text: widget.existing?.reiHours?.toString() ?? '');
  late final nutrients = TextEditingController(text: widget.existing?.nutrients ?? '');
  late final notes = TextEditingController(text: widget.existing?.notes ?? '');
  late final crops = TextEditingController(text: widget.existing?.crops ?? '');
  late final nPct = TextEditingController(text: _pct(widget.existing?.nPct));
  late final pPct = TextEditingController(text: _pct(widget.existing?.pPct));
  late final kPct = TextEditingController(text: _pct(widget.existing?.kPct));
  late bool? organic = widget.existing?.organic;
  late final price = TextEditingController(text: widget.existing?.price == null ? '' : widget.existing!.price!.toStringAsFixed(2));
  late bool foliar = widget.existing?.isFoliarFeed ?? false;
  late String? chemType = widget.existing?.chemType;
  late String? globalGapAs = widget.existing?.globalGapAs;
  late bool inShed = widget.existing?.inShed ?? true;
  late final other = {for (final e in AgroProduct.otherElements) e: TextEditingController(text: _pct(widget.existing?.elements[e]))};
  static String _pct(double? v) => v == null ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString());
  late String unit = widget.existing?.unit ?? (widget.kind == 'fertilizer' ? 'kg' : 'L');
  late bool active = widget.existing?.active ?? true;
  bool get chem => widget.kind == 'chemical';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.existing == null ? (chem ? 'New chemical' : 'New fertilizer') : 'Change ${widget.existing!.name}'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(key: const Key('product_name'), controller: name, decoration: const InputDecoration(labelText: 'Trade name')),
              const SizedBox(height: 12),
              if (chem) ...[
                TextField(key: const Key('product_manufacturer'), controller: maker, decoration: const InputDecoration(labelText: 'Manufacturer (e.g. Syngenta, Villa, Adama)')),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  key: const Key('product_chem_type'),
                  isExpanded: true,
                  initialValue: chemType,
                  decoration: const InputDecoration(labelText: 'Type (its group in the chemical shed)'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Not set')),
                    for (final e in kChemTypes.entries)
                      DropdownMenuItem(
                          value: e.key,
                          child: Text(
                              switch (e.key) {
                                'other' => 'Other (sucker control, growth regulator, rat bait, soil products)',
                                'adjuvant' => 'Adjuvant (wetter, sticker, buffer)',
                                'nematicide' => 'Nematicide (nematodes)',
                                _ => e.value.substring(0, e.value.length - 1),
                              },
                              overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() {
                    chemType = v;
                    if (v == 'foliar') foliar = true;
                  }),
                ),
                const SizedBox(height: 12),
                // Sprayed in place of a chemical on the buyer's guide (same
                // active ingredient): shown as that one for GLOBAL GAP.
                DropdownButtonFormField<String?>(
                  key: const Key('product_globalgap_as'),
                  isExpanded: true,
                  initialValue: globalGapAs,
                  decoration: const InputDecoration(labelText: 'GLOBAL GAP spray report: show it as (same active ingredient, on the guide)'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Itself')),
                    for (final x in widget.data.products.where((x) => x.isChemical && x.id != widget.existing?.id && (x.active || x.id == globalGapAs)).toList()
                      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())))
                      DropdownMenuItem(value: x.id, child: Text([x.name, if ((x.activeIngredient ?? '').isNotEmpty) x.activeIngredient!].join(' -- '), overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() => globalGapAs = v),
                ),
                const SizedBox(height: 12),
                TextField(controller: ingredient, decoration: const InputDecoration(labelText: 'Active ingredient(s) / beneficial organism')),
                const SizedBox(height: 12),
                TextField(controller: crops, decoration: const InputDecoration(labelText: 'Registered for the crops (on the label)')),
                const SizedBox(height: 12),
                SwitchListTile(
                  key: const Key('product_foliar'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Foliar fertilizer'),
                  subtitle: const Text('Sprayed with the chemicals, but feeds the plant: its elements count in the N, P, K report and the fertilizer record.'),
                  value: foliar,
                  onChanged: (v) => setState(() => foliar = v),
                ),
              ],
              if (!chem || foliar) ...[
                TextField(controller: nutrients, decoration: const InputDecoration(labelText: 'Nutrients (e.g. 2:3:4 (30), LAN 28% N)')),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: TextField(key: const Key('product_n'), controller: nPct, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'N %'))),
                  const SizedBox(width: 12),
                  Expanded(child: TextField(controller: pPct, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'P %'))),
                  const SizedBox(width: 12),
                  Expanded(child: TextField(controller: kPct, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'K %'))),
                ]),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final e in AgroProduct.otherElements)
                    SizedBox(
                      width: 72,
                      child: TextField(
                        key: Key('product_$e'),
                        controller: other[e],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: '$e %', isDense: true),
                      ),
                    ),
                ]),
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text('kg of each element in 100 kg (or 100 L), as on the label -- for the N, P, K and elements applied.', style: TextStyle(color: NaniniColors.muted, fontSize: 12)),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  const Text('Type'),
                  const SizedBox(width: 12),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    emptySelectionAllowed: true,
                    style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
                    segments: const [ButtonSegment(value: true, label: Text('Organic')), ButtonSegment(value: false, label: Text('Inorganic'))],
                    selected: {?organic},
                    onSelectionChanged: (s) => setState(() => organic = s.firstOrNull),
                  ),
                ]),
                const SizedBox(height: 12),
              ],
              TextField(
                key: const Key('product_price'),
                controller: price,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Price per $unit (excl. VAT)',
                  prefixText: 'R ',
                  helperText: widget.existing?.price == null
                      ? null
                      : widget.existing!.priceManual
                          ? 'Typed in${widget.existing!.priceDate == null ? '' : ' on ${fmtDateDisplay(widget.existing!.priceDate)}'}'
                          : 'From ${widget.existing!.priceSource ?? 'an invoice'} of ${fmtDateDisplay(widget.existing!.priceDate)} -- a new invoice updates it',
                ),
              ),
              const SizedBox(height: 12),
              TextField(controller: reg, decoration: InputDecoration(labelText: chem ? 'Registration no. (Act 36, L-number)' : 'Registration no. (Act 36, K / B-number)')),
              const SizedBox(height: 12),
              Row(children: [
                const Text('Measured in'),
                const SizedBox(width: 12),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
                  segments: const [ButtonSegment(value: 'L', label: Text('Litres')), ButtonSegment(value: 'kg', label: Text('kg'))],
                  selected: {unit},
                  onSelectionChanged: (s) => setState(() => unit = s.first),
                ),
              ]),
              if (chem) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('product_phi_crops'),
                  controller: phiCrops,
                  decoration: const InputDecoration(labelText: 'Withholding per crop, days (e.g. Tomatoes 3, Potatoes 14)'),
                ),
                const SizedBox(height: 12),
                TextField(controller: phi, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Withholding period (PHI), days -- other crops')),
                const SizedBox(height: 12),
                TextField(controller: rei, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Re-entry (REI), hours')),
              ],
              const SizedBox(height: 12),
              TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes')),
              if (!chem)
                SwitchListTile(
                  key: const Key('product_in_shed'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Kept in the shed'),
                  subtitle: const Text('Off: goes straight onto the lands (e.g. Kalkor gypsum) -- no stock or counts.'),
                  value: inShed,
                  onChanged: (v) => setState(() => inShed = v),
                ),
              if (chem && widget.existing != null)
                ListenableBuilder(
                  listenable: widget.data,
                  builder: (context, _) {
                    final p = widget.data.productsById[widget.existing!.id] ?? widget.existing!;
                    return Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      OutlinedButton.icon(
                        key: const Key('product_label'),
                        onPressed: () => runOnce('production.label_upload', () => uploadChemicalLabel(context, widget.data, p)),
                        icon: const Icon(Icons.upload_file),
                        label: Text(p.hasLabel ? 'Replace the label' : 'Upload the label (PDF or photo)'),
                      ),
                      if (p.hasLabel) Text(p.labelName ?? 'Label uploaded', style: const TextStyle(color: NaniniColors.green, fontWeight: FontWeight.w600)),
                    ]);
                  },
                ),
              if (chem && widget.existing == null)
                const Text('Save the chemical first, then open it again to upload its label.', style: TextStyle(color: NaniniColors.muted, fontSize: 12)),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Still used'), value: active, onChanged: (v) => setState(() => active = v)),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const Key('product_save'),
            onPressed: () async {
              if (name.text.trim().isEmpty) {
                await showProblem(context, 'Type the trade name.');
                return;
              }
              String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
              final e = widget.existing;
              final priceChanged = parseNum(price.text)?.toStringAsFixed(2) != e?.price?.toStringAsFixed(2);
              final ok = await trySave(
                  context,
                  () => widget.data.repo.saveProduct(AgroProduct(
                        id: widget.existing?.id ?? '',
                        kind: widget.kind,
                        name: name.text.trim(),
                        activeIngredient: chem ? t(ingredient) : null,
                        manufacturer: chem ? t(maker) : widget.existing?.manufacturer,
                        manufacturerColumn: widget.existing?.manufacturerColumn ?? false,
                        chemType: chem ? chemType : null,
                        chemTypeColumn: widget.existing?.chemTypeColumn ?? false,
                        globalGapAs: chem ? globalGapAs : null,
                        globalGapAsColumn: widget.existing?.globalGapAsColumn ?? false,
                        registrationNo: t(reg),
                        unit: unit,
                        phiDays: chem ? int.tryParse(phi.text.trim()) : null,
                        phiByCrop: chem ? AgroProduct.parsePhiByCrop(phiCrops.text) : const {},
                        phiColumn: widget.existing?.phiColumn ?? false,
                        reiHours: chem ? int.tryParse(rei.text.trim()) : null,
                        nutrients: chem && !foliar ? null : t(nutrients),
                        notes: t(notes),
                        active: active,
                        crops: chem ? t(crops) : null,
                        supplier: widget.existing?.supplier,
                        // A price typed in (changed): the invoices no longer change it.
                        price: priceChanged ? parseNum(price.text) : e?.price,
                        priceDate: priceChanged ? todayStr() : e?.priceDate,
                        priceSource: priceChanged ? null : e?.priceSource,
                        priceManual: priceChanged || (e?.priceManual ?? false),
                        inShed: chem || inShed,
                        organic: chem && !foliar ? null : organic,
                        nPct: chem && !foliar ? null : parseNum(nPct.text),
                        pPct: chem && !foliar ? null : parseNum(pPct.text),
                        kPct: chem && !foliar ? null : parseNum(kPct.text),
                        elements: chem && !foliar
                            ? const {}
                            : {
                                for (final e in other.entries)
                                  if ((parseNum(e.value.text) ?? 0) > 0) e.key: parseNum(e.value.text)!,
                              },
                      )));
              if (ok && context.mounted) Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      );
}

String fmtPct(double? v) => v == null ? '-' : '${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString()}%';

/// Asks for the period to print: this month by default. (from, to) as
/// yyyy-mm-dd, or null when cancelled.
Future<(String, String)?> pickPrintPeriod(BuildContext context, {String helpText = 'Period to print', DateTimeRange? initial}) async {
  final now = DateTime.now();
  final r = await showDateRangePicker(
    context: context,
    firstDate: DateTime(2020),
    lastDate: DateTime(now.year + 1, 12, 31),
    initialDateRange: initial ?? DateTimeRange(start: DateTime(now.year, now.month), end: DateTime(now.year, now.month, now.day)),
    helpText: helpText,
  );
  return r == null ? null : (toDateStr(r.start), toDateStr(r.end));
}

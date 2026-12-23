import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import '../hours/hours_payslip_preview.dart' show showPdfPreview;
import 'production_data.dart';
import 'production_models.dart';
import 'production_pdf.dart';

String _farmName(ProductionData data, String id) => data.farms.where((f) => f.id == id).firstOrNull?.name ?? '';

/// Quotations and orders for chemicals and fertilizers, one per supplier:
/// the newest first, each with its status.
class OrdersPage extends StatelessWidget {
  const OrdersPage({super.key, required this.data, required this.farmId});
  final ProductionData data;

  /// The farm the new ones go to unless changed.
  final String farmId;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: const NaniniAppBar(title: 'Quotations & orders'),
        body: ListenableBuilder(
          listenable: data,
          builder: (context, _) {
            final orders = [...data.orders]..sort((a, b) => (b.no ?? 0).compareTo(a.no ?? 0));
            return ListView(padding: const EdgeInsets.all(12), children: [
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const Key('order_new'),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => OrderFormPage(data: data, farmId: farmId))),
                  icon: const Icon(Icons.add),
                  label: const Text('New quotation or order'),
                ),
              ),
              const SizedBox(height: 12),
              if (orders.isEmpty) const Text('None yet.', style: TextStyle(color: NaniniColors.muted)),
              for (final o in orders) _OrderTile(data: data, order: o),
            ]);
          },
        ),
      );
}

class _OrderTile extends StatelessWidget {
  const _OrderTile({required this.data, required this.order});
  final ProductionData data;
  final AgroOrder order;

  Future<void> _move(BuildContext context, String status) async {
    await trySave(context, () => data.repo.saveOrder(order.moved(status, todayStr())));
  }

  @override
  Widget build(BuildContext context) {
    final o = order;
    final colour = switch (o.status) { 'received' => NaniniColors.green, 'ordered' => NaniniColors.amber, _ => NaniniColors.muted };
    return Card(
      key: Key('order_${o.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('${o.number}  ${o.title} -- ${o.supplier}', style: Theme.of(context).textTheme.titleMedium)),
            Chip(label: Text(AgroOrder.statusLabel(o.status), style: const TextStyle(color: NaniniColors.paper)), backgroundColor: colour, visualDensity: VisualDensity.compact),
          ]),
          Text(
            [
              'Deliver to ${_farmName(data, o.farmId)}',
              if (o.madeOn != null) 'made ${fmtDateDisplay(o.madeOn)}',
              if (o.orderedOn != null) 'ordered ${fmtDateDisplay(o.orderedOn)}',
              if (o.receivedOn != null) 'received ${fmtDateDisplay(o.receivedOn)}',
            ].join(' · '),
            style: const TextStyle(color: NaniniColors.muted),
          ),
          const SizedBox(height: 4),
          Text([for (final l in o.lines) '${l.name}: ${fmtQty(l.quantity, l.unit)}${(l.pack ?? '').isEmpty ? '' : ' (${l.pack})'}'].join('\n')),
          const SizedBox(height: 10),
          Wrap(spacing: 10, runSpacing: 8, children: [
            OutlinedButton.icon(
              key: Key('order_pdf_${o.id}'),
              onPressed: () => runOnce('production.order_pdf', () => showPdfPreview(context, () => buildOrderPdf(order: o, farmName: _farmName(data, o.farmId)), title: '${o.number} ${o.title} -- ${o.supplier}')),
              icon: const Icon(Icons.print_outlined),
              label: const Text('PDF'),
            ),
            if (o.status == 'requested')
              FilledButton.tonalIcon(
                key: Key('order_ordered_${o.id}'),
                onPressed: () => runOnce('production.order_move', () => _move(context, 'ordered')),
                icon: const Icon(Icons.shopping_cart_outlined),
                label: const Text('Ordered'),
              ),
            if (o.status == 'ordered')
              FilledButton.tonalIcon(
                key: Key('order_received_${o.id}'),
                onPressed: () => runOnce('production.order_move', () => _move(context, 'received')),
                icon: const Icon(Icons.inventory_outlined),
                label: const Text('Received'),
              ),
          ]),
        ]),
      ),
    );
  }
}

class _Line {
  String? productId;
  final qty = TextEditingController();
  final pack = TextEditingController();
  final supplier = TextEditingController();
}

/// A new request for quotation or order: the farm to deliver to, then each
/// product with its quantity, pack size and supplier (where it was last
/// bought, to start with). Saved as one per supplier.
class OrderFormPage extends StatefulWidget {
  const OrderFormPage({super.key, required this.data, required this.farmId});
  final ProductionData data;
  final String farmId;
  @override
  State<OrderFormPage> createState() => _OrderFormPageState();
}

class _OrderFormPageState extends State<OrderFormPage> {
  ProductionData get data => widget.data;
  String kind = 'quote';
  late String farmId = widget.farmId;
  final lines = [_Line()];
  final notes = TextEditingController();
  bool saving = false;

  List<AgroProduct> get _products => data.products.where((p) => p.active && (p.isChemical || p.kind == 'fertilizer')).toList()
    ..sort((a, b) => a.kind != b.kind ? a.kind.compareTo(b.kind) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Future<void> _save() async {
    final ready = [
      for (final l in lines)
        if (data.productsById[l.productId] case final p? when (parseNum(l.qty.text) ?? 0) > 0) (l, p),
    ];
    final noSupplier = ready.where((r) => r.$1.supplier.text.trim().isEmpty).map((r) => r.$2.name).toList();
    if (ready.isEmpty || noSupplier.isNotEmpty) {
      await showProblem(context, ready.isEmpty ? 'Fill in a product and how much.' : 'Fill in the supplier for ${noSupplier.join(', ')}.');
      return;
    }
    // One per supplier.
    final by = <String, List<OrderLine>>{};
    final names = <String, String>{};
    for (final (l, p) in ready) {
      final s = l.supplier.text.trim();
      names.putIfAbsent(s.toLowerCase(), () => s);
      (by[s.toLowerCase()] ??= []).add(OrderLine(
        productId: p.id,
        name: p.isChemical ? p.name : shedName(p.name),
        active: p.isChemical ? p.activeIngredient : p.nutrients,
        quantity: parseNum(l.qty.text)!,
        unit: p.unit,
        pack: l.pack.text.trim().isEmpty ? null : l.pack.text.trim(),
      ));
    }
    setState(() => saving = true);
    final made = <AgroOrder>[];
    final ok = await trySave(context, () async {
      for (final e in by.entries) {
        made.add(await data.repo.saveOrder(AgroOrder(
          id: '',
          kind: kind,
          status: kind == 'quote' ? 'requested' : 'ordered',
          supplier: names[e.key]!,
          farmId: farmId,
          lines: e.value,
          notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
          madeOn: todayStr(),
          orderedOn: kind == 'quote' ? null : todayStr(),
        )));
      }
    });
    if (!mounted) return;
    setState(() => saving = false);
    if (!ok) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Made ${made.length}: ${made.map((o) => '${o.number} ${o.supplier}').join(', ')}')));
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final products = _products;
    return Scaffold(
      appBar: NaniniAppBar(title: kind == 'quote' ? 'New request for quotation' : 'New order'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Wrap(spacing: 16, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<String>(
            key: const Key('order_kind'),
            style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
            segments: const [ButtonSegment(value: 'quote', label: Text('Request for quotation')), ButtonSegment(value: 'order', label: Text('Order'))],
            selected: {kind},
            onSelectionChanged: (v) => setState(() => kind = v.first),
          ),
          SizedBox(
            width: 260,
            child: DropdownButtonFormField<String>(
              key: const Key('order_farm'),
              isExpanded: true,
              initialValue: data.farms.any((f) => f.id == farmId) ? farmId : null,
              decoration: const InputDecoration(labelText: 'Deliver to'),
              items: [for (final f in data.farms) DropdownMenuItem(value: f.id, child: Text(f.name))],
              onChanged: (v) => setState(() => farmId = v ?? farmId),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        for (final (i, l) in lines.indexed) _lineRow(i, l, products),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(onPressed: () => setState(() => lines.add(_Line())), icon: const Icon(Icons.add), label: const Text('Add another product')),
        ),
        const SizedBox(height: 8),
        TextField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notes')),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('order_save'),
            onPressed: saving ? null : () => runOnce('production.order_save', _save),
            icon: const Icon(Icons.save_outlined),
            label: const Text('Save (one per supplier)'),
          ),
        ),
      ]),
    );
  }

  Widget _lineRow(int i, _Line l, List<AgroProduct> products) {
    final p = data.productsById[l.productId];
    final last = p == null ? null : lastPurchase(p, data.products, data.moves);
    final same = p == null ? const <AgroProduct>[] : sameActive(p, data.products);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 320,
              child: DropdownButtonFormField<String>(
                key: Key('order_product_$i'),
                isExpanded: true,
                initialValue: l.productId,
                decoration: const InputDecoration(labelText: 'Chemical or fertilizer'),
                items: [
                  for (final x in products)
                    DropdownMenuItem(value: x.id, child: Text('${x.isChemical ? x.name : shedName(x.name)}${x.isChemical ? '' : ' (fertilizer)'}', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() {
                  l.productId = v;
                  // Where it was last bought, to start with.
                  final np = data.productsById[v];
                  final lp = np == null ? null : lastPurchase(np, data.products, data.moves);
                  if (lp != null) l.supplier.text = lp.$1;
                }),
              ),
            ),
            SizedBox(
              width: 130,
              child: TextField(
                key: Key('order_qty_$i'),
                controller: l.qty,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Quantity (${p?.unit ?? 'L / kg'})'),
              ),
            ),
            SizedBox(width: 150, child: TextField(key: Key('order_pack_$i'), controller: l.pack, decoration: const InputDecoration(labelText: 'Pack size', hintText: 'e.g. 20 L, 50 kg'))),
            SizedBox(width: 240, child: TextField(key: Key('order_supplier_$i'), controller: l.supplier, decoration: const InputDecoration(labelText: 'Supplier'))),
            if (lines.length > 1) IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => setState(() => lines.removeAt(i))),
          ]),
          if (p != null) ...[
            const SizedBox(height: 6),
            Text(
              last == null ? 'Not bought before (no invoice or delivery for it yet).' : 'Last bought from ${last.$1}${last.$2 == null ? '' : ' on ${fmtDateDisplay(last.$2)}'}',
              key: Key('order_last_$i'),
              style: const TextStyle(color: NaniniColors.muted),
            ),
            if (p.isChemical)
              Text(
                (p.activeIngredient ?? '').trim().isEmpty
                    ? 'Active ingredient not filled in yet.'
                    : same.isEmpty
                        ? 'No other chemical with ${p.activeIngredient}.'
                        : 'Same active (${p.activeIngredient}): ${same.map((x) => x.name).join(', ')}',
                key: Key('order_same_$i'),
                style: TextStyle(color: same.isEmpty ? NaniniColors.muted : NaniniColors.rustDark, fontWeight: same.isEmpty ? null : FontWeight.w700),
              ),
          ],
        ]),
      ),
    );
  }
}

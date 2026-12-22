import 'package:flutter/material.dart';

import '../../theme/nanini_theme.dart';
import 'production_models.dart';

/// The pivot as a circle cut in half: each half's loads of the Vicon RO-M
/// and the full bags in each load, for one fertilizer.
class PivotSketch extends StatelessWidget {
  const PivotSketch({super.key, required this.product, required this.loads});
  final AgroProduct product;
  final PivotLoads? loads;

  @override
  Widget build(BuildContext context) {
    final l = loads;
    final name = shedName(product.name);
    if (l == null) {
      return Text('$name: no bag size in its name (e.g. 50KG) -- the bags per load can\'t be worked out.', style: const TextStyle(color: NaniniColors.amber, fontWeight: FontWeight.w600));
    }
    Widget half(String title) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: NaniniColors.rustDark)),
            const SizedBox(height: 4),
            Text('${l.loads.length} ${l.loads.length == 1 ? 'load' : 'loads'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            for (final (i, b) in l.loads.indexed) Text('Load ${i + 1}: $b bags', textAlign: TextAlign.center),
            Text(fmtQty(l.kgPerHalf, 'kg'), style: const TextStyle(color: NaniniColors.muted)),
          ]),
        );
    return Wrap(spacing: 16, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Container(
        key: Key('pivot_sketch_${product.id}'),
        width: 240,
        height: 240,
        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: NaniniColors.rust, width: 2)),
        child: Row(children: [
          Expanded(child: half('HALF 1')),
          Container(width: 2, color: NaniniColors.rust),
          Expanded(child: half('HALF 2')),
        ]),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Text(
          '$name in ${fmtQty(l.bagKg, 'kg')} bags: ${l.bagsPerHalf} bags a half, ${l.totalBags} bags in all (${fmtQty(l.totalKg, 'kg')}).\n'
          'A load: at most ${fmtQty(kViconMaxKg, 'kg')}.',
        ),
      ),
    ]);
  }
}

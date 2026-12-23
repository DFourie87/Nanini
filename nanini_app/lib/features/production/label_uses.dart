import 'package:flutter/material.dart';

import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import 'production_data.dart';
import 'production_models.dart';

/// What a chemical's label registers it for: per crop, each pest or
/// disease with the rate (lowest to highest, as on the label) and the remarks.
class LabelUsesPage extends StatelessWidget {
  const LabelUsesPage({super.key, required this.data, required this.product});
  final ProductionData data;
  final AgroProduct product;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: NaniniAppBar(title: '${shedName(product.name)} -- label rates'),
        body: ListenableBuilder(
          listenable: data,
          builder: (context, _) {
            final uses = labelUsesFor(product, data.products, data.labelUses);
            final crops = {for (final u in uses) u.crop}.toList();
            return ListView(padding: const EdgeInsets.all(12), children: [
              if ((product.activeIngredient ?? '').isNotEmpty) Text(product.activeIngredient!, style: const TextStyle(color: NaniniColors.muted)),
              const SizedBox(height: 8),
              if (uses.isEmpty) const Text('No rates from the label yet.', style: TextStyle(color: NaniniColors.muted)),
              for (final c in crops)
                Card(
                  key: Key('label_crop_$c'),
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text(c, style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 6),
                      for (final u in uses.where((u) => u.crop == c))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(flex: 3, child: Text(u.pest, style: const TextStyle(fontWeight: FontWeight.w600))),
                            const SizedBox(width: 10),
                            Expanded(flex: 2, child: Text(u.rateText, style: const TextStyle(fontWeight: FontWeight.w700, color: NaniniColors.rustDark))),
                            const SizedBox(width: 10),
                            Expanded(flex: 4, child: Text(u.remarks ?? '', style: const TextStyle(color: NaniniColors.muted))),
                          ]),
                        ),
                    ]),
                  ),
                ),
            ]);
          },
        ),
      );
}

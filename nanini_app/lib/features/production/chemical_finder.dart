import 'package:flutter/material.dart';

import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import 'production_data.dart';
import 'production_models.dart';

// ---------------------------------------------------------------------------
// The labels' crops and pests one by one. A label names several in one line
// ("Early and late blight", "Apples, pears", "Table and wine grapes"); these
// split them into single names to pick from.

String _sing(String w) {
  if (w.endsWith('ies') && w.length > 4) return '${w.substring(0, w.length - 3)}y';
  if (w.endsWith('oes') || w.endsWith('ches') || w.endsWith('sses')) return w.substring(0, w.length - 2);
  if (w.endsWith('s') && !w.endsWith('ss') && !w.endsWith('us')) return w.substring(0, w.length - 1);
  return w;
}

/// Words that don't change what is meant: "Codling moth larvae" is "Codling moth".
const _noMeaning = {'larva', 'larvae', 'nymph', 'suppression', 'only', 'complex'};

/// The same thing named otherwise on another label.
String _sameAs(String s) => s
    .toLowerCase()
    .replaceAll('american bollworm', 'african bollworm')
    .replaceAll(RegExp(r'\bsoya? beans?\b'), 'soybeans')
    .replaceAll(RegExp(r'\bsoya\b'), 'soy')
    .replaceAll('sugar cane', 'sugarcane')
    .replaceAll('grape vines', 'grapevines');

/// The words of a name, each singular, without the ones that change nothing.
List<String> _words(String s) => [
      for (final w in _sameAs(s).replaceAll(RegExp(r'\([^)]*\)'), ' ').split(RegExp(r'[^a-z]+')))
        if (w.isNotEmpty && !_noMeaning.contains(_sing(w))) _sing(w),
    ];

/// A name to compare by: "Diamond-back moth larvae" = "Diamondback moth".
String finderKey(String s) => _words(s).join();

/// Not a crop or pest to pick ("Codling moth and others", "..., Western Cape").
const _notOne = {'other', 'othercrop', 'westerncape', 'infurroworbanded', 'eg'};

/// [s] with the parts in brackets left out, without stray marks.
String _bare(String s) => s.replaceAll(RegExp(r'\s*\([^)]*\)'), '').replaceAll(RegExp(r'^[\s.;:]+|[\s.;:]+$'), '').trim();

/// [s] split at [sep] (a pattern), but not inside brackets.
List<String> _splitOut(String s, Pattern sep) {
  final out = <String>[];
  var depth = 0, start = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '(') depth++;
    if (c == ')' && depth > 0) depth--;
    if (depth == 0) {
      final m = sep.matchAsPrefix(s, i);
      if (m != null && m.end > i) {
        out.add(s.substring(start, i));
        start = m.end;
        i = m.end - 1;
      }
    }
  }
  out.add(s.substring(start));
  return out;
}

bool _joined(String s) => _splitOut(s, RegExp(r' and |/')).length > 1;

/// The names a label line names on their own somewhere ("Rust", "Aphids",
/// "Groundnuts"): those aren't the first half of "X and Y Z" ("Bud and
/// blister mites" is "Bud mites" and "Blister mites", "Aphids, diamondback
/// and ..." keeps "Aphids").
Set<String> finderStandalone(Iterable<String> lines) => {
      for (final l in lines)
        if (!_joined(l))
          for (final p in _splitOut(l.contains(':') && l.indexOf(':') < (l.contains('(') ? l.indexOf('(') : l.length) ? l.substring(l.indexOf(':') + 1) : l, RegExp('[,;]')))
            finderKey(_bare(p)),
    };

/// The single crops or pests in a label line: "Table and wine grapes" ->
/// Table grapes, Wine grapes; "Early and late leaf spot" -> Early leaf spot,
/// Late leaf spot; "Apples, pears" -> Apples, Pears. With [inBrackets], the
/// ones in brackets too ("Pome fruit (apples, pears)": Pome fruit, apples,
/// pears) -- to find what a label covers, not to pick from.
List<String> finderNames(String line, Set<String> standalone, {bool inBrackets = false}) {
  var s = line;
  final colon = s.indexOf(':');
  if (colon >= 0 && colon < (s.contains('(') ? s.indexOf('(') : s.length)) s = s.substring(colon + 1);
  final names = <String>[];
  final parts = _splitOut(s, RegExp('[,;]'));
  // Single words since the last longer name: they share the head of "X and Y Z".
  final run = <int>[];
  for (final part in parts) {
    final halves = _splitOut(part, RegExp(r' and |/')).map(_bare).where((h) => h.isNotEmpty).toList();
    if (halves.length == 2) {
      final x = halves[0], y = halves[1].split(' ');
      if (!x.contains(' ') && y.length >= 2 && !standalone.contains(finderKey(x))) {
        // The shared head: the shortest end of Y that makes a name a label
        // has on its own ("Diamondback and greater cabbage moth larvae":
        // Diamondback moth), else Y without its first word.
        var head = y.sublist(1).join(' ');
        for (var k = y.length - 1; k >= 1; k--) {
          final tail = y.sublist(k).join(' ');
          if (standalone.contains(finderKey('$x $tail'))) {
            head = tail;
            break;
          }
        }
        for (final i in run) {
          names[i] = '${names[i]} $head';
        }
        run.clear();
        names
          ..add('$x $head')
          ..add(halves[1]);
        continue;
      }
    }
    for (final h in halves) {
      names.add(h);
      if (!h.contains(' ') && halves.length == 1 && !standalone.contains(finderKey(h))) {
        run.add(names.length - 1);
      } else {
        run.clear();
      }
    }
  }
  if (inBrackets) {
    for (final m in RegExp(r'\(([^)]*)\)').allMatches(line)) {
      names.addAll(_splitOut(m.group(1)!, RegExp(r'[,;/]| and ')).map(_bare));
    }
  }
  return [
    for (final n in names)
      if (n.isNotEmpty && !RegExp(r'^[0-9]').hasMatch(n) && !_notOne.contains(finderKey(n)) && finderKey(n).isNotEmpty) '${n[0].toUpperCase()}${n.substring(1)}',
  ];
}

/// A crop group a label names, and the crops in it: a label for Cruciferae
/// covers cabbage. Only that way round: a label for cucumbers doesn't cover
/// every cucurbit.
const _cropGroups = <(List<String>, List<String>)>[
  (['crucifer', 'brassica', 'colecrop'], ['cabbage', 'cauliflower', 'broccoli', 'brusselssprout', 'kale']),
  (['cucurbit'], ['pumpkin', 'butternut', 'squash', 'melon', 'watermelon', 'cucumber', 'gem', 'marrow']),
  (['capsicum', 'peppergroup'], ['pepper', 'greenpepper', 'chilli', 'chilly', 'paprika', 'peppadew', 'piquante']),
  (['pomefruit'], ['apple', 'pear']),
  (['stonefruit'], ['peach', 'plum', 'apricot', 'nectarine', 'cherry']),
  (['deciduousfruit'], ['apple', 'pear', 'peach', 'plum', 'apricot', 'nectarine', 'cherry']),
  (['treenut'], ['macadamia', 'pecan', 'almond', 'cashew', 'pistachio', 'walnut']),
  (['bulbvegetable', 'onionbulbgroup'], ['onion', 'garlic', 'leek', 'shallot']),
  (['citrus'], ['lemon', 'orange', 'mandarin', 'naartjie', 'grapefruit', 'lime', 'clementine', 'navel']),
];

bool _allCrops(String name) => finderKey(name).startsWith('allcrop');

/// A label naming [labelCrop] (one name) covers [crop] (one name picked).
bool _covers(String labelCrop, String crop) {
  final a = _words(labelCrop), b = _words(crop);
  if (a.isEmpty || b.isEmpty) return false;
  if (a.join() == b.join() || a.every(b.contains) || b.every(a.contains)) return true;
  final ka = a.join(), kb = b.join();
  return _cropGroups.any((g) => g.$1.any(ka.startsWith) && g.$2.any(kb.startsWith));
}

/// [names] once each (the same name written otherwise is one: "Tomato",
/// "Tomatoes"), as the labels write it most, A to Z.
List<String> _byName(Iterable<String> names) {
  final counts = <String, Map<String, int>>{};
  for (final n in names) {
    final c = counts[finderKey(n)] ??= {};
    c[n] = (c[n] ?? 0) + 1;
  }
  final out = [
    for (final c in counts.values)
      (c.entries.toList()
            ..sort((a, b) {
              final byCount = b.value.compareTo(a.value);
              if (byCount != 0) return byCount;
              final byWords = _words(a.key).length.compareTo(_words(b.key).length);
              return byWords != 0 ? byWords : a.key.length.compareTo(b.key.length);
            }))
          .first
          .key,
  ];
  return out..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// Every crop the labels name, one by one, A to Z ("All crops" left out:
/// those go with every crop).
List<String> finderCrops(List<LabelUse> uses) {
  final standalone = finderStandalone(uses.map((u) => u.crop));
  return _byName([
    for (final u in uses)
      for (final n in finderNames(u.crop, standalone))
        if (!_allCrops(n)) n,
  ]);
}

/// The label lines that cover [crop]: naming it, its group, or all crops.
List<LabelUse> finderUsesForCrop(List<LabelUse> uses, String crop) {
  final standalone = finderStandalone(uses.map((u) => u.crop));
  return [
    for (final u in uses)
      if (finderNames(u.crop, standalone, inBrackets: true).any((n) => _allCrops(n) || _covers(n, crop)) || _allCrops(u.crop)) u,
  ];
}

/// The pests, diseases and weeds [uses] are for, one by one, A to Z.
List<String> finderPests(List<LabelUse> uses, Set<String> standalone) {
  return _byName([for (final u in uses) ...finderNames(u.pest, standalone)]);
}

/// Of [uses], those against [pest] (one name picked).
List<LabelUse> finderUsesForPest(List<LabelUse> uses, String pest, Set<String> standalone) {
  final k = finderKey(pest);
  return [for (final u in uses) if (finderNames(u.pest, standalone).any((n) => finderKey(n) == k)) u];
}

/// A chemical to use: the label lines for the crop and pest, and what is in
/// the farm's shed.
class FinderPick {
  FinderPick({required this.product, required this.uses, required this.inShed, required this.name});
  final AgroProduct product;
  final List<LabelUse> uses;

  /// In the farm's shed now; null when it has none.
  final double? inShed;
  final String name;
}

/// What can go on [crop] against [pest]: every chemical whose label says so
/// (its pack sizes as one), the ones in [farmId]'s shed first.
List<FinderPick> findChemicals(ProductionData data, String farmId, String crop, String pest) {
  final standalone = finderStandalone(data.labelUses.map((u) => u.pest));
  final uses = finderUsesForPest(finderUsesForCrop(data.labelUses, crop), pest, standalone);
  final byShed = <String, List<LabelUse>>{};
  for (final u in uses) {
    final p = data.productsById[u.productId];
    if (p == null) continue;
    (byShed[shedProduct(p, data.products).id] ??= []).add(u);
  }
  final stock = <String, double>{};
  for (final kind in {for (final id in byShed.keys) data.productsById[id]!.kind}) {
    for (final s in shedStock(farmId, kind, data.products, data.moves, data.applications)) {
      for (final id in s.ids) {
        stock[id] = s.book;
      }
    }
  }
  final picks = [
    for (final e in byShed.entries)
      if (data.productsById[e.key] case final p?)
        FinderPick(
          product: p,
          uses: e.value..sort((a, b) => a.sort.compareTo(b.sort)),
          inShed: (stock[p.id] ?? 0) > 0.0005 ? stock[p.id] : null,
          name: p.isChemical ? shedName(p.name) : p.name,
        ),
  ];
  picks.sort((a, b) {
    final s = (a.inShed == null ? 1 : 0).compareTo(b.inShed == null ? 1 : 0);
    return s != 0 ? s : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return picks;
}

// ---------------------------------------------------------------------------

/// Production > Spray > Find a chemical: pick a crop and the pest or disease
/// on it; the chemicals registered for it come up, the ones in the shed first,
/// each with the label's rate (lowest to highest), the withholding period and
/// the active ingredient.
class ChemicalFinderPage extends StatefulWidget {
  const ChemicalFinderPage({super.key, required this.data, required this.farmId, required this.farmName});
  final ProductionData data;
  final String farmId;
  final String farmName;

  @override
  State<ChemicalFinderPage> createState() => _ChemicalFinderPageState();
}

class _ChemicalFinderPageState extends State<ChemicalFinderPage> {
  final cropCtrl = TextEditingController();
  final pestCtrl = TextEditingController();
  String? crop;
  String? pest;

  @override
  void dispose() {
    cropCtrl.dispose();
    pestCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: NaniniAppBar(title: 'Find a chemical -- ${widget.farmName}'),
        body: ListenableBuilder(
          listenable: widget.data,
          builder: (context, _) {
            final data = widget.data;
            final crops = finderCrops(data.labelUses);
            final standalone = finderStandalone(data.labelUses.map((u) => u.pest));
            final pests = crop == null ? const <String>[] : finderPests(finderUsesForCrop(data.labelUses, crop!), standalone);
            final picks = crop == null || pest == null ? const <FinderPick>[] : findChemicals(data, widget.farmId, crop!, pest!);
            return ListView(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.paddingOf(context).bottom),
              children: [
                if (data.labelUses.isEmpty) const Text('No label rates yet.', style: TextStyle(color: NaniniColors.muted)),
                DropdownMenu<String>(
                  key: const Key('finder_crop'),
                  controller: cropCtrl,
                  label: const Text('Crop'),
                  expandedInsets: EdgeInsets.zero,
                  enableFilter: true,
                  requestFocusOnTap: true,
                  menuHeight: 360,
                  dropdownMenuEntries: [for (final c in crops) DropdownMenuEntry(value: c, label: c)],
                  onSelected: (v) => setState(() {
                    crop = v;
                    pest = null;
                    pestCtrl.clear();
                  }),
                ),
                const SizedBox(height: 12),
                DropdownMenu<String>(
                  key: ValueKey('finder_pest_$crop'),
                  controller: pestCtrl,
                  enabled: crop != null,
                  label: const Text('Pest, disease or weeds'),
                  expandedInsets: EdgeInsets.zero,
                  enableFilter: true,
                  requestFocusOnTap: true,
                  menuHeight: 360,
                  dropdownMenuEntries: [for (final p in pests) DropdownMenuEntry(value: p, label: p)],
                  onSelected: (v) => setState(() => pest = v),
                ),
                const SizedBox(height: 16),
                if (crop != null && pest != null && picks.isEmpty)
                  const Text('No chemical\'s label has it.', style: TextStyle(color: NaniniColors.muted)),
                for (final x in picks) finderPickCard(context, x, crop),
              ],
            );
          },
        ),
      );
}

/// A chemical for the crop and pest picked: its name, what is in the shed,
/// the active ingredient, and per label line the rate, its notes and the
/// withholding period on [crop].
Widget finderPickCard(BuildContext context, FinderPick x, String? crop) {
  final p = x.product;
  return Card(
    key: Key('finder_pick_${p.id}'),
    margin: const EdgeInsets.only(bottom: 10),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(x.name, style: Theme.of(context).textTheme.titleMedium)),
          Text(
            x.inShed == null ? 'Not in the shed' : 'In the shed: ${fmtQty(x.inShed, p.unit)}',
            key: Key('finder_stock_${p.id}'),
            style: TextStyle(fontWeight: FontWeight.w700, color: x.inShed == null ? NaniniColors.muted : NaniniColors.green),
          ),
        ]),
        if ((p.activeIngredient ?? '').trim().isNotEmpty) Text(p.activeIngredient!.trim(), style: const TextStyle(color: NaniniColors.muted)),
        const SizedBox(height: 8),
        for (final u in x.uses) ...[
          Text('${u.crop} -- ${u.pest}', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(u.rateText, style: const TextStyle(fontWeight: FontWeight.w700, color: NaniniColors.rustDark)),
          if ((u.remarks ?? '').trim().isNotEmpty) Text(u.remarks!.trim(), style: const TextStyle(color: NaniniColors.muted)),
          Text(
            switch (p.phiFor(crop) ?? p.phiFor(u.crop)) { null => 'Withholding: not on the label', 0 => 'Withholding: none (0 days)', final d => 'Withholding: $d days' },
            style: const TextStyle(color: NaniniColors.ink),
          ),
          const SizedBox(height: 8),
        ],
      ]),
    ),
  );
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../features/capture/capture_models.dart';
import '../../features/hours/pickers_models.dart';
export '../../features/hours/pickers_models.dart' show farmPicks, normTag;
import '../../theme/nanini_theme.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';

// Hours > PICKERS (Doornbult): who has which tag this season -- the number
// written on the tag, its chip weighed on the scale. ADD NEW PICKER + TAG
// (in the employee list, paid by ATM), GIVE TAG TO EMPLOYEE (permanent
// staff), REPLACE A LOST TAG, RETURN TAG. R100 deposit off the next pay for
// every tag given; back on the next pay when returned; a lost tag's kept.
// Applied at once in the office (docs/sql/pickers_kg.sql).

/// A tag given out now, as the phone sees it: the office's list plus what
/// this phone sent that isn't in it yet ([waiting]).
class PickerTagRow {
  PickerTagRow({required this.tagNo, required this.employeeId, required this.name, this.phone, this.waiting = false});
  final String tagNo;

  /// The employee, or "new:" and the entry id for a new picker not in the list yet.
  final String employeeId;
  final String name;
  final String? phone;
  final bool waiting;
}

/// [farmId]'s tags now: [RefData.pickerTags], then [pending] (this phone's
/// PICKERS entries not yet in it) on top, in the order captured. By tag number.
List<PickerTagRow> pickerTagsNow(RefData ref, List<CaptureEntry> pending, String farmId) {
  final people = {for (final p in ref.people) p.id: p};
  final rows = <String, PickerTagRow>{
    for (final t in ref.pickerTags)
      if (t.farmId == farmId)
        t.tagNo: PickerTagRow(tagNo: t.tagNo, employeeId: t.employeeId, name: people[t.employeeId]?.name ?? 'Tag ${t.tagNo}', phone: people[t.employeeId]?.phoneNumber),
  };
  final mine = [for (final e in pending) if (e.module == CaptureModule.pickers && e.payload['farm_id'] == farmId) e]
    ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
  for (final e in mine) {
    final p = e.payload;
    switch (p['action']) {
      case 'add':
        final tag = '${p['tag_no']}';
        rows[tag] = PickerTagRow(tagNo: tag, employeeId: 'new:${e.id}', name: '${p['full_name']}', phone: p['phone_number'] as String?, waiting: true);
      case 'give':
        final tag = '${p['tag_no']}';
        final id = '${p['employee_id']}';
        rows[tag] = PickerTagRow(tagNo: tag, employeeId: id, name: people[id]?.name ?? '${p['employee_name'] ?? ''}', phone: people[id]?.phoneNumber, waiting: true);
      case 'replace':
        final old = rows.remove('${p['old_tag_no']}');
        final tag = '${p['new_tag_no']}';
        final id = '${p['employee_id']}';
        rows[tag] = PickerTagRow(tagNo: tag, employeeId: id, name: old?.name ?? people[id]?.name ?? '${p['employee_name'] ?? ''}', phone: old?.phone, waiting: true);
      case 'return':
        rows.remove('${p['tag_no']}');
    }
  }
  return rows.values.toList()..sort((a, b) => (int.tryParse(a.tagNo) ?? 0).compareTo(int.tryParse(b.tagNo) ?? 0));
}

class PickersFlow extends StatelessWidget {
  const PickersFlow({super.key, required this.farm, this.today});
  final RefItem farm;

  /// For tests: today (yyyy-MM-dd).
  final String? today;

  String get _today => today ?? DateTime.now().toIso8601String().substring(0, 10);

  @override
  Widget build(BuildContext context) {
    final store = context.watch<CaptureStore>();
    final tags = pickerTagsNow(store.ref, [...store.queue, ...store.sent.where((e) => e.status == 'pending' || e.status == 'approving')], farm.id);
    return StepPage(
      task: 'Pickers',
      step: 1,
      steps: 1,
      question: 'Pickers -- ${farm.name}',
      hint: 'Every picker with a tag this season. Tags not returned by 31 May: freed, R100 kept.',
      onBack: () => Navigator.of(context).pop(),
      child: ListView(children: [
        BigChoice(
          key: const Key('pickers_add'),
          emoji: '➕',
          label: 'ADD NEW PICKER + TAG',
          color: NaniniColors.rust,
          onTap: () => runOnce('pickers.add', () => _add(context, store, tags)),
        ),
        const SizedBox(height: 10),
        BigChoice(
          key: const Key('pickers_give'),
          emoji: '🏷️',
          label: 'GIVE TAG TO EMPLOYEE',
          color: NaniniColors.rustDark,
          sub: 'Someone already in the employee list',
          onTap: () => runOnce('pickers.give', () => _give(context, store, tags)),
        ),
        const SizedBox(height: 10),
        BigChoice(
          key: const Key('pickers_replace'),
          emoji: '🔁',
          label: 'REPLACE A LOST TAG',
          color: NaniniColors.amber,
          sub: 'The lost tag\'s R100 is kept; R100 for the new one',
          onTap: () => runOnce('pickers.replace', () => _replace(context, store, tags)),
        ),
        const SizedBox(height: 10),
        BigChoice(
          key: const Key('pickers_return'),
          emoji: '↩️',
          label: 'RETURN TAG',
          color: NaniniColors.green,
          sub: 'R100 back on the next pay',
          onTap: () => runOnce('pickers.return', () => _return(context, store, tags)),
        ),
        const SizedBox(height: 16),
        Text('${tags.length} ${tags.length == 1 ? 'tag' : 'tags'} given out', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        if (tags.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('No tags given out yet.', style: TextStyle(fontSize: 18, color: NaniniColors.muted))),
        for (final t in tags)
          ListTile(
            key: Key('picker_tag_${t.tagNo}'),
            contentPadding: EdgeInsets.zero,
            title: Text.rich(TextSpan(children: [
              TextSpan(text: 'Tag ${t.tagNo}', style: const TextStyle(fontWeight: FontWeight.w800)),
              TextSpan(text: ' · ${t.name}'),
            ]), style: const TextStyle(fontSize: 18)),
            subtitle: t.waiting ? const Text('Sent, waiting for the office', style: TextStyle(color: NaniniColors.amber)) : null,
            trailing: (t.phone ?? '').isEmpty ? null : Text(t.phone!, style: const TextStyle(color: NaniniColors.muted)),
          ),
      ]),
    );
  }

  Future<void> _send(BuildContext context, CaptureStore store, Map<String, dynamic> payload, String summary) async {
    await store.add(CaptureModule.pickers, {'farm_id': farm.id, 'farm_name': farm.name, 'on': _today, ...payload}, summary);
    if (context.mounted) showNeed(context, '$summary -- send it to the office');
  }

  Future<void> _add(BuildContext context, CaptureStore store, List<PickerTagRow> tags) async {
    final r = await Navigator.of(context).push<Map<String, String>>(MaterialPageRoute(builder: (_) => _AddPickerPage(farm: farm, ref: store.ref, tags: tags)));
    if (r == null || !context.mounted) return;
    await _send(context, store, {'action': 'add', ...r}, 'Tag ${r['tag_no']} given to ${r['full_name']} (new picker)');
  }

  Future<void> _give(BuildContext context, CaptureStore store, List<PickerTagRow> tags) async {
    final withTag = {for (final t in tags) t.employeeId};
    final people = [for (final p in store.ref.people) if (p.farmId == farm.id && !withTag.contains(p.id)) p]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final who = await Navigator.of(context).push<RefPerson>(MaterialPageRoute(
        builder: (_) => _PickPage<RefPerson>(
              title: 'Give tag to employee',
              question: 'Who gets a tag?',
              items: people,
              label: (p) => p.name,
              keyOf: (p) => 'give_${p.id}',
              empty: 'Everyone on ${farm.name} has a tag.',
            )));
    if (who == null || !context.mounted) return;
    final tag = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => _TagNumberPage(question: 'Tag number for ${who.name}', tags: tags)));
    if (tag == null || !context.mounted) return;
    await _send(context, store, {'action': 'give', 'employee_id': who.id, 'employee_name': who.name, 'tag_no': tag}, 'Tag $tag given to ${who.name}');
  }

  Future<PickerTagRow?> _pickTag(BuildContext context, List<PickerTagRow> tags, String title, String question) => Navigator.of(context).push<PickerTagRow>(MaterialPageRoute(
      builder: (_) => _PickPage<PickerTagRow>(
            title: title,
            question: question,
            items: [for (final t in tags) if (!t.employeeId.startsWith('new:')) t],
            label: (t) => 'Tag ${t.tagNo} · ${t.name}',
            keyOf: (t) => 'tag_${t.tagNo}',
            empty: 'No tags given out (a new picker\'s tag: once the office has it).',
          )));

  Future<void> _replace(BuildContext context, CaptureStore store, List<PickerTagRow> tags) async {
    final old = await _pickTag(context, tags, 'Replace a lost tag', 'Whose tag is lost?');
    if (old == null || !context.mounted) return;
    final tag = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => _TagNumberPage(
            question: 'New tag for ${old.name} (tag ${old.tagNo} lost)',
            tags: tags,
            hint: 'From today, ${fmtDateDisplay(_today)}. Tag ${old.tagNo}\'s R100 is kept; R100 for the new tag off the next pay. Kg on tag ${old.tagNo} before today stay theirs.')));
    if (tag == null || !context.mounted) return;
    await _send(context, store, {'action': 'replace', 'employee_id': old.employeeId, 'employee_name': old.name, 'old_tag_no': old.tagNo, 'new_tag_no': tag},
        'Tag ${old.tagNo} lost: tag $tag given to ${old.name}');
  }

  Future<void> _return(BuildContext context, CaptureStore store, List<PickerTagRow> tags) async {
    final t = await _pickTag(context, tags, 'Return tag', 'Whose tag is back?');
    if (t == null || !context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Tag ${t.tagNo} back from ${t.name}?'),
        content: const Text('R100 back on their next pay. The tag can then go to someone else.', style: TextStyle(fontSize: 18)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('NO')),
          FilledButton(key: const Key('return_confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('RETURN TAG')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _send(context, store, {'action': 'return', 'employee_id': t.employeeId, 'employee_name': t.name, 'tag_no': t.tagNo}, 'Tag ${t.tagNo} returned by ${t.name}');
  }
}

Widget _field(String label, TextEditingController c, Key key, {TextInputType? keyboard, TextCapitalization caps = TextCapitalization.none, bool hide = false}) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        key: key,
        controller: c,
        keyboardType: keyboard,
        textCapitalization: caps,
        obscureText: hide,
        autocorrect: !hide,
        style: const TextStyle(fontSize: 20),
        decoration: InputDecoration(labelText: label),
      ),
    );

/// A tag number not given out now ([tags]), or why not.
String? _tagProblem(String typed, List<PickerTagRow> tags) {
  final t = normTag(typed);
  if (t == null) return 'Type the number written on the tag';
  final out = tags.where((x) => x.tagNo == t).firstOrNull;
  return out == null ? null : 'Tag $t is ${out.name}\'s';
}

/// ADD NEW PICKER + TAG: full name, passport / ID number, phone number (paid
/// by ATM) and the tag's number.
class _AddPickerPage extends StatefulWidget {
  const _AddPickerPage({required this.farm, required this.ref, required this.tags});
  final RefItem farm;
  final RefData ref;
  final List<PickerTagRow> tags;
  @override
  State<_AddPickerPage> createState() => _AddPickerPageState();
}

class _AddPickerPageState extends State<_AddPickerPage> {
  final name = TextEditingController(), idNo = TextEditingController(), phone = TextEditingController(), tag = TextEditingController();

  @override
  void dispose() {
    for (final c in [name, idNo, phone, tag]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final full = name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (!full.contains(' ')) return showNeed(context, 'Type their full name: name and surname');
    final id = idNo.text.replaceAll(' ', '').toUpperCase();
    if (id.length < 5) return showNeed(context, 'Type their passport / ID number');
    final same = widget.ref.people.where((p) => (p.idOrPassport ?? '').replaceAll(' ', '').toUpperCase() == id).firstOrNull;
    if (same != null) return showNeed(context, 'That ID / passport is ${same.name}\'s: use GIVE TAG TO EMPLOYEE');
    if (phone.text.replaceAll(RegExp(r'\D'), '').length < 9) return showNeed(context, 'Type their phone number (paid by ATM)');
    final problem = _tagProblem(tag.text, widget.tags);
    if (problem != null) return showNeed(context, problem);
    Navigator.pop(context, {'full_name': full, 'id_or_passport': id, 'phone_number': phone.text.trim(), 'tag_no': normTag(tag.text)!});
  }

  @override
  Widget build(BuildContext context) => StepPage(
        task: 'Pickers',
        step: 1,
        steps: 1,
        question: 'New picker at ${widget.farm.name}',
        hint: 'Added to the employee list: ${widget.farm.name}, paid by ATM. R100 tag deposit off the first pay. A tag already out this season is refused.',
        onBack: () => Navigator.of(context).pop(),
        onNext: _save,
        nextLabel: 'SAVE PICKER',
        nextIcon: Icons.check,
        child: ListView(children: [
          _field('Full name *', name, const Key('picker_name'), caps: TextCapitalization.words),
          _field('Passport / ID number *', idNo, const Key('picker_id'), keyboard: TextInputType.visiblePassword, hide: true),
          _field('Phone number * (ATM pay)', phone, const Key('picker_phone'), keyboard: TextInputType.phone),
          _field('Tag number * (written on the tag)', tag, const Key('picker_tag'), keyboard: TextInputType.number),
        ]),
      );
}

/// A tag number for someone (GIVE TAG, REPLACE A LOST TAG).
class _TagNumberPage extends StatefulWidget {
  const _TagNumberPage({required this.question, required this.tags, this.hint});
  final String question;
  final String? hint;
  final List<PickerTagRow> tags;
  @override
  State<_TagNumberPage> createState() => _TagNumberPageState();
}

class _TagNumberPageState extends State<_TagNumberPage> {
  final tag = TextEditingController();

  @override
  void dispose() {
    tag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StepPage(
        task: 'Pickers',
        step: 1,
        steps: 1,
        question: widget.question,
        hint: widget.hint ?? 'R100 tag deposit off the next pay.',
        onBack: () => Navigator.of(context).pop(),
        onNext: () {
          final problem = _tagProblem(tag.text, widget.tags);
          if (problem != null) return showNeed(context, problem);
          Navigator.pop(context, normTag(tag.text)!);
        },
        nextLabel: 'GIVE TAG',
        nextIcon: Icons.check,
        child: ListView(children: [_field('Tag number * (written on the tag)', tag, const Key('tag_number'), keyboard: TextInputType.number)]),
      );
}

/// Tap one of [items].
class _PickPage<T> extends StatelessWidget {
  const _PickPage({required this.title, required this.question, required this.items, required this.label, required this.keyOf, required this.empty});
  final String title;
  final String question;
  final List<T> items;
  final String Function(T) label;
  final String Function(T) keyOf;
  final String empty;

  @override
  Widget build(BuildContext context) => StepPage(
        task: title,
        step: 1,
        steps: 1,
        question: question,
        onBack: () => Navigator.of(context).pop(),
        child: items.isEmpty
            ? Center(child: Text(empty, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, color: NaniniColors.muted)))
            : ListView(children: [
                for (final x in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: BigChoice(key: Key(keyOf(x)), label: label(x), onTap: () => Navigator.pop(context, x)),
                  ),
              ]),
      );
}

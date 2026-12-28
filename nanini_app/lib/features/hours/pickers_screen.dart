import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/date_pick.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../core/widgets/toast.dart';
import '../../theme/nanini_theme.dart';
import '../employees/employees_models.dart';
import 'hours_data.dart';
import 'pickers_models.dart';

/// Employees > Pickers (Doornbult): the rate per kg from a date (the same
/// for all pickers), and the scale's weight_report uploaded -- matched by
/// the tag number held on that day, checked, then saved as kg picked. The
/// kg go in the payroll with the hours. Tags are given on the phones
/// (Nanini Capture > Hours > PICKERS).
class PickersScreen extends StatefulWidget {
  const PickersScreen({super.key, required this.data, required this.farm, this.pickFile, this.tags, this.rates});
  final HoursData data;
  final Farm farm;

  /// For tests: the scale sheet (file name, bytes) instead of a file picker.
  final Future<(String, Uint8List)?> Function()? pickFile;

  /// For tests: fixed tags and rates instead of the database.
  final List<PickerTag>? tags;
  final List<KgRate>? rates;

  @override
  State<PickersScreen> createState() => _PickersScreenState();
}

class _PickersScreenState extends State<PickersScreen> {
  late List<PickerTag>? tags = widget.tags;
  late List<KgRate>? rates = widget.rates;
  final _subs = <StreamSubscription<Object?>>[];
  Object? error;

  /// The uploaded sheet, matched; null until one is uploaded.
  String? fileName;
  List<ScaleMatch>? matched;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    final repo = widget.data.repo;
    if (widget.tags == null) _subs.add(repo.watchPickerTags().listen((v) => setState(() => tags = v), onError: (Object e) => setState(() => error = e)));
    if (widget.rates == null) _subs.add(repo.watchKgRates().listen((v) => setState(() => rates = v), onError: (Object e) => setState(() => error = e)));
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  List<KgRate> get _rates => [for (final r in rates ?? const <KgRate>[]) if (r.farmId == widget.farm.id) r]..sort((a, b) => a.fromDate.compareTo(b.fromDate));

  String _name(String? id) => widget.data.employees?.where((e) => e.id == id).firstOrNull?.displayName ?? '';

  String _day(String d) {
    final p = parseDateStr(d);
    return p == null ? d : '${p.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][p.month - 1]}';
  }

  Future<void> _newRate() async {
    final rate = TextEditingController();
    var from = DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('New rate from a date'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            OutlinedButton.icon(
              key: const Key('kg_rate_from'),
              icon: const Icon(Icons.event),
              label: Text('From ${fmtDateDisplay(toDateStr(from))}'),
              onPressed: () async {
                final d = await pickDate(ctx, initialDate: from, firstDate: DateTime(2020), lastDate: DateTime(2100), helpText: 'Rate from');
                if (d != null) setLocal(() => from = d);
              },
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('kg_rate_value'),
              controller: rate,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Rate per kg (R)', prefixText: 'R '),
            ),
            const SizedBox(height: 8),
            const Text('The same for all pickers, from that day on. The same day typed again: replaced.', style: TextStyle(color: NaniniColors.muted)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(key: const Key('kg_rate_save'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Save rate')),
          ],
        ),
      ),
    );
    final value = double.tryParse(rate.text.trim().replaceAll(',', '.'));
    rate.dispose();
    if (ok != true || !mounted) return;
    if (value == null || value <= 0) return showToast(context, 'Type the rate per kg', isError: true);
    try {
      await widget.data.repo.saveKgRate(farmId: widget.farm.id, fromDate: toDateStr(from), ratePerKg: value);
      if (mounted) showToast(context, 'R${value.toStringAsFixed(2)}/kg from ${fmtDateDisplay(toDateStr(from))}');
    } catch (e) {
      if (mounted) showToast(context, 'Not saved: $e', isError: true);
    }
  }

  Future<(String, Uint8List)?> _pick() async {
    if (widget.pickFile != null) return widget.pickFile!();
    final f = (await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['xlsx'], withData: true))?.files.firstOrNull;
    return f?.bytes == null ? null : (f!.name, f.bytes!);
  }

  Future<void> _upload() async {
    if (tags == null || rates == null || widget.data.kgEntries == null) return showToast(context, 'Still loading -- try again in a moment.');
    final f = await _pick();
    if (f == null || !mounted) return;
    final List<ScaleRow> rows;
    try {
      rows = parseScaleXlsx(f.$2);
    } on ScaleSheetError catch (e) {
      return showToast(context, '${f.$1}: $e', isError: true);
    }
    if (rows.isEmpty) return showToast(context, '${f.$1}: no rows', isError: true);
    final m = matchScaleRows(rows: rows, farmId: widget.farm.id, tags: tags!, rates: rates!, saved: widget.data.kgEntries!, dayLabel: _day);
    // The ones that can't be saved first, so they're seen.
    final sorted = [...m.where((x) => !x.ok), ...m.where((x) => x.ok)];
    setState(() {
      fileName = f.$1;
      matched = sorted;
    });
  }

  Future<void> _save() async {
    final m = matched;
    if (m == null) return;
    final ok = m.where((x) => x.ok).toList();
    if (ok.isEmpty) return showToast(context, 'Nothing to save: every row is in red.', isError: true);
    final bad = m.length - ok.length;
    if (bad > 0) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('$bad ${bad == 1 ? 'row' : 'rows'} can\'t be saved'),
          content: Text('In red at the top. Save the other ${ok.length}? The red ones can be saved later: give the tag on a phone (or add the rate) and upload the sheet again -- the saved rows are then refused.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(key: const Key('scale_save_confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text('Save ${ok.length}')),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => saving = true);
    try {
      await widget.data.repo.saveScaleKg(farmId: widget.farm.id, fileName: fileName ?? '', rows: ok);
      if (!mounted) return;
      final kg = ok.fold<double>(0, (s, x) => s + x.row.kg);
      showToast(context, '${ok.length} rows saved: ${kg.toStringAsFixed(1)} kg, ${fmtRCents(ok.fold<double>(0, (s, x) => s + x.pay))}');
      setState(() {
        matched = null;
        fileName = null;
      });
    } catch (e) {
      if (mounted) showToast(context, 'Not saved: $e', isError: true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final m = matched;
    const head = TextStyle(fontWeight: FontWeight.w700);
    Widget cell(String s, {TextStyle? style, int flex = 1}) => Expanded(flex: flex, child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4), child: Text(s, style: style)));
    Widget row(List<Widget> cells) => Container(
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: NaniniColors.line))),
          child: Row(children: cells),
        );
    return Scaffold(
      appBar: NaniniAppBar(title: 'Pickers -- ${widget.farm.name}'),
      body: error != null
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Could not load the tags and kg rates (run docs/sql/pickers_kg.sql in Supabase): $error', style: const TextStyle(color: NaniniColors.red)),
            )
          : ListView(padding: const EdgeInsets.all(16), children: [
              Text('Kg rate (same for all pickers)', style: t.titleMedium),
              const SizedBox(height: 6),
              row([cell('From', style: head), cell('Rate', style: head)]),
              if (rates == null) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
              if (rates != null && _rates.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No rate yet.', style: TextStyle(color: NaniniColors.muted))),
              for (final r in _rates) row([cell(fmtDateDisplay(r.fromDate)), cell('${fmtRCents(r.ratePerKg)}/kg')]),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(key: const Key('kg_rate_new'), icon: const Icon(Icons.add), label: const Text('New rate from a date'), onPressed: () => runOnce('pickers.rate', _newRate)),
              ),
              const SizedBox(height: 24),
              Text('Scale sheets', style: t.titleMedium),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(key: const Key('scale_upload'), icon: const Icon(Icons.upload_file), label: const Text('Upload scale sheet (Excel)'), onPressed: () => runOnce('pickers.upload', _upload)),
              ),
              const SizedBox(height: 6),
              const Text("The scale's weight_report: date, block, chip, tag no. (attendee_ref), name, kg. Matched by tag number on that day. Then a check before saving:",
                  style: TextStyle(color: NaniniColors.muted)),
              if (m != null) ...[
                const SizedBox(height: 8),
                Text(
                  '$fileName: ${m.length} rows, ${m.fold<double>(0, (s, x) => s + x.row.kg).toStringAsFixed(1)} kg'
                  '${m.any((x) => !x.ok) ? ' -- ${m.where((x) => !x.ok).length} can\'t be saved (in red, at the top)' : ''}'
                  ' -- pay ${fmtRCents(m.fold<double>(0, (s, x) => s + x.pay))}',
                  style: TextStyle(fontWeight: FontWeight.w700, color: m.any((x) => !x.ok) ? NaniniColors.red : NaniniColors.ink),
                ),
                const SizedBox(height: 4),
                row([
                  cell('Day', style: head),
                  cell('Chip', style: head),
                  cell('Tag', style: head),
                  cell('Picker', style: head, flex: 4),
                  cell('Kg', style: head),
                  cell('Rate', style: head),
                  cell('Pay', style: head),
                ]),
                for (final (i, x) in m.indexed)
                  KeyedSubtree(
                    key: Key('scale_row_$i'),
                    child: row([
                      cell(_day(x.row.date)),
                      cell(x.row.chip.length > 4 ? '${x.row.chip.substring(0, 4)}...' : x.row.chip),
                      cell(x.tagNo ?? x.row.tagRef),
                      x.ok ? cell(_name(x.employeeId), flex: 4) : cell(x.problem!, flex: 4, style: const TextStyle(color: NaniniColors.red, fontWeight: FontWeight.w700)),
                      cell(x.row.kg.toStringAsFixed(2)),
                      cell(x.ok ? fmtRCents(x.rate) : ''),
                      cell(x.ok ? fmtRCents(x.pay) : ''),
                    ]),
                  ),
                const SizedBox(height: 12),
                Row(children: [
                  FilledButton(key: const Key('scale_save'), onPressed: saving ? null : () => runOnce('pickers.save', _save), child: const Text('Save kg')),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('The kg go in the payroll with the hours: a day can have both. A sheet loaded twice is refused.', style: TextStyle(color: NaniniColors.muted))),
                ]),
              ],
            ]),
    );
  }
}

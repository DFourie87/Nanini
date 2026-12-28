import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'hours_models.dart';

// Picking paid per kg (docs/sql/pickers_kg.sql): pickers' tags, the rate
// per kg from a date, and the scale's weight_report sheet.

/// The picking farm: Hours > PICKERS (phone) and Employees > Pickers (hub).
bool farmPicks(String farmName) => farmName.toLowerCase().contains('doornbult');

/// A tag number as the scale has it: digits, no leading zeros ("007" -> "7").
String? normTag(String s) {
  var t = s.trim();
  // A number cell read as "26.0".
  if (RegExp(r'^\d+\.0+$').hasMatch(t)) t = t.substring(0, t.indexOf('.'));
  if (!RegExp(r'^\d{1,6}$').hasMatch(t)) return null;
  return int.parse(t).toString();
}

/// The last day of the picking season [day] (yyyy-MM-dd) falls in: 31 May
/// (from June: next year's).
String pickerSeasonEnd(String day) {
  final y = int.parse(day.substring(0, 4));
  final m = int.parse(day.substring(5, 7));
  return '${m > 5 ? y + 1 : y}-05-31';
}

/// A picker's tag: theirs from [givenOn] to [endedOn] (open: still theirs,
/// up to the season's end).
class PickerTag {
  PickerTag({required this.id, required this.farmId, required this.tagNo, required this.employeeId, required this.givenOn, this.endedOn, this.endReason});
  final String id;
  final String farmId;
  final String tagNo;
  final String employeeId;
  final String givenOn;
  final String? endedOn;
  final String? endReason;

  factory PickerTag.fromJson(Map<String, dynamic> j) => PickerTag(
        id: j['id'] as String,
        farmId: j['farm_id'] as String,
        tagNo: '${j['tag_no']}',
        employeeId: j['employee_id'] as String,
        givenOn: '${j['given_on']}'.substring(0, 10),
        endedOn: j['ended_on'] == null ? null : '${j['ended_on']}'.substring(0, 10),
        endReason: j['end_reason'] as String?,
      );

  /// Theirs on [day] (yyyy-MM-dd).
  bool heldOn(String day) {
    final end = endedOn ?? pickerSeasonEnd(givenOn);
    return givenOn.compareTo(day) <= 0 && end.compareTo(day) >= 0;
  }
}

/// The rate per kg from [fromDate] (the same for all pickers on the farm).
class KgRate {
  KgRate({required this.id, required this.farmId, required this.fromDate, required this.ratePerKg});
  final String id;
  final String farmId;
  final String fromDate;
  final double ratePerKg;

  factory KgRate.fromJson(Map<String, dynamic> j) => KgRate(
        id: j['id'] as String,
        farmId: j['farm_id'] as String,
        fromDate: '${j['from_date']}'.substring(0, 10),
        ratePerKg: (j['rate_per_kg'] as num).toDouble(),
      );
}

/// [farmId]'s rate on [day]: the latest from that day or before.
KgRate? kgRateOn(List<KgRate> rates, String farmId, String day) {
  KgRate? best;
  for (final r in rates) {
    if (r.farmId != farmId || r.fromDate.compareTo(day) > 0) continue;
    if (best == null || r.fromDate.compareTo(best.fromDate) > 0) best = r;
  }
  return best;
}

/// One row of the scale's weight_report: a chip (tag) weighed on a day.
class ScaleRow {
  ScaleRow({required this.date, required this.block, required this.activity, required this.chip, required this.tagRef, required this.name, required this.kg, this.crates});
  final String date;
  final String block;
  final String activity;
  final String chip;

  /// attendee_ref: the number written on the tag.
  final String tagRef;

  /// attendee_name as the scale has it (name, surname, phone).
  final String name;
  final double kg;
  final int? crates;
}

/// The scale's sheet could not be read.
class ScaleSheetError implements Exception {
  ScaleSheetError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The rows of the scale's weight_report in an .xlsx ([bytes]): the sheet
/// with the columns date, attendee_ref and weight_total (also block,
/// activity, attendee_rfid, attendee_name, units). Read here, not with the
/// excel package: it fails on this workbook's styles.
List<ScaleRow> parseScaleXlsx(Uint8List bytes) {
  final Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw ScaleSheetError('Not an Excel (.xlsx) file');
  }
  XmlDocument? doc(String path) {
    final f = zip.findFile(path);
    return f == null ? null : XmlDocument.parse(utf8.decode(f.content as List<int>));
  }

  final shared = <String>[
    for (final si in doc('xl/sharedStrings.xml')?.findAllElements('si') ?? const <XmlElement>[]) si.findAllElements('t').map((t) => t.innerText).join(),
  ];
  final rels = {
    for (final r in doc('xl/_rels/workbook.xml.rels')?.findAllElements('Relationship') ?? const <XmlElement>[]) r.getAttribute('Id'): r.getAttribute('Target'),
  };
  final sheets = [
    for (final s in doc('xl/workbook.xml')?.findAllElements('sheet') ?? const <XmlElement>[])
      if (rels[s.getAttribute('r:id') ?? s.attributes.where((a) => a.localName == 'id').firstOrNull?.value] case final String target)
        target.startsWith('/') ? target.substring(1) : 'xl/$target',
  ];

  int col(String ref) {
    var n = 0;
    for (final c in ref.codeUnits) {
      if (c < 65 || c > 90) break;
      n = n * 26 + (c - 64);
    }
    return n - 1;
  }

  String cellText(XmlElement c) {
    final t = c.getAttribute('t');
    if (t == 'inlineStr') return c.findAllElements('t').map((x) => x.innerText).join();
    final v = c.getElement('v')?.innerText ?? '';
    if (t == 's') {
      final i = int.tryParse(v);
      return i != null && i >= 0 && i < shared.length ? shared[i] : '';
    }
    return v;
  }

  for (final path in sheets) {
    final sheet = doc(path);
    if (sheet == null) continue;
    final rows = <List<String>>[];
    for (final r in sheet.findAllElements('row')) {
      final cells = <String>[];
      for (final c in r.findElements('c')) {
        final i = col(c.getAttribute('r') ?? '');
        final at = i < 0 ? cells.length : i;
        while (cells.length < at) {
          cells.add('');
        }
        if (cells.length == at) cells.add(cellText(c).trim());
      }
      rows.add(cells);
    }
    if (rows.isEmpty) continue;
    final head = [for (final h in rows.first) h.toLowerCase()];
    final iDate = head.indexOf('date'), iRef = head.indexOf('attendee_ref'), iKg = head.indexOf('weight_total');
    if (iDate < 0 || iRef < 0 || iKg < 0) continue;
    String at(List<String> r, String name) {
      final i = head.indexOf(name);
      return i >= 0 && i < r.length ? r[i] : '';
    }

    final out = <ScaleRow>[];
    for (final (n, r) in rows.skip(1).indexed) {
      if (r.every((c) => c.isEmpty)) continue;
      final date = _scaleDate(at(r, 'date'));
      final kg = double.tryParse(at(r, 'weight_total').replaceAll(',', '.'));
      if (date == null || kg == null) throw ScaleSheetError('Row ${n + 2}: the date or the kg can\'t be read');
      out.add(ScaleRow(
        date: date,
        block: at(r, 'block'),
        activity: at(r, 'activity'),
        chip: at(r, 'attendee_rfid'),
        tagRef: at(r, 'attendee_ref'),
        name: at(r, 'attendee_name'),
        kg: kg,
        crates: double.tryParse(at(r, 'units'))?.round(),
      ));
    }
    return out;
  }
  throw ScaleSheetError('No weight_report sheet in it (columns date, attendee_ref, weight_total)');
}

/// An Excel day number (46119), or 2026-04-07 / 07/04/2026, as yyyy-MM-dd.
String? _scaleDate(String s) {
  String iso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final serial = double.tryParse(s);
  if (serial != null && serial > 20000 && serial < 80000) return iso(DateTime.utc(1899, 12, 30).add(Duration(days: serial.floor())));
  final isoMatch = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})').firstMatch(s);
  if (isoMatch != null) return iso(DateTime.utc(int.parse(isoMatch[1]!), int.parse(isoMatch[2]!), int.parse(isoMatch[3]!)));
  final dmy = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})').firstMatch(s);
  if (dmy != null) return iso(DateTime.utc(int.parse(dmy[3]!), int.parse(dmy[2]!), int.parse(dmy[1]!)));
  return null;
}

/// A scale row matched to its picker and that day's rate, or why it can't be
/// saved ([problem]).
class ScaleMatch {
  ScaleMatch({required this.row, this.tagNo, this.employeeId, this.rate, this.problem});
  final ScaleRow row;
  final String? tagNo;
  final String? employeeId;
  final double? rate;
  final String? problem;
  bool get ok => problem == null;
  double get pay => ok ? double.parse((row.kg * rate!).toStringAsFixed(2)) : 0;
}

/// [rows] matched by the tag number held on that day on [farmId]: the
/// picker and the rate per kg then. A tag no one had, no rate yet, or a day
/// already saved for that tag (the sheet loaded before) is a [ScaleMatch.problem].
List<ScaleMatch> matchScaleRows({
  required List<ScaleRow> rows,
  required String farmId,
  required List<PickerTag> tags,
  required List<KgRate> rates,
  required List<KgEntry> saved,
  String Function(String day)? dayLabel,
}) {
  String label(String d) => dayLabel?.call(d) ?? d;
  final done = {for (final k in saved) if (k.farmId == farmId && k.tagNo != null) '${k.date}|${k.tagNo}'};
  return [
    for (final r in rows)
      () {
        final tag = normTag(r.tagRef);
        if (tag == null) return ScaleMatch(row: r, problem: 'No tag number on this row');
        final holder = tags.where((t) => t.farmId == farmId && t.tagNo == tag && t.heldOn(r.date)).firstOrNull;
        if (holder == null) return ScaleMatch(row: r, tagNo: tag, problem: 'Tag $tag not given to anyone on ${label(r.date)}');
        if (done.contains('${r.date}|$tag')) return ScaleMatch(row: r, tagNo: tag, employeeId: holder.employeeId, problem: 'Already saved (this sheet was loaded before)');
        final rate = kgRateOn(rates, farmId, r.date);
        if (rate == null) return ScaleMatch(row: r, tagNo: tag, employeeId: holder.employeeId, problem: 'No kg rate from ${label(r.date)} or before');
        return ScaleMatch(row: r, tagNo: tag, employeeId: holder.employeeId, rate: rate.ratePerKg);
      }(),
  ];
}

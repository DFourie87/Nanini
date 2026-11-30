import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../theme/nanini_theme.dart';
import 'game_breeding_models.dart';

/// Each measurement's line on the graph, in the order of the sheet.
const kGrowthSeries = <(String, Color)>[
  ('RW', NaniniColors.green),
  ('Tip-Tip', NaniniColors.amber),
  ('Inner Tip-Tip', NaniniColors.rustDark),
  ('Boss L', NaniniColors.muted),
  ('Boss R', NaniniColors.ink),
  ('SCI', NaniniColors.rust),
];

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A date as a year with its part gone: 1 Jul 2026 -> 2026.5.
double growthX(String date) {
  final d = DateTime.parse(date);
  final start = DateTime(d.year), end = DateTime(d.year + 1);
  return d.year + d.difference(start).inDays / end.difference(start).inDays;
}

String _xLabel(double x) {
  final year = x.floor();
  final month = ((x - year) * 12).floor().clamp(0, 11);
  return "${_months[month]} '${(year % 100).toString().padLeft(2, '0')}";
}

/// An animal's horn growth: a line per measurement (inches) over time, and
/// every measurement below it, newest first. [onDelete]: a delete button on each.
class GameGrowth extends StatelessWidget {
  const GameGrowth({super.key, required this.measurements, this.onDelete});
  final List<GameMeasurement> measurements;
  final void Function(GameMeasurement)? onDelete;

  @override
  Widget build(BuildContext context) {
    final list = [...measurements]..sort((a, b) => a.date.compareTo(b.date));
    if (list.isEmpty) return const Text('No measurements yet.', style: TextStyle(color: NaniniColors.muted));
    final series = [
      for (final (name, color) in kGrowthSeries)
        if (list.any((m) => m.values.any((v) => v.$1 == name)))
          (name, color, [for (final m in list) for (final v in m.values) if (v.$1 == name) FlSpot(growthX(m.date), v.$2)]),
    ];
    final xs = [for (final m in list) growthX(m.date)];
    var minX = xs.reduce((a, b) => a < b ? a : b), maxX = xs.reduce((a, b) => a > b ? a : b);
    if (maxX - minX < 0.25) {
      minX -= 0.25;
      maxX += 0.25;
    }
    final interval = ((maxX - minX) / 4).clamp(1 / 12, 100.0);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 220,
        child: LineChart(LineChartData(
          minX: minX,
          maxX: maxX,
          minY: 0,
          gridData: const FlGridData(drawVerticalLine: false),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 34)),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                interval: interval,
                getTitlesWidget: (v, meta) => v == meta.min || v == meta.max
                    ? const SizedBox.shrink()
                    : Text(_xLabel(v), style: const TextStyle(fontSize: 10, color: NaniniColors.muted)),
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipItems: (spots) => [
                for (final s in spots)
                  LineTooltipItem('${series[s.barIndex].$1}: ${series[s.barIndex].$1 == 'SCI' ? s.y.toStringAsFixed(2) : fmtInches(s.y)}',
                      TextStyle(color: series[s.barIndex].$2 == NaniniColors.ink ? NaniniColors.paper : series[s.barIndex].$2, fontSize: 12)),
              ],
            ),
          ),
          lineBarsData: [
            for (final (_, color, spots) in series)
              LineChartBarData(spots: spots, color: color, barWidth: 2.5, dotData: const FlDotData(show: true)),
          ],
        )),
      ),
      const SizedBox(height: 6),
      Wrap(spacing: 12, runSpacing: 4, children: [
        for (final (name, color, _) in series)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Text(name, style: const TextStyle(fontSize: 12)),
          ]),
      ]),
      const SizedBox(height: 8),
      for (final m in list.reversed)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(fmtDateDisplay(m.date), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text([
            for (final (name, v) in m.values) '$name ${name == 'SCI' ? (m.sciText ?? v.toString()) : fmtInches(v)}',
            if ((m.notes ?? '').isNotEmpty) m.notes!,
          ].join(' · ')),
          trailing: onDelete == null || m.id == null
              ? null
              : IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Delete this measurement', onPressed: () => onDelete!(m)),
        ),
    ]);
  }
}

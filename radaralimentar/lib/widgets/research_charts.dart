import 'dart:math' as math;

import 'package:flutter/material.dart';

class ChartSlice {
  const ChartSlice({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;
}

const List<Color> kResearchChartPalette = [
  Color(0xFF2E7D32),
  Color(0xFF1565C0),
  Color(0xFFEF6C00),
  Color(0xFF6A1B9A),
  Color(0xFF00838F),
  Color(0xFFC62828),
  Color(0xFFAD1457),
  Color(0xFF4E342E),
  Color(0xFF37474F),
  Color(0xFF558B2F),
];

/// Card de gráfico de rosca (Donut) pronto para visualização e exportação em PNG.
class DonutChartCard extends StatelessWidget {
  const DonutChartCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.slices,
    this.repaintKey,
    this.onExportPng,
  });

  final String title;
  final String? subtitle;
  final List<ChartSlice> slices;
  final GlobalKey? repaintKey;
  final VoidCallback? onExportPng;

  @override
  Widget build(BuildContext context) {
    final total = slices.fold<double>(0, (sum, s) => sum + s.value);

    return _ExportableChartShell(
      title: title,
      subtitle: subtitle,
      repaintKey: repaintKey,
      onExportPng: onExportPng,
      child: total <= 0
          ? const _EmptyChartPlaceholder()
          : LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 340;
                final donut = SizedBox(
                  width: 146,
                  height: 146,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CustomPaint(
                        size: const Size(146, 146),
                        painter: _DonutPainter(slices: slices, total: total),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            total.toInt().toString(),
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1F2937),
                            ),
                          ),
                          Text(
                            total == 1 ? 'registro' : 'registros',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );

                final legend = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final slice in slices) ...[
                      if (slice.value > 0) ...[
                        Row(
                          children: [
                            Container(
                              width: 11,
                              height: 11,
                              decoration: BoxDecoration(
                                color: slice.color,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                slice.label,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1F2937),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${slice.value.toInt()} (${(slice.value / total * 100).toStringAsFixed(1)}%)',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey.shade800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ],
                );

                if (isCompact) {
                  return Column(
                    children: [
                      donut,
                      const SizedBox(height: 14),
                      legend,
                    ],
                  );
                }

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    donut,
                    const SizedBox(width: 18),
                    Expanded(child: legend),
                  ],
                );
              },
            ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter({
    required this.slices,
    required this.total,
  });

  final List<ChartSlice> slices;
  final double total;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 12;
    const strokeWidth = 24.0;
    final rect = Rect.fromCircle(center: center, radius: radius);

    var startAngle = -math.pi / 2;
    for (final slice in slices) {
      if (slice.value <= 0) continue;
      final sweep = (slice.value / total) * math.pi * 2;
      final paint = Paint()
        ..color = slice.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt;

      canvas.drawArc(
        rect,
        startAngle,
        sweep > 0.04 ? sweep - 0.025 : sweep,
        false,
        paint,
      );
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) {
    return oldDelegate.slices != slices || oldDelegate.total != total;
  }
}

/// Card de gráfico de barras horizontais com contagens e percentuais (ideal para pesquisa e PNG).
class HorizontalBarChartCard extends StatelessWidget {
  const HorizontalBarChartCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.bars,
    this.repaintKey,
    this.onExportPng,
  });

  final String title;
  final String? subtitle;
  final List<ChartSlice> bars;
  final GlobalKey? repaintKey;
  final VoidCallback? onExportPng;

  @override
  Widget build(BuildContext context) {
    final total = bars.fold<double>(0, (sum, b) => sum + b.value);
    final maxValue = bars.fold<double>(
      0,
      (maxVal, b) => b.value > maxVal ? b.value : maxVal,
    );

    return _ExportableChartShell(
      title: title,
      subtitle: subtitle,
      repaintKey: repaintKey,
      onExportPng: onExportPng,
      child: total <= 0
          ? const _EmptyChartPlaceholder()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < bars.length; i++) ...[
                  _HorizontalBarRow(
                    slice: bars[i],
                    maxValue: maxValue,
                    total: total,
                  ),
                  if (i < bars.length - 1) const SizedBox(height: 10),
                ],
              ],
            ),
    );
  }
}

class _HorizontalBarRow extends StatelessWidget {
  const _HorizontalBarRow({
    required this.slice,
    required this.maxValue,
    required this.total,
  });

  final ChartSlice slice;
  final double maxValue;
  final double total;

  @override
  Widget build(BuildContext context) {
    final ratio = maxValue > 0 ? (slice.value / maxValue).clamp(0.0, 1.0) : 0.0;
    final pct = total > 0 ? (slice.value / total * 100) : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                slice.label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1F2937),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${slice.value.toInt()} (${pct.toStringAsFixed(1)}%)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: slice.color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 12,
            child: Stack(
              children: [
                Container(
                  width: double.infinity,
                  color: Colors.grey.shade200,
                ),
                FractionallySizedBox(
                  widthFactor: ratio,
                  child: Container(
                    decoration: BoxDecoration(
                      color: slice.color,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ExportableChartShell extends StatelessWidget {
  const _ExportableChartShell({
    required this.title,
    this.subtitle,
    required this.child,
    this.repaintKey,
    this.onExportPng,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final GlobalKey? repaintKey;
  final VoidCallback? onExportPng;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF111827),
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (onExportPng != null)
                IconButton(
                  tooltip: 'Exportar gráfico como imagem (PNG)',
                  icon: const Icon(Icons.image_outlined, size: 19),
                  color: const Color(0xFF1565C0),
                  visualDensity: VisualDensity.compact,
                  onPressed: onExportPng,
                ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );

    if (repaintKey != null) {
      return RepaintBoundary(
        key: repaintKey,
        child: content,
      );
    }
    return content;
  }
}

class _EmptyChartPlaceholder extends StatelessWidget {
  const _EmptyChartPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Text(
          'Sem dados suficientes para exibir o gráfico.',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
        ),
      ),
    );
  }
}

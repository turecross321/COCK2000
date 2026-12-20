import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/diagnostic_models.dart';
import '../../theme/workshop_theme.dart';

/// Scale mode for multi-channel oscilloscope plotting.
enum OscilloscopeScaleMode {
  /// Each channel scales to its own observed min/max range in the visible buffer.
  autoScale,

  /// Each channel is normalized to 0-100% using its PID `minValue..maxValue` range.
  normalizedPercent,
}

/// Pre-allocated fixed-capacity ring buffer backed by [Float64List] & [Int64List].
/// Zero heap allocation per sample push and zero GC churn during 60/120fps repaints.
class OscilloscopeRingBuffer extends ChangeNotifier {
  final int capacity;
  final int maxChannels;

  late final Int64List _timestampsMs;
  late final List<Float64List> _channelValues;
  final List<String> _channelIds = <String>[];

  int _head = 0; // next write index
  int _count = 0; // number of valid samples (<= capacity)
  int _lastIngestedTimestampMs = -1;

  OscilloscopeRingBuffer({
    this.capacity = 1800,
    this.maxChannels = 8,
  }) {
    _timestampsMs = Int64List(capacity);
    _channelValues = List<Float64List>.generate(
      maxChannels,
      (_) => Float64List(capacity),
      growable: false,
    );
  }

  int get count => _count;
  bool get isEmpty => _count == 0;
  List<String> get channelIds => List<String>.unmodifiable(_channelIds);

  /// Synchronizes active channel IDs (up to [maxChannels]).
  void syncChannels(List<LivePid> channels) {
    final nextIds = channels
        .take(maxChannels)
        .map((p) => p.id)
        .toList(growable: false);

    bool changed = nextIds.length != _channelIds.length;
    if (!changed) {
      for (int i = 0; i < nextIds.length; i++) {
        if (nextIds[i] != _channelIds[i]) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return;

    // Remap existing channel slots without reallocating buffers.
    final oldIndexById = <String, int>{};
    for (int i = 0; i < _channelIds.length; i++) {
      oldIndexById[_channelIds[i]] = i;
    }

    // Copy preserved data into temporary snapshot only when channel set changes.
    final preserved = <int, Float64List>{};
    for (int newIdx = 0; newIdx < nextIds.length; newIdx++) {
      final oldIdx = oldIndexById[nextIds[newIdx]];
      if (oldIdx != null && oldIdx != newIdx) {
        preserved[newIdx] = Float64List.fromList(_channelValues[oldIdx]);
      }
    }

    for (int newIdx = 0; newIdx < nextIds.length; newIdx++) {
      final oldIdx = oldIndexById[nextIds[newIdx]];
      if (oldIdx == null) {
        _channelValues[newIdx].fillRange(0, capacity, double.nan);
      } else if (preserved.containsKey(newIdx)) {
        _channelValues[newIdx].setAll(0, preserved[newIdx]!);
      }
    }

    _channelIds
      ..clear()
      ..addAll(nextIds);
    notifyListeners();
  }

  /// Appends a single timestamped sample in O(channels) with zero heap allocations.
  void pushSample(LiveSample sample) {
    final ts = sample.timestamp.millisecondsSinceEpoch;
    if (ts == _lastIngestedTimestampMs && _count > 0) {
      final lastSlot = (_head - 1 + capacity) % capacity;
      for (int c = 0; c < _channelIds.length; c++) {
        final v = sample.values[_channelIds[c]];
        if (v != null) _channelValues[c][lastSlot] = v;
      }
      notifyListeners();
      return;
    }

    _timestampsMs[_head] = ts;
    for (int c = 0; c < _channelIds.length; c++) {
      final v = sample.values[_channelIds[c]];
      _channelValues[c][_head] = v ?? double.nan;
    }

    _head = (_head + 1) % capacity;
    if (_count < capacity) {
      _count++;
    }
    _lastIngestedTimestampMs = ts;
    notifyListeners();
  }

  /// Ingests only new samples from an external append-only sample list.
  void ingestDelta(List<LiveSample> samples) {
    if (samples.isEmpty || _channelIds.isEmpty) return;

    final newestTs = samples.last.timestamp.millisecondsSinceEpoch;
    if (newestTs <= _lastIngestedTimestampMs && _count > 0) return;

    int startIdx = samples.length - 1;
    while (startIdx > 0 &&
        samples[startIdx - 1].timestamp.millisecondsSinceEpoch >
            _lastIngestedTimestampMs) {
      startIdx--;
    }

    if (samples.length - startIdx > capacity) {
      startIdx = samples.length - capacity;
    }

    for (int i = startIdx; i < samples.length; i++) {
      final sample = samples[i];
      final ts = sample.timestamp.millisecondsSinceEpoch;
      if (ts <= _lastIngestedTimestampMs && _count > 0) continue;

      _timestampsMs[_head] = ts;
      for (int c = 0; c < _channelIds.length; c++) {
        final v = sample.values[_channelIds[c]];
        _channelValues[c][_head] = v ?? double.nan;
      }

      _head = (_head + 1) % capacity;
      if (_count < capacity) {
        _count++;
      }
      _lastIngestedTimestampMs = ts;
    }
    notifyListeners();
  }

  /// Clears all samples without freeing backing typed arrays.
  void clear() {
    _head = 0;
    _count = 0;
    _lastIngestedTimestampMs = -1;
    for (int c = 0; c < maxChannels; c++) {
      _channelValues[c].fillRange(0, capacity, double.nan);
    }
    notifyListeners();
  }

  /// Logical index `0` is oldest valid sample; `count - 1` is newest.
  @pragma('vm:prefer-inline')
  int _physicalIndex(int logicalIndex) {
    final start = (_head - _count + capacity) % capacity;
    return (start + logicalIndex) % capacity;
  }

  @pragma('vm:prefer-inline')
  int timestampAt(int logicalIndex) => _timestampsMs[_physicalIndex(logicalIndex)];

  @pragma('vm:prefer-inline')
  double valueAt(int channelIndex, int logicalIndex) =>
      _channelValues[channelIndex][_physicalIndex(logicalIndex)];

  /// Generates RFC-4180 CSV text for all buffered samples.
  String exportCsv(List<LivePid> channels) {
    final active = channels.take(maxChannels).toList(growable: false);
    final sb = StringBuffer();
    sb.write('timestamp_iso,elapsed_s');
    for (final ch in active) {
      final safeName = ch.name.replaceAll(',', ';');
      final unitPart = ch.unit.isNotEmpty ? ' (${ch.unit})' : '';
      sb.write(',$safeName$unitPart');
    }
    sb.writeln();

    if (_count == 0) return sb.toString();
    final t0 = timestampAt(0);
    for (int i = 0; i < _count; i++) {
      final tsMs = timestampAt(i);
      final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
      final elapsedS = (tsMs - t0) / 1000.0;
      sb.write('${dt.toIso8601String()},${elapsedS.toStringAsFixed(3)}');
      for (int c = 0; c < active.length && c < _channelIds.length; c++) {
        final v = valueAt(c, i);
        if (v.isNaN) {
          sb.write(',');
        } else {
          sb.write(',${v.toStringAsFixed(3)}');
        }
      }
      sb.writeln();
    }
    return sb.toString();
  }
}

/// High-performance 60/120fps multi-channel automotive oscilloscope widget.
class OscilloscopeWidget extends StatefulWidget {
  /// Up to 8 channels to plot simultaneously.
  final List<LivePid> channels;

  /// Streamed historical/live samples to ingest into the zero-GC ring buffer.
  final List<LiveSample> samples;

  /// Optional external ring buffer (if caller wants to push directly).
  final OscilloscopeRingBuffer? controller;

  /// Plot canvas height.
  final double height;

  /// Maximum ring buffer capacity (samples).
  final int maxCapacity;

  /// Optional callback when user taps "CSV".
  final ValueChanged<String>? onExportCsv;

  /// Colorblind-safe categorical palette for up to 8 channels.
  static const List<Color> channelColors = <Color>[
    Color(0xFF06B6D4), // Cyan
    Color(0xFFF59E0B), // Amber
    Color(0xFF22C55E), // Emerald
    Color(0xFFEC4899), // Magenta
    Color(0xFF3B82F6), // Cobalt
    Color(0xFFF97316), // Coral
    Color(0xFF84CC16), // Lime
    Color(0xFFA855F7), // Violet
  ];

  static Color colorForIndex(int index) =>
      channelColors[index % channelColors.length];

  const OscilloscopeWidget({
    super.key,
    required this.channels,
    required this.samples,
    this.controller,
    this.height = 220,
    this.maxCapacity = 1800,
    this.onExportCsv,
  });

  @override
  State<OscilloscopeWidget> createState() => _OscilloscopeWidgetState();
}

class _OscilloscopeWidgetState extends State<OscilloscopeWidget> {
  late OscilloscopeRingBuffer _buffer;
  bool _ownsBuffer = false;

  bool _paused = false;
  OscilloscopeScaleMode _scaleMode = OscilloscopeScaleMode.normalizedPercent;

  /// Normalized horizontal cursor position in `[0.0, 1.0]`, or `null` when hidden.
  double? _cursorFraction;

  @override
  void initState() {
    super.initState();
    if (widget.controller != null) {
      _buffer = widget.controller!;
      _ownsBuffer = false;
    } else {
      _buffer = OscilloscopeRingBuffer(capacity: widget.maxCapacity);
      _ownsBuffer = true;
    }
    _buffer.syncChannels(widget.channels);
    _buffer.ingestDelta(widget.samples);
  }

  @override
  void didUpdateWidget(covariant OscilloscopeWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      if (_ownsBuffer) {
        _buffer.dispose();
      }
      if (widget.controller != null) {
        _buffer = widget.controller!;
        _ownsBuffer = false;
      } else {
        _buffer = OscilloscopeRingBuffer(capacity: widget.maxCapacity);
        _ownsBuffer = true;
      }
    }
    _buffer.syncChannels(widget.channels);
    if (!_paused) {
      _buffer.ingestDelta(widget.samples);
    }
  }

  @override
  void dispose() {
    if (_ownsBuffer) {
      _buffer.dispose();
    }
    super.dispose();
  }

  void _updateCursor(Offset localPosition, double plotWidth) {
    if (plotWidth <= 0 || _buffer.isEmpty) return;
    const leftPad = _OscilloscopePainter.leftAxisWidth;
    const rightPad = _OscilloscopePainter.rightPad;
    final usableWidth = plotWidth - leftPad - rightPad;
    if (usableWidth <= 0) return;
    final frac = ((localPosition.dx - leftPad) / usableWidth).clamp(0.0, 1.0);
    setState(() {
      _cursorFraction = frac;
    });
  }

  Future<void> _handleExportCsv() async {
    final csv = _buffer.exportCsv(widget.channels);
    widget.onExportCsv?.call(csv);
    await Clipboard.setData(ClipboardData(text: csv));

    if (!mounted) return;
    final lines = csv.trim().split('\n');
    final preview = lines.take(12).join('\n');
    final dataRows = math.max(0, lines.length - 1);

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final c = ctx.workshopColors;
        return AlertDialog(
          title: const Text('CSV Exported'),
          content: SizedBox(
            width: 540,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Copied $dataRows samples across ${widget.channels.take(8).length} channel(s) to clipboard.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.surfaceInset,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SelectableText(
                      preview,
                      style: monoStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeChannels = widget.channels.take(8).toList(growable: false);

    return Container(
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Minimal single-row toolbar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: _paused ? c.statusWarn : c.statusOk,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Oscilloscope',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                ListenableBuilder(
                  listenable: _buffer,
                  builder: (context, _) {
                    return Text(
                      '${activeChannels.length}/8 ch · ${_buffer.count} pts',
                      style: monoStyle(
                        fontSize: 11.5,
                        color: c.textSecondary,
                      ),
                    );
                  },
                ),
                const Spacer(),
                _ToolbarButton(
                  label: _paused ? 'Resume' : 'Pause',
                  active: _paused,
                  onTap: () {
                    setState(() {
                      _paused = !_paused;
                      if (!_paused) {
                        _buffer.ingestDelta(widget.samples);
                      }
                    });
                  },
                ),
                const SizedBox(width: 4),
                _ToolbarButton(
                  label: 'Clear',
                  onTap: () {
                    _buffer.clear();
                    setState(() => _cursorFraction = null);
                  },
                ),
                const SizedBox(width: 4),
                ListenableBuilder(
                  listenable: _buffer,
                  builder: (context, _) => _ToolbarButton(
                    label: 'CSV',
                    onTap: _buffer.isEmpty ? null : _handleExportCsv,
                  ),
                ),
                const SizedBox(width: 8),
                Container(width: 1, height: 14, color: c.borderSubtle),
                const SizedBox(width: 8),
                _ToolbarButton(
                  label: _scaleMode == OscilloscopeScaleMode.autoScale
                      ? 'Auto'
                      : '%',
                  tooltip: _scaleMode == OscilloscopeScaleMode.autoScale
                      ? 'Auto-scale per channel (tap for 0–100%)'
                      : 'Normalized 0–100% (tap for Auto)',
                  onTap: () {
                    setState(() {
                      _scaleMode = _scaleMode == OscilloscopeScaleMode.autoScale
                          ? OscilloscopeScaleMode.normalizedPercent
                          : OscilloscopeScaleMode.autoScale;
                    });
                  },
                ),
              ],
            ),
          ),

          // Quiet inline channel legend
          if (activeChannels.isNotEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.borderSubtle)),
              ),
              child: ListenableBuilder(
                listenable: _buffer,
                builder: (context, _) {
                  final cursorIdx = _resolveCursorSampleIndex();
                  return Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (int i = 0; i < activeChannels.length; i++)
                        _LegendItem(
                          pid: activeChannels[i],
                          color: OscilloscopeWidget.colorForIndex(i),
                          displayValue: cursorIdx != null &&
                                  cursorIdx < _buffer.count
                              ? _buffer.valueAt(i, cursorIdx)
                              : activeChannels[i].value,
                        ),
                      if (cursorIdx != null && cursorIdx < _buffer.count)
                        InkWell(
                          onTap: () => setState(() => _cursorFraction = null),
                          borderRadius: BorderRadius.circular(4),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Text(
                              'T=${_formatTimestamp(_buffer.timestampAt(cursorIdx))} ×',
                              style: monoStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.accentCobalt,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),

          // Plot canvas inside dedicated RepaintBoundary
          Container(
            height: widget.height,
            decoration: BoxDecoration(
              color: c.surfaceInset,
              border: Border(top: BorderSide(color: c.borderSubtle)),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(7),
              ),
            ),
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(7),
              ),
              child: activeChannels.isEmpty
                  ? Center(
                      child: Text(
                        'Pin one or more PIDs below to plot live traces.',
                        style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        return MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          onHover: (event) {
                            if (event.down) {
                              _updateCursor(
                                event.localPosition,
                                constraints.maxWidth,
                              );
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (details) => _updateCursor(
                              details.localPosition,
                              constraints.maxWidth,
                            ),
                            onHorizontalDragStart: (details) => _updateCursor(
                              details.localPosition,
                              constraints.maxWidth,
                            ),
                            onHorizontalDragUpdate: (details) => _updateCursor(
                              details.localPosition,
                              constraints.maxWidth,
                            ),
                            onDoubleTap: () =>
                                setState(() => _cursorFraction = null),
                            child: RepaintBoundary(
                              child: CustomPaint(
                                size: Size(
                                  constraints.maxWidth,
                                  widget.height,
                                ),
                                painter: _OscilloscopePainter(
                                  buffer: _buffer,
                                  channels: activeChannels,
                                  scaleMode: _scaleMode,
                                  cursorFraction: _cursorFraction,
                                  isDark: isDark,
                                  gridColor: c.borderSubtle.withValues(
                                    alpha: isDark ? 0.55 : 0.7,
                                  ),
                                  labelColor: c.textSecondary,
                                  dotInnerColor: c.surfaceInset,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  int? _resolveCursorSampleIndex() {
    if (_cursorFraction == null || _buffer.isEmpty) return null;
    return (_cursorFraction! * (_buffer.count - 1))
        .round()
        .clamp(0, _buffer.count - 1);
  }

  static String _formatTimestamp(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    final milli = dt.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$milli';
  }
}

class _ToolbarButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final String? tooltip;

  const _ToolbarButton({
    required this.label,
    required this.onTap,
    this.active = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final disabled = onTap == null;
    final child = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: disabled
                ? c.textSecondary.withValues(alpha: 0.45)
                : (active ? c.statusWarn : c.textSecondary),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: child) : child;
  }
}

class _LegendItem extends StatelessWidget {
  final LivePid pid;
  final Color color;
  final double displayValue;

  const _LegendItem({
    required this.pid,
    required this.color,
    required this.displayValue,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final valStr = displayValue.isNaN
        ? '--'
        : (displayValue.abs() >= 100
            ? displayValue.toStringAsFixed(0)
            : displayValue.toStringAsFixed(1));

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          pid.name,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$valStr ${pid.unit}'.trim(),
          style: monoStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: c.textPrimary,
          ),
        ),
      ],
    );
  }
}

/// GPU-accelerated CustomPainter reading directly from [OscilloscopeRingBuffer].
class _OscilloscopePainter extends CustomPainter {
  static const double leftAxisWidth = 44;
  static const double rightPad = 12;
  static const double topPad = 12;
  static const double bottomAxisHeight = 22;

  final OscilloscopeRingBuffer buffer;
  final List<LivePid> channels;
  final OscilloscopeScaleMode scaleMode;
  final double? cursorFraction;
  final bool isDark;
  final Color gridColor;
  final Color labelColor;
  final Color dotInnerColor;

  // Reusable Paint & Path instances to avoid per-frame allocations.
  final Paint _gridPaint = Paint()..strokeWidth = 0.75;
  final Paint _tracePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  final Paint _cursorPaint = Paint()
    ..strokeWidth = 1.0
    ..style = PaintingStyle.stroke;
  final Paint _dotPaint = Paint()..style = PaintingStyle.fill;
  final Path _path = Path();

  _OscilloscopePainter({
    required this.buffer,
    required this.channels,
    required this.scaleMode,
    required this.cursorFraction,
    required this.isDark,
    required this.gridColor,
    required this.labelColor,
    required this.dotInnerColor,
  }) : super(repaint: buffer);

  @override
  void paint(Canvas canvas, Size size) {
    final plotLeft = leftAxisWidth;
    final plotRight = size.width - rightPad;
    final plotTop = topPad;
    final plotBottom = size.height - bottomAxisHeight;
    final plotW = plotRight - plotLeft;
    final plotH = plotBottom - plotTop;
    if (plotW <= 4 || plotH <= 4) return;

    _gridPaint.color = gridColor;

    // 1. Hairline horizontal gridlines & Y-axis labels
    const hDivs = 4;
    for (int i = 0; i <= hDivs; i++) {
      final frac = i / hDivs;
      final y = plotTop + frac * plotH;
      canvas.drawLine(Offset(plotLeft, y), Offset(plotRight, y), _gridPaint);

      String yLabel;
      if (scaleMode == OscilloscopeScaleMode.normalizedPercent) {
        yLabel = '${((1.0 - frac) * 100).round()}%';
      } else if (channels.length == 1) {
        final ch = channels.first;
        final span = _computeChannelSpan(0, ch);
        final v = span.max - frac * (span.max - span.min);
        yLabel = v.abs() >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
      } else {
        yLabel = '${((1.0 - frac) * 100).round()}%';
      }
      _drawText(
        canvas,
        yLabel,
        Offset(4, y - 6),
        labelColor,
        maxWidth: leftAxisWidth - 10,
        alignRight: true,
      );
    }

    // 2. Hairline vertical gridlines & time axis
    const vDivs = 4;
    final count = buffer.count;
    final totalSeconds = count >= 2
        ? (buffer.timestampAt(count - 1) - buffer.timestampAt(0)) / 1000.0
        : 0.0;
    for (int i = 0; i <= vDivs; i++) {
      final frac = i / vDivs;
      final x = plotLeft + frac * plotW;
      canvas.drawLine(Offset(x, plotTop), Offset(x, plotBottom), _gridPaint);

      final secAgo = totalSeconds * (1.0 - frac);
      final label = i == vDivs
          ? '0s'
          : '-${secAgo >= 10 ? secAgo.toStringAsFixed(0) : secAgo.toStringAsFixed(1)}s';
      _drawText(
        canvas,
        label,
        Offset((x - 18).clamp(plotLeft, plotRight - 36), plotBottom + 4),
        labelColor,
        maxWidth: 38,
      );
    }

    if (count < 2) return;

    // 3. Plot each channel with min/max pixel-column envelope decimation
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(plotLeft, plotTop - 2, plotRight, plotBottom + 2),
    );

    final maxCols = math.max(2, plotW.floor());
    final step = count / maxCols;

    for (int c = 0; c < channels.length; c++) {
      final ch = channels[c];
      final span = _computeChannelSpan(c, ch);
      final range =
          (span.max - span.min).abs() < 1e-9 ? 1.0 : (span.max - span.min);

      _path.reset();
      bool started = false;

      if (count <= maxCols * 2) {
        for (int i = 0; i < count; i++) {
          final v = buffer.valueAt(c, i);
          if (v.isNaN) {
            started = false;
            continue;
          }
          final x = plotLeft + (i / (count - 1)) * plotW;
          final norm = ((v - span.min) / range).clamp(0.0, 1.0);
          final y = plotBottom - norm * plotH;
          if (!started) {
            _path.moveTo(x, y);
            started = true;
          } else {
            _path.lineTo(x, y);
          }
        }
      } else {
        for (int col = 0; col < maxCols; col++) {
          final iStart = (col * step).floor();
          final iEnd = math.min(count, ((col + 1) * step).ceil());
          double colMin = double.infinity;
          double colMax = double.negativeInfinity;
          for (int i = iStart; i < iEnd; i++) {
            final v = buffer.valueAt(c, i);
            if (v.isNaN) continue;
            if (v < colMin) colMin = v;
            if (v > colMax) colMax = v;
          }
          if (colMin == double.infinity) {
            started = false;
            continue;
          }
          final x = plotLeft + (col / (maxCols - 1)) * plotW;
          final yMax = plotBottom -
              (((colMin - span.min) / range).clamp(0.0, 1.0)) * plotH;
          final yMin = plotBottom -
              (((colMax - span.min) / range).clamp(0.0, 1.0)) * plotH;
          if (!started) {
            _path.moveTo(x, yMax);
            _path.lineTo(x, yMin);
            started = true;
          } else {
            _path.lineTo(x, yMax);
            _path.lineTo(x, yMin);
          }
        }
      }

      _tracePaint.color = OscilloscopeWidget.colorForIndex(c);
      canvas.drawPath(_path, _tracePaint);
    }

    // 4. Interactive vertical cursor scrub crosshair & sample dots
    if (cursorFraction != null) {
      final sampleIdx =
          (cursorFraction! * (count - 1)).round().clamp(0, count - 1);
      final cx = plotLeft + (sampleIdx / (count - 1)) * plotW;

      _cursorPaint.color = labelColor;
      canvas.drawLine(Offset(cx, plotTop), Offset(cx, plotBottom), _cursorPaint);

      for (int c = 0; c < channels.length; c++) {
        final v = buffer.valueAt(c, sampleIdx);
        if (v.isNaN) continue;
        final span = _computeChannelSpan(c, channels[c]);
        final range =
            (span.max - span.min).abs() < 1e-9 ? 1.0 : (span.max - span.min);
        final norm = ((v - span.min) / range).clamp(0.0, 1.0);
        final cy = plotBottom - norm * plotH;

        _dotPaint.color = OscilloscopeWidget.colorForIndex(c);
        canvas.drawCircle(Offset(cx, cy), 3.5, _dotPaint);
        _dotPaint.color = dotInnerColor;
        canvas.drawCircle(Offset(cx, cy), 1.5, _dotPaint);
      }
    }

    canvas.restore();
  }

  ({double min, double max}) _computeChannelSpan(int channelIdx, LivePid ch) {
    if (scaleMode == OscilloscopeScaleMode.normalizedPercent) {
      return (min: ch.minValue, max: ch.maxValue);
    }
    double lo = double.infinity;
    double hi = double.negativeInfinity;
    final count = buffer.count;
    for (int i = 0; i < count; i++) {
      final v = buffer.valueAt(channelIdx, i);
      if (v.isNaN) continue;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    if (lo == double.infinity) {
      return (min: ch.minValue, max: ch.maxValue);
    }
    final pad = (hi - lo).abs() < 1e-6
        ? math.max(1.0, lo.abs() * 0.1)
        : (hi - lo) * 0.1;
    return (min: lo - pad, max: hi + pad);
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset,
    Color color, {
    required double maxWidth,
    bool alignRight = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontFamily: 'monospace',
          fontSize: 10,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: alignRight ? TextAlign.right : TextAlign.left,
      maxLines: 1,
    )..layout(minWidth: alignRight ? maxWidth : 0, maxWidth: maxWidth);
    tp.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _OscilloscopePainter oldDelegate) {
    return oldDelegate.scaleMode != scaleMode ||
        oldDelegate.cursorFraction != cursorFraction ||
        oldDelegate.isDark != isDark ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.channels.length != channels.length ||
        oldDelegate.buffer != buffer;
  }
}

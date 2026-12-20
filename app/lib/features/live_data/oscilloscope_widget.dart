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
      // Update latest slot in place if duplicate timestamp.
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

    // Fast path: check if the last sample is already ingested.
    final newestTs = samples.last.timestamp.millisecondsSinceEpoch;
    if (newestTs <= _lastIngestedTimestampMs && _count > 0) return;

    // Find first sample newer than _lastIngestedTimestampMs.
    int startIdx = samples.length - 1;
    while (startIdx > 0 &&
        samples[startIdx - 1].timestamp.millisecondsSinceEpoch >
            _lastIngestedTimestampMs) {
      startIdx--;
    }

    // Clamp to capacity so we never do unnecessary work.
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

  /// Optional callback when user taps "Export CSV".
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
    this.height = 240,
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
        final colors = ctx.workshopColors;
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.download_done_rounded, color: colors.statusOk),
              const SizedBox(width: 8),
              const Text('Oscilloscope CSV Exported'),
            ],
          ),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Copied $dataRows samples across ${widget.channels.take(8).length} channel(s) to clipboard.',
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.borderSubtle),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SelectableText(
                      preview,
                      style: monoStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: colors.textPrimary,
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
    final theme = Theme.of(context);
    final colors = context.workshopColors;
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = colors.surfaceCard;
    final insetBg = colors.surfaceInset;
    final borderColor = colors.borderSubtle;
    final secondaryText = colors.textSecondary;

    final activeChannels = widget.channels.take(8).toList(growable: false);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top control bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                // Title + status badge
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.show_chart_rounded,
                      size: 18,
                      color: _paused
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF06B6D4),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'OSCILLOSCOPE',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _StatusPill(
                      label: _paused ? 'PAUSED' : 'LIVE',
                      color: _paused
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF06B6D4),
                    ),
                    const SizedBox(width: 8),
                    ListenableBuilder(
                      listenable: _buffer,
                      builder: (context, _) {
                        return Text(
                          '${activeChannels.length}/8 CH · ${_buffer.count} pts',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11.5,
                            color: secondaryText,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        );
                      },
                    ),
                  ],
                ),

                // Controls
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Scale mode toggle
                    SegmentedButton<OscilloscopeScaleMode>(
                      showSelectedIcon: false,
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: WidgetStateProperty.all(
                          const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      segments: const [
                        ButtonSegment(
                          value: OscilloscopeScaleMode.normalizedPercent,
                          label: Text('0–100%'),
                        ),
                        ButtonSegment(
                          value: OscilloscopeScaleMode.autoScale,
                          label: Text('Auto'),
                        ),
                      ],
                      selected: {_scaleMode},
                      onSelectionChanged: (selection) {
                        setState(() => _scaleMode = selection.first);
                      },
                    ),
                    // Pause / Resume
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      onPressed: () {
                        setState(() {
                          _paused = !_paused;
                          if (!_paused) {
                            _buffer.ingestDelta(widget.samples);
                          }
                        });
                      },
                      icon: Icon(
                        _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                        size: 16,
                      ),
                      label: Text(_paused ? 'Resume' : 'Pause'),
                    ),
                    // Clear
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      onPressed: () {
                        _buffer.clear();
                        setState(() => _cursorFraction = null);
                      },
                      icon: const Icon(Icons.delete_sweep_rounded, size: 16),
                      label: const Text('Clear'),
                    ),
                    // Export CSV
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      onPressed: _buffer.isEmpty ? null : _handleExportCsv,
                      icon: const Icon(Icons.file_download_rounded, size: 16),
                      label: const Text('Export CSV'),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Channel legend strip
          if (activeChannels.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: ListenableBuilder(
                listenable: _buffer,
                builder: (context, _) {
                  final cursorIdx = _resolveCursorSampleIndex();
                  return Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    children: [
                      for (int i = 0; i < activeChannels.length; i++)
                        _ChannelLegendChip(
                          pid: activeChannels[i],
                          color: OscilloscopeWidget.colorForIndex(i),
                          displayValue: cursorIdx != null &&
                                  cursorIdx < _buffer.count
                              ? _buffer.valueAt(i, cursorIdx)
                              : activeChannels[i].value,
                          isScrubbing: cursorIdx != null,
                        ),
                      if (cursorIdx != null && cursorIdx < _buffer.count)
                        InkWell(
                          onTap: () => setState(() => _cursorFraction = null),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF3B82F6).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFF3B82F6).withValues(alpha: 0.5),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'T=${_formatTimestamp(_buffer.timestampAt(cursorIdx))}',
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF60A5FA),
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.close_rounded,
                                  size: 13,
                                  color: Color(0xFF60A5FA),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),

          // Plot canvas inside dedicated RepaintBoundary
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: widget.height,
                decoration: BoxDecoration(
                  color: insetBg,
                  border: Border.all(color: borderColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: activeChannels.isEmpty
                    ? Center(
                        child: Text(
                          'Pin one or more PIDs below to plot live waveforms (up to 8 channels).',
                          style: TextStyle(color: secondaryText, fontSize: 13),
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
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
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

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChannelLegendChip extends StatelessWidget {
  final LivePid pid;
  final Color color;
  final double displayValue;
  final bool isScrubbing;

  const _ChannelLegendChip({
    required this.pid,
    required this.color,
    required this.displayValue,
    required this.isScrubbing,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final valStr = displayValue.isNaN
        ? '--'
        : (displayValue.abs() >= 100
            ? displayValue.toStringAsFixed(0)
            : displayValue.toStringAsFixed(1));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isScrubbing ? 0.18 : 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: color.withValues(alpha: isScrubbing ? 0.65 : 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            pid.name,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: isDark
                  ? const Color(0xFFE2E8F0)
                  : const Color(0xFF1E293B),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '$valStr ${pid.unit}'.trim(),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// GPU-accelerated CustomPainter reading directly from [OscilloscopeRingBuffer].
class _OscilloscopePainter extends CustomPainter {
  static const double leftAxisWidth = 46;
  static const double rightPad = 12;
  static const double topPad = 12;
  static const double bottomAxisHeight = 22;

  final OscilloscopeRingBuffer buffer;
  final List<LivePid> channels;
  final OscilloscopeScaleMode scaleMode;
  final double? cursorFraction;
  final bool isDark;

  // Reusable Paint & Path instances to avoid per-frame allocations.
  final Paint _gridPaint = Paint()..strokeWidth = 1.0;
  final Paint _tracePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.0
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  final Paint _cursorPaint = Paint()
    ..strokeWidth = 1.25
    ..style = PaintingStyle.stroke;
  final Paint _dotPaint = Paint()..style = PaintingStyle.fill;
  final Path _path = Path();

  _OscilloscopePainter({
    required this.buffer,
    required this.channels,
    required this.scaleMode,
    required this.cursorFraction,
    required this.isDark,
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

    final gridColor = isDark
        ? const Color(0xFF1E293B)
        : const Color(0xFFCBD5E1);
    final labelColor = isDark
        ? const Color(0xFF64748B)
        : const Color(0xFF475569);

    _gridPaint.color = gridColor;

    // 1. Horizontal gridlines & Y-axis labels (0%, 25%, 50%, 75%, 100%)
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
        maxWidth: leftAxisWidth - 8,
        alignRight: true,
      );
    }

    // 2. Vertical gridlines & time axis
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
    canvas.clipRect(Rect.fromLTRB(plotLeft, plotTop - 2, plotRight, plotBottom + 2));

    final maxCols = math.max(2, plotW.floor());
    final step = count / maxCols;

    for (int c = 0; c < channels.length; c++) {
      final ch = channels[c];
      final span = _computeChannelSpan(c, ch);
      final range = (span.max - span.min).abs() < 1e-9 ? 1.0 : (span.max - span.min);

      _path.reset();
      bool started = false;

      if (count <= maxCols * 2) {
        // Direct plotting when sample count is modest.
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
        // Min/max pixel-column decimation preserves sharp sensor spikes.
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
          final yMax =
              plotBottom - (((colMin - span.min) / range).clamp(0.0, 1.0)) * plotH;
          final yMin =
              plotBottom - (((colMax - span.min) / range).clamp(0.0, 1.0)) * plotH;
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
      final sampleIdx = (cursorFraction! * (count - 1)).round().clamp(0, count - 1);
      final cx = plotLeft + (sampleIdx / (count - 1)) * plotW;

      _cursorPaint.color = isDark
          ? const Color(0xFF94A3B8)
          : const Color(0xFF334155);
      canvas.drawLine(Offset(cx, plotTop), Offset(cx, plotBottom), _cursorPaint);

      for (int c = 0; c < channels.length; c++) {
        final v = buffer.valueAt(c, sampleIdx);
        if (v.isNaN) continue;
        final span = _computeChannelSpan(c, channels[c]);
        final range = (span.max - span.min).abs() < 1e-9 ? 1.0 : (span.max - span.min);
        final norm = ((v - span.min) / range).clamp(0.0, 1.0);
        final cy = plotBottom - norm * plotH;

        _dotPaint.color = OscilloscopeWidget.colorForIndex(c);
        canvas.drawCircle(Offset(cx, cy), 4.0, _dotPaint);
        _dotPaint.color = isDark ? const Color(0xFF080B0F) : Colors.white;
        canvas.drawCircle(Offset(cx, cy), 1.8, _dotPaint);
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
    final pad = (hi - lo).abs() < 1e-6 ? math.max(1.0, lo.abs() * 0.1) : (hi - lo) * 0.1;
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
          fontSize: 10.5,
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
        oldDelegate.channels.length != channels.length ||
        oldDelegate.buffer != buffer;
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';
import 'oscilloscope_widget.dart';

/// Live Data & 60/120fps Oscilloscope workspace tab.
class LiveDataTab extends ConsumerWidget {
  const LiveDataTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return const _LiveDataTabBody();
  }
}

class _PidStats {
  double min;
  double max;
  double sum;
  int count;

  _PidStats(double initial)
      : min = initial,
        max = initial,
        sum = initial,
        count = 1;

  void add(double v) {
    if (v < min) min = v;
    if (v > max) max = v;
    sum += v;
    count++;
  }

  double get avg => count == 0 ? 0 : sum / count;
}

enum _PidFilterMode { all, pinned, warnings }

class _LiveDataTabBody extends ConsumerStatefulWidget {
  const _LiveDataTabBody();

  @override
  ConsumerState<_LiveDataTabBody> createState() => _LiveDataTabBodyState();
}

class _LiveDataTabBodyState extends ConsumerState<_LiveDataTabBody> {
  final TextEditingController _searchController = TextEditingController();
  late final OscilloscopeRingBuffer _ringBuffer;
  final Map<String, _PidStats> _stats = <String, _PidStats>{};

  String _query = '';
  _PidFilterMode _filterMode = _PidFilterMode.all;
  String? _ecuFilter; // null = All ECUs
  bool _showRawHex = false;

  @override
  void initState() {
    super.initState();
    _ringBuffer = OscilloscopeRingBuffer(capacity: 1800, maxChannels: 8);
    final initialPids = ref.read(livePidsProvider);
    for (final pid in initialPids) {
      _stats[pid.id] = _PidStats(pid.value);
    }
    _ringBuffer.syncChannels(
      initialPids.where((p) => p.pinned).take(8).toList(growable: false),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    _ringBuffer.dispose();
    super.dispose();
  }

  void _resetStats(List<LivePid> pids) {
    setState(() {
      _stats.clear();
      for (final p in pids) {
        _stats[p.id] = _PidStats(p.value);
      }
    });
  }

  void _togglePin(LivePid pid, int currentPinnedCount) {
    if (!pid.pinned && currentPinnedCount >= 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Maximum 8 oscilloscope channels pinned. Unpin one first.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    ref.read(livePidsProvider.notifier).togglePin(pid.id);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final pids = ref.watch(livePidsProvider);
    final pinnedPids =
        pids.where((p) => p.pinned).take(8).toList(growable: false);

    // Keep ring buffer channels synced with pinned PIDs.
    _ringBuffer.syncChannels(pinnedPids);

    // Ensure the 10 Hz simulated live telemetry stream is active & feed ring buffer directly.
    ref.watch(liveSampleStreamProvider);
    ref.listen<AsyncValue<LiveSample>>(liveSampleStreamProvider, (_, next) {
      final sample = next.valueOrNull;
      if (sample == null) return;
      _ringBuffer.pushSample(sample);
      for (final entry in sample.values.entries) {
        final existing = _stats[entry.key];
        if (existing == null) {
          _stats[entry.key] = _PidStats(entry.value);
        } else {
          existing.add(entry.value);
        }
      }
    });

    // Map pinned PID IDs to their oscilloscope color index.
    final pinnedColorIndex = <String, int>{};
    for (int i = 0; i < pinnedPids.length; i++) {
      pinnedColorIndex[pinnedPids[i].id] = i;
    }

    // Collect distinct ECU IDs for quick filter chips.
    final ecuIds = <String>{for (final p in pids) p.ecuId}.toList()..sort();

    // Filter PIDs
    final q = _query.trim().toLowerCase();
    final filteredPids = pids.where((p) {
      if (_filterMode == _PidFilterMode.pinned && !p.pinned) return false;
      if (_filterMode == _PidFilterMode.warnings && !_isWarning(p)) return false;
      if (_ecuFilter != null && p.ecuId != _ecuFilter) return false;
      if (q.isNotEmpty) {
        final hay = '${p.name} ${p.didHex} ${p.ecuId} ${p.unit}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList(growable: false);

    final warnCount = pids.where(_isWarning).length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;
        final plotHeight = isCompact ? 190.0 : 245.0;

        return CustomScrollView(
          slivers: [
            // Top Oscilloscope Panel
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              sliver: SliverToBoxAdapter(
                child: OscilloscopeWidget(
                  channels: pinnedPids,
                  samples: const [],
                  controller: _ringBuffer,
                  height: plotHeight,
                ),
              ),
            ),

            // Search & Filter Toolbar
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _searchController,
                            onChanged: (v) => setState(() => _query = v),
                            decoration: InputDecoration(
                              hintText: 'Search ${pids.length} PIDs by name, DID, or ECU...',
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                size: 20,
                                color: colors.textSecondary,
                              ),
                              suffixIcon: _query.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.close_rounded, size: 18),
                                      onPressed: () {
                                        _searchController.clear();
                                        setState(() => _query = '');
                                      },
                                    )
                                  : null,
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Tooltip(
                          message: 'Toggle Raw Hex Bytes',
                          child: FilterChip(
                            selected: _showRawHex,
                            onSelected: (v) => setState(() => _showRawHex = v),
                            avatar: Icon(
                              Icons.memory_rounded,
                              size: 16,
                              color: _showRawHex
                                  ? colors.accentCobalt
                                  : colors.textSecondary,
                            ),
                            label: const Text('Raw Hex'),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: 'Reset Min / Avg / Max Statistics',
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(44, 40),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            onPressed: () => _resetStats(pids),
                            icon: const Icon(Icons.restart_alt_rounded, size: 17),
                            label: isCompact
                                ? const SizedBox.shrink()
                                : const Text('Reset Stats'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ChoiceChip(
                            label: Text('All (${pids.length})'),
                            selected: _filterMode == _PidFilterMode.all,
                            onSelected: (_) =>
                                setState(() => _filterMode = _PidFilterMode.all),
                          ),
                          const SizedBox(width: 6),
                          ChoiceChip(
                            label: Text('Pinned (${pinnedPids.length}/8)'),
                            selected: _filterMode == _PidFilterMode.pinned,
                            onSelected: (_) => setState(
                              () => _filterMode = _PidFilterMode.pinned,
                            ),
                          ),
                          const SizedBox(width: 6),
                          ChoiceChip(
                            label: Text('Warnings ($warnCount)'),
                            selected: _filterMode == _PidFilterMode.warnings,
                            selectedColor: colors.statusWarnBg,
                            onSelected: (_) => setState(
                              () => _filterMode = _PidFilterMode.warnings,
                            ),
                          ),
                          if (ecuIds.length > 1) ...[
                            Container(
                              height: 20,
                              width: 1,
                              margin: const EdgeInsets.symmetric(horizontal: 10),
                              color: colors.borderSubtle,
                            ),
                            ChoiceChip(
                              label: const Text('All ECUs'),
                              selected: _ecuFilter == null,
                              onSelected: (_) => setState(() => _ecuFilter = null),
                            ),
                            for (final ecuId in ecuIds) ...[
                              const SizedBox(width: 6),
                              ChoiceChip(
                                label: Text(ecuId),
                                selected: _ecuFilter == ecuId,
                                onSelected: (_) => setState(
                                  () => _ecuFilter =
                                      _ecuFilter == ecuId ? null : ecuId,
                                ),
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // PID Cards Grid
            if (filteredPids.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No PIDs match the current search or filter.',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: isCompact ? 340 : 310,
                    mainAxisExtent: _showRawHex ? 164 : 146,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final pid = filteredPids[index];
                      final stats = _stats[pid.id] ?? _PidStats(pid.value);
                      final colorIdx = pinnedColorIndex[pid.id];
                      return _PidCard(
                        pid: pid,
                        stats: stats,
                        channelColor: colorIdx != null
                            ? OscilloscopeWidget.colorForIndex(colorIdx)
                            : null,
                        showRawHex: _showRawHex,
                        onTogglePin: () => _togglePin(pid, pinnedPids.length),
                      );
                    },
                    childCount: filteredPids.length,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  static bool _isWarning(LivePid pid) {
    if (pid.warnHigh != null && pid.value >= pid.warnHigh!) return true;
    if (pid.warnLow != null && pid.value <= pid.warnLow!) return true;
    return false;
  }
}

class _PidCard extends StatelessWidget {
  final LivePid pid;
  final _PidStats stats;
  final Color? channelColor;
  final bool showRawHex;
  final VoidCallback onTogglePin;

  const _PidCard({
    required this.pid,
    required this.stats,
    required this.channelColor,
    required this.showRawHex,
    required this.onTogglePin,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final isHigh = pid.warnHigh != null && pid.value >= pid.warnHigh!;
    final isLow = pid.warnLow != null && pid.value <= pid.warnLow!;
    final isWarn = isHigh || isLow;

    final span = (pid.maxValue - pid.minValue).abs() < 1e-6
        ? 1.0
        : (pid.maxValue - pid.minValue);
    final progress = ((pid.value - pid.minValue) / span).clamp(0.0, 1.0);

    final accentColor = isWarn
        ? colors.statusFault
        : (channelColor ?? colors.accentCobalt);
    final borderColor = isWarn
        ? colors.statusFault.withValues(alpha: 0.75)
        : (channelColor != null
            ? channelColor!.withValues(alpha: 0.55)
            : colors.borderSubtle);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isWarn
            ? colors.statusFaultBg.withValues(alpha: 0.45)
            : colors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: isWarn ? 1.5 : 1.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row: Name + Pin toggle
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (channelColor != null)
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 5, right: 6),
                  decoration: BoxDecoration(
                    color: channelColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pid.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${pid.ecuId} · ${pid.didHex}',
                      style: monoStyle(
                        fontSize: 10.5,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (isWarn)
                Container(
                  margin: const EdgeInsets.only(right: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: colors.statusFaultBg,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: colors.statusFault),
                  ),
                  child: Text(
                    isHigh ? 'HIGH' : 'LOW',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: colors.statusFault,
                    ),
                  ),
                ),
              Tooltip(
                message: pid.pinned
                    ? 'Unpin from Oscilloscope'
                    : 'Pin to Oscilloscope',
                child: InkWell(
                  onTap: onTogglePin,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: pid.pinned
                          ? (channelColor ?? colors.accentCobalt)
                              .withValues(alpha: 0.16)
                          : colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: pid.pinned
                            ? (channelColor ?? colors.accentCobalt)
                                .withValues(alpha: 0.6)
                            : colors.borderSubtle,
                      ),
                    ),
                    child: Icon(
                      pid.pinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      size: 16,
                      color: pid.pinned
                          ? (channelColor ?? colors.accentCobalt)
                          : colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),

          const Spacer(),

          // Live Tabular Value + Unit
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _formatValue(pid.value),
                style: monoStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: isWarn ? colors.statusFault : colors.textPrimary,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                pid.unit,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: colors.textSecondary,
                ),
              ),
              const Spacer(),
              if (pid.warnHigh != null || pid.warnLow != null)
                Text(
                  _thresholdLabel(pid),
                  style: monoStyle(
                    fontSize: 10,
                    color: isWarn ? colors.statusFault : colors.textSecondary,
                  ),
                ),
            ],
          ),

          const SizedBox(height: 6),

          // Normal Range Bar
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              backgroundColor: colors.surfaceInset,
              valueColor: AlwaysStoppedAnimation<Color>(accentColor),
            ),
          ),

          const SizedBox(height: 7),

          // Min / Avg / Max Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _StatTiny(
                label: 'MIN',
                value: _formatCompact(stats.min),
                color: colors.textSecondary,
              ),
              _StatTiny(
                label: 'AVG',
                value: _formatCompact(stats.avg),
                color: colors.textPrimary,
              ),
              _StatTiny(
                label: 'MAX',
                value: _formatCompact(stats.max),
                color: colors.textSecondary,
              ),
            ],
          ),

          if (showRawHex) ...[
            const SizedBox(height: 5),
            Text(
              'RAW: ${pid.rawHex}',
              style: monoStyle(
                fontSize: 10.5,
                color: colors.statusBus,
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _formatValue(double v) {
    final abs = v.abs();
    if (abs >= 1000) return v.toStringAsFixed(0);
    if (abs >= 100) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }

  static String _formatCompact(double v) {
    final abs = v.abs();
    if (abs >= 100) return v.toStringAsFixed(0);
    if (abs >= 10) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }

  static String _thresholdLabel(LivePid p) {
    if (p.warnLow != null && p.warnHigh != null) {
      return '${_formatCompact(p.warnLow!)}–${_formatCompact(p.warnHigh!)}';
    }
    if (p.warnHigh != null) return '≤${_formatCompact(p.warnHigh!)}';
    if (p.warnLow != null) return '≥${_formatCompact(p.warnLow!)}';
    return '';
  }
}

class _StatTiny extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatTiny({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: colors.textSecondary,
            letterSpacing: 0.3,
          ),
        ),
        Text(
          value,
          style: monoStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }
}

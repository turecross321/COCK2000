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

  _PidStats(double initial)
      : min = initial,
        max = initial;

  void add(double v) {
    if (v < min) min = v;
    if (v > max) max = v;
  }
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
  late final StateController<bool> _liveActiveCtrl;
  final Map<String, _PidStats> _stats = <String, _PidStats>{};

  String _query = '';
  _PidFilterMode _filterMode = _PidFilterMode.all;
  String? _ecuFilter;

  @override
  void initState() {
    super.initState();
    _ringBuffer = OscilloscopeRingBuffer(capacity: 1800, maxChannels: 8);
    _liveActiveCtrl = ref.read(liveDataViewActiveProvider.notifier);
    Future<void>.microtask(() {
      if (mounted) _liveActiveCtrl.state = true;
    });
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
    Future<void>.microtask(() => _liveActiveCtrl.state = false);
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
          content: Text('Maximum 8 oscilloscope channels pinned.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    ref.read(livePidsProvider.notifier).togglePin(pid.id);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final fakeData = ref.watch(fakeDataModeProvider);
    final pids = ref.watch(livePidsProvider);
    final pinnedPids =
        pids.where((p) => p.pinned).take(8).toList(growable: false);

    _ringBuffer.syncChannels(pinnedPids);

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

    final pinnedColorIndex = <String, int>{};
    for (int i = 0; i < pinnedPids.length; i++) {
      pinnedColorIndex[pinnedPids[i].id] = i;
    }

    final ecuIds = <String>{for (final p in pids) p.ecuId}.toList()..sort();

    final q = _query.trim().toLowerCase();
    final filteredPids = pids.where((p) {
      if (_filterMode == _PidFilterMode.pinned && !p.pinned) return false;
      if (_filterMode == _PidFilterMode.warnings && !_isOutOfRange(p)) {
        return false;
      }
      if (_ecuFilter != null && p.ecuId != _ecuFilter) return false;
      if (q.isNotEmpty) {
        final hay = '${p.name} ${p.didHex} ${p.ecuId} ${p.unit}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList(growable: false);

    final warnCount = pids.where(_isOutOfRange).length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 640;
        final plotHeight = isCompact ? 180.0 : 220.0;

        return CustomScrollView(
          slivers: [
            // Oscilloscope
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              sliver: SliverToBoxAdapter(
                child: OscilloscopeWidget(
                  channels: pinnedPids,
                  samples: const [],
                  controller: _ringBuffer,
                  height: plotHeight,
                ),
              ),
            ),

            // Minimal Search & Filter Bar
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              sliver: SliverToBoxAdapter(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: isCompact ? constraints.maxWidth - 32 : 260,
                      height: 34,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (v) => setState(() => _query = v),
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: InputDecoration(
                          hintText: 'Filter PIDs...',
                          hintStyle: TextStyle(
                            fontSize: 12.5,
                            color: c.textSecondary,
                          ),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 16,
                            color: c.textSecondary,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          suffixIcon: _query.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close_rounded, size: 15),
                                  padding: EdgeInsets.zero,
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _query = '');
                                  },
                                )
                              : null,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 0,
                          ),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _FilterLink(
                          label: 'All (${pids.length})',
                          selected: _filterMode == _PidFilterMode.all,
                          onTap: () =>
                              setState(() => _filterMode = _PidFilterMode.all),
                        ),
                        const SizedBox(width: 4),
                        _FilterLink(
                          label: 'Pinned (${pinnedPids.length})',
                          selected: _filterMode == _PidFilterMode.pinned,
                          onTap: () => setState(
                            () => _filterMode = _PidFilterMode.pinned,
                          ),
                        ),
                        const SizedBox(width: 4),
                        _FilterLink(
                          label: 'Warnings ($warnCount)',
                          selected: _filterMode == _PidFilterMode.warnings,
                          accentColor: warnCount > 0 ? c.statusWarn : null,
                          onTap: () => setState(
                            () => _filterMode = _PidFilterMode.warnings,
                          ),
                        ),
                      ],
                    ),
                    if (ecuIds.length > 1)
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String?>(
                          value: _ecuFilter,
                          isDense: true,
                          style: TextStyle(
                            fontSize: 12,
                            color: c.textSecondary,
                          ),
                          dropdownColor: c.surfaceCard,
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('All ECUs'),
                            ),
                            for (final ecuId in ecuIds)
                              DropdownMenuItem<String?>(
                                value: ecuId,
                                child: Text(ecuId),
                              ),
                          ],
                          onChanged: (v) => setState(() => _ecuFilter = v),
                        ),
                      ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        foregroundColor: c.textSecondary,
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                      onPressed: () => _resetStats(pids),
                      child: const Text('Reset min/max'),
                    ),
                  ],
                ),
              ),
            ),

            // Compact PID Table
            if (filteredPids.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (pids.isEmpty && !fakeData) ...[
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(height: 12),
                        ],
                        Text(
                          pids.isEmpty && !fakeData
                              ? 'Reading live sensor values from ECU… (make sure ignition is ON)'
                              : 'No PIDs match the current filter.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.textSecondary, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    decoration: BoxDecoration(
                      color: c.surfaceCard,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: Column(
                      children: [
                        // Table header
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              const SizedBox(width: 28),
                              Expanded(
                                child: Text(
                                  'PARAMETER',
                                  style: _colHeaderStyle(c),
                                ),
                              ),
                              SizedBox(
                                width: isCompact ? 104 : 130,
                                child: Text(
                                  'VALUE',
                                  textAlign: TextAlign.right,
                                  style: _colHeaderStyle(c),
                                ),
                              ),
                              if (!isCompact)
                                SizedBox(
                                  width: 120,
                                  child: Text(
                                    'MIN / MAX',
                                    textAlign: TextAlign.right,
                                    style: _colHeaderStyle(c),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.borderSubtle),
                        for (int i = 0; i < filteredPids.length; i++) ...[
                          if (i > 0) Divider(height: 1, color: c.borderSubtle),
                          _PidRow(
                            pid: filteredPids[i],
                            stats: _stats[filteredPids[i].id] ??
                                _PidStats(filteredPids[i].value),
                            channelColor:
                                pinnedColorIndex[filteredPids[i].id] != null
                                    ? OscilloscopeWidget.colorForIndex(
                                        pinnedColorIndex[filteredPids[i].id]!,
                                      )
                                    : null,
                            isCompact: isCompact,
                            onTogglePin: () => _togglePin(
                              filteredPids[i],
                              pinnedPids.length,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  static TextStyle _colHeaderStyle(WorkshopColors c) => TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: c.textSecondary,
      );

  static bool _isOutOfRange(LivePid pid) {
    if (pid.warnHigh != null && pid.value >= pid.warnHigh!) return true;
    if (pid.warnLow != null && pid.value <= pid.warnLow!) return true;
    return false;
  }
}

class _FilterLink extends StatelessWidget {
  final String label;
  final bool selected;
  final Color? accentColor;
  final VoidCallback onTap;

  const _FilterLink({
    required this.label,
    required this.selected,
    required this.onTap,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? c.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected
                ? (accentColor ?? c.textPrimary)
                : (accentColor ?? c.textSecondary),
          ),
        ),
      ),
    );
  }
}

class _PidRow extends StatelessWidget {
  final LivePid pid;
  final _PidStats stats;
  final Color? channelColor;
  final bool isCompact;
  final VoidCallback onTogglePin;

  const _PidRow({
    required this.pid,
    required this.stats,
    required this.channelColor,
    required this.isCompact,
    required this.onTogglePin,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final isHigh = pid.warnHigh != null && pid.value >= pid.warnHigh!;
    final isLow = pid.warnLow != null && pid.value <= pid.warnLow!;
    final isWarn = isHigh || isLow;

    final valueColor = isHigh
        ? c.statusFault
        : (isLow ? c.statusWarn : c.textPrimary);

    return InkWell(
      onTap: onTogglePin,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            // Small color pin toggle
            Tooltip(
              message: pid.pinned ? 'Unpin from graph' : 'Pin to graph',
              child: SizedBox(
                width: 28,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: channelColor ?? Colors.transparent,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: channelColor ?? c.borderActive,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // PID Name + subtle ECU/DID
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pid.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    isCompact
                        ? '${pid.ecuId} · ${_formatCompact(stats.min)} / ${_formatCompact(stats.max)}'
                        : '${pid.ecuId} · ${pid.didHex}',
                    style: monoStyle(
                      fontSize: 10.5,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),

            // Live monospace Value + Unit
            SizedBox(
              width: isCompact ? 104 : 130,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: _formatValue(pid.value),
                      style: monoStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: valueColor,
                      ),
                    ),
                    if (pid.unit.isNotEmpty)
                      TextSpan(
                        text: ' ${pid.unit}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isWarn ? valueColor : c.textSecondary,
                        ),
                      ),
                  ],
                ),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),

            // Muted min / max
            if (!isCompact)
              SizedBox(
                width: 120,
                child: Text(
                  '${_formatCompact(stats.min)} / ${_formatCompact(stats.max)}',
                  textAlign: TextAlign.right,
                  style: monoStyle(
                    fontSize: 11.5,
                    color: c.textSecondary,
                  ),
                ),
              ),
          ],
        ),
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
}

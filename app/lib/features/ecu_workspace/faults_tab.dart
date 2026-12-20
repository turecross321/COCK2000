import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

class FaultsTab extends ConsumerWidget {
  final VoidCallback? onPlotRelatedPids;

  const FaultsTab({super.key, this.onPlotRelatedPids});

  void _pinRelatedPids(WidgetRef ref, DtcItem dtc) {
    final pids = ref.read(livePidsProvider);
    final notifier = ref.read(livePidsProvider.notifier);

    final targetIds = <String>{'rpm', 'coolant_temp', 'battery_voltage'};
    final desc = '${dtc.code} ${dtc.description}'.toLowerCase();
    if (desc.contains('turbo') ||
        desc.contains('boost') ||
        desc.contains('pressure')) {
      targetIds.add('boost_pressure');
    }
    if (desc.contains('dpf') || desc.contains('fap') || desc.contains('soot')) {
      targetIds.addAll(['dpf_soot_mass', 'dpf_diff_pressure']);
    }
    if (desc.contains('torque') || desc.contains('speed')) {
      targetIds.add('vehicle_speed');
    }

    for (final pid in pids) {
      if (targetIds.contains(pid.id) && !pid.pinned) {
        notifier.togglePin(pid.id);
      }
    }
    onPlotRelatedPids?.call();
  }

  Future<void> _confirmClearEcu(
    BuildContext context,
    WidgetRef ref,
    EcuNode ecu,
  ) async {
    final wc = context.workshopColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: wc.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: wc.borderSubtle),
        ),
        title: Text('Clear faults in ${ecu.id}?'),
        content: Text(
          'A pre-clear snapshot of ${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'} will be saved before sending UDS 0x14 FF FF to ${ecu.name}.',
          style: TextStyle(fontSize: 13, color: wc.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: wc.statusFault,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear Faults'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ref.read(ecuNodesProvider.notifier).clearEcuDtcs(ecu.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cleared faults for ${ecu.id}.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final ecu = ref.watch(selectedEcuProvider);

    if (ecu == null) {
      return Center(
        child: Text(
          'No ECU selected.',
          style: TextStyle(color: wc.textSecondary),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Quiet summary & Clear Faults action
        Row(
          children: [
            Text(
              ecu.dtcCount == 0
                  ? 'No faults stored'
                  : '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'} stored',
              style: monoStyle(fontSize: 12.5, color: wc.textSecondary),
            ),
            const Spacer(),
            if (ecu.dtcCount > 0)
              TextButton(
                onPressed: () => _confirmClearEcu(context, ref, ecu),
                style: TextButton.styleFrom(
                  foregroundColor: wc.textSecondary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Clear Faults'),
              ),
          ],
        ),
        const SizedBox(height: 12),

        // Flat expandable DTC list or calm empty state
        Expanded(
          child: ecu.dtcs.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle_outline,
                        size: 28,
                        color: wc.statusOk,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'No fault codes present',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${ecu.name} reported 0 active or pending DTCs.',
                        style: TextStyle(fontSize: 13, color: wc.textSecondary),
                      ),
                    ],
                  ),
                )
              : Container(
                  decoration: BoxDecoration(
                    color: wc.surfaceCard,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: wc.borderSubtle),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ListView.separated(
                      itemCount: ecu.dtcs.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: wc.borderSubtle),
                      itemBuilder: (context, index) {
                        final dtc = ecu.dtcs[index];
                        return _ExpandableDtcRow(
                          key: ValueKey('${ecu.id}_${dtc.code}'),
                          dtc: dtc,
                          onPlotRelatedPids: () => _pinRelatedPids(ref, dtc),
                          onJumpRootCause: dtc.suspectedRootCauseEcu == null
                              ? null
                              : () {
                                  ref
                                      .read(selectedEcuIdProvider.notifier)
                                      .state = dtc.suspectedRootCauseEcu!;
                                },
                        );
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _ExpandableDtcRow extends StatefulWidget {
  final DtcItem dtc;
  final VoidCallback onPlotRelatedPids;
  final VoidCallback? onJumpRootCause;

  const _ExpandableDtcRow({
    super.key,
    required this.dtc,
    required this.onPlotRelatedPids,
    this.onJumpRootCause,
  });

  @override
  State<_ExpandableDtcRow> createState() => _ExpandableDtcRowState();
}

class _ExpandableDtcRowState extends State<_ExpandableDtcRow> {
  bool _expanded = false;

  String _statusLabel(DtcItem dtc) {
    if (dtc.isCascadedSymptom) return 'Cascaded';
    if (dtc.confirmed && dtc.milOn) return 'Confirmed · MIL';
    if (dtc.confirmed || dtc.active) return 'Confirmed';
    if (dtc.pending) return 'Pending';
    return 'Stored';
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final dtc = widget.dtc;
    final isSevere = dtc.active || dtc.confirmed;
    final dotColor = dtc.isCascadedSymptom
        ? wc.statusWarn
        : (isSevere ? wc.statusFault : wc.statusWarn);
    final statusTextColor = isSevere ? wc.statusFault : wc.textSecondary;

    final freezeEntries = <MapEntry<String, String>>[
      if (dtc.mileageKm != null) MapEntry('Odometer', '${dtc.mileageKm} km'),
      if (dtc.voltageV != null)
        MapEntry('Battery Voltage', '${dtc.voltageV!.toStringAsFixed(1)} V'),
      ...dtc.freezeFrame.entries.where(
        (e) => e.key != 'Battery Voltage' || dtc.voltageV == null,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 76,
                  child: Text(
                    dtc.code,
                    style: monoStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: wc.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    dtc.description,
                    style: TextStyle(fontSize: 13.5, color: wc.textPrimary),
                    maxLines: _expanded ? 3 : 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 16),
                Text(
                  _statusLabel(dtc),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isSevere ? FontWeight.w500 : FontWeight.w400,
                    color: statusTextColor,
                  ),
                ),
                const SizedBox(width: 10),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: wc.textSecondary,
                ),
              ],
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox.shrink(),
          secondChild: Container(
            color: wc.surfaceInset,
            padding: const EdgeInsets.fromLTRB(35, 14, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (freezeEntries.isEmpty)
                  Text(
                    'No freeze-frame data stored for this fault.',
                    style: TextStyle(fontSize: 12.5, color: wc.textSecondary),
                  )
                else
                  Wrap(
                    spacing: 28,
                    runSpacing: 10,
                    children: [
                      for (final entry in freezeEntries)
                        SizedBox(
                          width: 220,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(
                                child: Text(
                                  entry.key,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: wc.textSecondary,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                entry.value,
                                style: monoStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: wc.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: widget.onPlotRelatedPids,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        side: BorderSide(color: wc.borderSubtle),
                      ),
                      icon: const Icon(Icons.show_chart_rounded, size: 15),
                      label: const Text(
                        'Plot PIDs',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    if (dtc.isCascadedSymptom &&
                        widget.onJumpRootCause != null) ...[
                      const SizedBox(width: 10),
                      TextButton(
                        onPressed: widget.onJumpRootCause,
                        child: Text('Inspect ${dtc.suspectedRootCauseEcu}'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          crossFadeState:
              _expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: const Duration(milliseconds: 180),
        ),
      ],
    );
  }
}

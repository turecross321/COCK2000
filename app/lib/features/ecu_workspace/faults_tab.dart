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
    if (desc.contains('turbo') || desc.contains('boost') || desc.contains('pressure')) {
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
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: wc.borderActive),
        ),
        title: Text('Clear Faults in ${ecu.id}?'),
        content: Text(
          'This will archive a pre-clear snapshot of ${ecu.dtcCount} fault(s) and transmit UDS ClearDiagnosticInformation (0x14 FF FF) to ${ecu.name}.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: wc.statusFault,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.cleaning_services_outlined, size: 17),
            label: const Text('Clear ECU Faults'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ref.read(ecuNodesProvider.notifier).clearEcuDtcs(ecu.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cleared faults for ${ecu.id} (0x54 OK).')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final ecu = ref.watch(selectedEcuProvider);

    if (ecu == null) {
      return const Center(child: Text('No ECU selected.'));
    }

    final activeConfirmed =
        ecu.dtcs.where((d) => d.active || d.confirmed).toList();
    final pendingOnly =
        ecu.dtcs.where((d) => d.pending && !d.active && !d.confirmed).toList();
    final otherStored = ecu.dtcs
        .where((d) => !d.active && !d.confirmed && !d.pending)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Action Bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: wc.surfaceCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: wc.borderSubtle),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    ecu.dtcCount > 0
                        ? Icons.report_problem_outlined
                        : Icons.verified_outlined,
                    size: 18,
                    color: ecu.dtcCount > 0 ? wc.statusFault : wc.statusOk,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    ecu.dtcCount == 0
                        ? '${ecu.id} · Zero Faults Stored'
                        : '${ecu.id} · ${activeConfirmed.length} Active/Confirmed · ${pendingOnly.length} Pending',
                    style: monoStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: wc.textPrimary,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: ecu.dtcCount > 0
                        ? () => _confirmClearEcu(context, ref, ecu)
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor:
                          ecu.dtcCount > 0 ? wc.statusFault : wc.textSecondary,
                      side: BorderSide(
                        color: ecu.dtcCount > 0
                            ? wc.statusFault.withValues(alpha: 0.6)
                            : wc.borderSubtle,
                      ),
                    ),
                    icon: const Icon(Icons.delete_sweep_outlined, size: 17),
                    label: const Text('Clear ECU Faults'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // DTC List or Healthy Empty State
        Expanded(
          child: ecu.dtcs.isEmpty
              ? Center(
                  child: Container(
                    padding: const EdgeInsets.all(28),
                    decoration: BoxDecoration(
                      color: wc.surfaceCard,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: wc.borderSubtle),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: wc.statusOkBg,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.check_circle_outline,
                              size: 36, color: wc.statusOk),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'No Fault Codes Present',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${ecu.name} reported 0 active, confirmed, or pending DTCs.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  children: [
                    if (activeConfirmed.isNotEmpty) ...[
                      _DtcSectionHeader(
                        title: 'ACTIVE / CONFIRMED (${activeConfirmed.length})',
                        color: wc.statusFault,
                      ),
                      const SizedBox(height: 8),
                      for (final dtc in activeConfirmed) ...[
                        _DtcCard(
                          dtc: dtc,
                          initiallyExpanded: true,
                          onPlotRelatedPids: () => _pinRelatedPids(ref, dtc),
                          onJumpRootCause: dtc.suspectedRootCauseEcu == null
                              ? null
                              : () {
                                  ref.read(selectedEcuIdProvider.notifier).state =
                                      dtc.suspectedRootCauseEcu!;
                                },
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                    if (pendingOnly.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _DtcSectionHeader(
                        title: 'PENDING / INTERMITTENT (${pendingOnly.length})',
                        color: wc.statusWarn,
                      ),
                      const SizedBox(height: 8),
                      for (final dtc in pendingOnly) ...[
                        _DtcCard(
                          dtc: dtc,
                          initiallyExpanded: dtc.isCascadedSymptom,
                          onPlotRelatedPids: () => _pinRelatedPids(ref, dtc),
                          onJumpRootCause: dtc.suspectedRootCauseEcu == null
                              ? null
                              : () {
                                  ref.read(selectedEcuIdProvider.notifier).state =
                                      dtc.suspectedRootCauseEcu!;
                                },
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                    if (otherStored.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _DtcSectionHeader(
                        title: 'HISTORIC / STORED (${otherStored.length})',
                        color: wc.statusMuted,
                      ),
                      const SizedBox(height: 8),
                      for (final dtc in otherStored) ...[
                        _DtcCard(
                          dtc: dtc,
                          initiallyExpanded: false,
                          onPlotRelatedPids: () => _pinRelatedPids(ref, dtc),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

class _DtcSectionHeader extends StatelessWidget {
  final String title;
  final Color color;

  const _DtcSectionHeader({required this.title, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 14,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: monoStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }
}

class _DtcCard extends StatefulWidget {
  final DtcItem dtc;
  final bool initiallyExpanded;
  final VoidCallback onPlotRelatedPids;
  final VoidCallback? onJumpRootCause;

  const _DtcCard({
    required this.dtc,
    required this.initiallyExpanded,
    required this.onPlotRelatedPids,
    this.onJumpRootCause,
  });

  @override
  State<_DtcCard> createState() => _DtcCardState();
}

class _DtcCardState extends State<_DtcCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final dtc = widget.dtc;
    final isSevere = dtc.active || dtc.confirmed;
    final accent = isSevere ? wc.statusFault : wc.statusWarn;
    final statusHex =
        '0x${dtc.statusMask.toRadixString(16).toUpperCase().padLeft(2, '0')}';

    // Assemble complete freeze-frame map including mileage & voltage if present
    final freezeEntries = <MapEntry<String, String>>[
      if (dtc.mileageKm != null)
        MapEntry('Odometer', '${dtc.mileageKm} km'),
      if (dtc.voltageV != null)
        MapEntry('Battery Voltage', '${dtc.voltageV!.toStringAsFixed(1)} V'),
      ...dtc.freezeFrame.entries.where(
        (e) => e.key != 'Battery Voltage' || dtc.voltageV == null,
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _expanded ? accent.withValues(alpha: 0.65) : wc.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          dtc.code,
                          style: monoStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              dtc.description,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                if (dtc.confirmed)
                                  _StatusPill('CONFIRMED', wc.statusFault),
                                if (dtc.active)
                                  _StatusPill('ACTIVE', wc.statusFault),
                                if (dtc.milOn)
                                  _StatusPill('MIL ON', wc.statusCaution),
                                if (dtc.pending)
                                  _StatusPill('PENDING', wc.statusWarn),
                                _StatusPill('MASK $statusHex', wc.statusMuted),
                                if (dtc.isCascadedSymptom)
                                  InkWell(
                                    onTap: widget.onJumpRootCause,
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: wc.statusBusBg,
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: wc.statusBus
                                              .withValues(alpha: 0.55),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.call_split_rounded,
                                              size: 12, color: wc.statusBus),
                                          const SizedBox(width: 4),
                                          Text(
                                            'CASCADED · ROOT: ${dtc.suspectedRootCauseEcu ?? 'UNKNOWN'}',
                                            style: monoStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: wc.statusBus,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        color: wc.textSecondary,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'FREEZE-FRAME SNAPSHOT',
                    style: monoStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: wc.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (freezeEntries.isEmpty)
                    Text(
                      'No freeze-frame environmental data stored by ECU for this DTC.',
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: wc.surfaceInset,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: wc.borderSubtle),
                      ),
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 10,
                        children: [
                          for (final entry in freezeEntries)
                            SizedBox(
                              width: 210,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Flexible(
                                    child: Text(
                                      entry.key,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: wc.textSecondary,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    entry.value,
                                    style: monoStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: wc.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: widget.onPlotRelatedPids,
                        icon: const Icon(Icons.show_chart_rounded, size: 17),
                        label: const Text('Plot Related PIDs'),
                      ),
                      if (dtc.isCascadedSymptom &&
                          widget.onJumpRootCause != null)
                        OutlinedButton.icon(
                          onPressed: widget.onJumpRootCause,
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(
                            'Jump to Root Cause (${dtc.suspectedRootCauseEcu})',
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusPill(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: monoStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

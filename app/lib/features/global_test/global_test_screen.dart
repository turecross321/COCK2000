import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';
import 'bus_topology_painter.dart';

/// Defaults to `false` (Clean ECU Table); `true` shows [BusTopologyView].
final _isTopologyViewProvider = StateProvider<bool>((ref) => false);

/// Selected computer category filter (`ALL`, `Powertrain`, `Chassis & Safety`,
/// `Body & Comfort`, `Infotainment & Assist`).
final _ecuCategoryFilterProvider = StateProvider<String>((ref) => 'ALL');

String _ecuCategoryFor(EcuNode ecu) {
  final f = ecu.family.toLowerCase();
  final id = ecu.id.toLowerCase();
  if (f.contains('powertrain') ||
      f.contains('engine') ||
      f.contains('gearbox') ||
      id.contains('edc') ||
      id.contains('ecm') ||
      id.contains('tcm') ||
      id.contains('bva')) {
    return 'Powertrain';
  }
  if (f.contains('chassis') ||
      f.contains('safety') ||
      f.contains('braking') ||
      f.contains('steering') ||
      id.contains('abs') ||
      id.contains('esp') ||
      id.contains('airbag') ||
      id.contains('dae')) {
    return 'Chassis & Safety';
  }
  if (f.contains('infotainment') ||
      f.contains('telematics') ||
      f.contains('assist') ||
      f.contains('audio') ||
      id.contains('radio') ||
      id.contains('aas') ||
      id.contains('bsr')) {
    return 'Infotainment & Assist';
  }
  return 'Body & Comfort';
}

class GlobalTestScreen extends ConsumerWidget {
  const GlobalTestScreen({super.key});

  void _openEcuWorkspace(WidgetRef ref, EcuNode ecu) {
    ref.read(selectedEcuIdProvider.notifier).state = ecu.id;
    ref.read(activeDestinationProvider.notifier).state =
        AppDestination.ecuWorkspace;
  }

  Future<void> _showClearAllModal(
    BuildContext context,
    WidgetRef ref,
    List<EcuNode> ecusWithFaults,
    int totalDtcs,
  ) async {
    final wc = context.workshopColors;
    final vehicle = ref.read(activeGarageVehicleProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: wc.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: wc.borderSubtle),
          ),
          title: const Text('Clear all faults?'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'A pre-clear snapshot will be saved for ${vehicle.make} ${vehicle.model} (${vehicle.vin}) before sending UDS 0x14 FF FF.',
                    style: TextStyle(fontSize: 13, color: wc.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  Divider(height: 1, color: wc.borderSubtle),
                  for (final ecu in ecusWithFaults) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ecu.name,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  ecu.dtcs.map((d) => d.code).join(', '),
                                  style: monoStyle(
                                    fontSize: 12,
                                    color: wc.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'}',
                            style: monoStyle(
                              fontSize: 12,
                              color: wc.statusFault,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: wc.borderSubtle),
                  ],
                ],
              ),
            ),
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
        );
      },
    );

    if (confirmed == true) {
      await ref.read(ecuNodesProvider.notifier).clearAllDtcs();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Cleared $totalDtcs ${totalDtcs == 1 ? 'fault' : 'faults'} across ${ecusWithFaults.length} ECU(s).',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final ecus = ref.watch(ecuNodesProvider);
    final isRunning = ref.watch(globalTestRunningProvider);
    final progress = ref.watch(globalTestProgressProvider);
    final selectedEcuId = ref.watch(selectedEcuIdProvider);
    final isTopology = ref.watch(_isTopologyViewProvider);
    final selectedCategory = ref.watch(_ecuCategoryFilterProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final activeVehicle = ref.watch(activeGarageVehicleProvider);

    const categories = <String>[
      'ALL',
      'Powertrain',
      'Chassis & Safety',
      'Body & Comfort',
      'Infotainment & Assist',
    ];
    final filteredEcus = selectedCategory == 'ALL'
        ? ecus
        : ecus.where((e) => _ecuCategoryFor(e) == selectedCategory).toList();

    final presentCount =
        ecus.where((e) => e.status == EcuScanStatus.present).length;
    final ecusWithFaults = ecus.where((e) => e.dtcCount > 0).toList();
    final totalDtcs = ecus.fold<int>(0, (sum, e) => sum + e.dtcCount);

    // Cross-ECU Root-Cause Correlation detection
    _CorrelationMatch? correlation;
    for (final ecu in ecus) {
      for (final dtc in ecu.dtcs) {
        if (dtc.isCascadedSymptom && dtc.suspectedRootCauseEcu != null) {
          final rootEcu = ecus.cast<EcuNode?>().firstWhere(
                (e) => e?.id == dtc.suspectedRootCauseEcu,
                orElse: () => null,
              );
          if (rootEcu != null && rootEcu.dtcs.isNotEmpty) {
            correlation = _CorrelationMatch(
              symptomEcu: ecu,
              symptomDtc: dtc,
              rootCauseEcu: rootEcu,
              primaryDtc: rootEcu.dtcs.first,
            );
            break;
          }
        }
      }
      if (correlation != null) break;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Single clean header row
          Wrap(
            spacing: 16,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => ref
                        .read(activeDestinationProvider.notifier)
                        .state = AppDestination.garage,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.arrow_back_rounded,
                            size: 14,
                            color: wc.textSecondary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Garage · ${activeVehicle.make} ${activeVehicle.model}',
                            style: TextStyle(
                              fontSize: 12,
                              color: wc.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        'Computers',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(width: 14),
                      Text(
                        '$presentCount / ${ecus.length} responding · $totalDtcs ${totalDtcs == 1 ? 'fault' : 'faults'}',
                        style: monoStyle(
                          fontSize: 12.5,
                          color: wc.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _ViewModeToggle(
                    isTopology: isTopology,
                    onChanged: (v) =>
                        ref.read(_isTopologyViewProvider.notifier).state = v,
                  ),
                  if (totalDtcs > 0)
                    TextButton(
                      onPressed: isRunning
                          ? null
                          : () => _showClearAllModal(
                                context,
                                ref,
                                ecusWithFaults,
                                totalDtcs,
                              ),
                      style: TextButton.styleFrom(
                        foregroundColor: wc.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                      child: const Text('Clear Faults'),
                    ),
                  if (isRunning)
                    OutlinedButton(
                      onPressed: () => ref
                          .read(ecuNodesProvider.notifier)
                          .stopGlobalTest(),
                      child: const Text('Stop'),
                    )
                  else
                    FilledButton(
                      onPressed: () => ref
                          .read(ecuNodesProvider.notifier)
                          .startGlobalTest(),
                      child: const Text('Full Scan'),
                    ),
                ],
              ),
            ],
          ),

          // Category filter tabs (click a category or view all computers)
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final cat in categories) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => ref
                        .read(_ecuCategoryFilterProvider.notifier)
                        .state = cat,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: selectedCategory == cat
                                ? wc.accentCobalt
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: Text(
                        cat == 'ALL' ? 'All (${ecus.length})' : cat,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: selectedCategory == cat
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: selectedCategory == cat
                              ? wc.textPrimary
                              : wc.statusMuted,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),

          // Hairline progress bar while scanning
          if (isRunning)
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: progress),
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) {
                return LinearProgressIndicator(
                  value: value,
                  minHeight: 2,
                  backgroundColor: wc.borderSubtle,
                  valueColor: AlwaysStoppedAnimation<Color>(wc.accentCobalt),
                );
              },
            )
          else
            Divider(height: 1, color: wc.borderSubtle),

          // Quiet single-line root-cause callout strip
          if (correlation != null) ...[
            const SizedBox(height: 14),
            _RootCauseStrip(
              match: correlation,
              onInspect: () => _openEcuWorkspace(ref, correlation!.rootCauseEcu),
            ),
          ],

          const SizedBox(height: 14),

          // Main Content: Clean ECU Table (default) or Minimal Topology
          Expanded(
            child: isTopology
                ? BusTopologyView(
                    ecus: ecus,
                    selectedEcuId: selectedEcuId,
                    isScanning: isRunning,
                    adapterCapabilities: adapter?.capabilities,
                    onSelectEcu: (ecu) => _openEcuWorkspace(ref, ecu),
                  )
                : _CleanEcuTable(
                    ecus: filteredEcus,
                    selectedEcuId: selectedEcuId,
                    onSelectEcu: (ecu) => _openEcuWorkspace(ref, ecu),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ViewModeToggle extends StatelessWidget {
  final bool isTopology;
  final ValueChanged<bool> onChanged;

  const _ViewModeToggle({
    required this.isTopology,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: wc.surfaceInset,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: wc.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SegmentButton(
            label: 'List',
            selected: !isTopology,
            onTap: () => onChanged(false),
          ),
          _SegmentButton(
            label: 'Topology',
            selected: isTopology,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? wc.surfaceCard : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? wc.textPrimary : wc.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _CorrelationMatch {
  final EcuNode symptomEcu;
  final DtcItem symptomDtc;
  final EcuNode rootCauseEcu;
  final DtcItem primaryDtc;

  const _CorrelationMatch({
    required this.symptomEcu,
    required this.symptomDtc,
    required this.rootCauseEcu,
    required this.primaryDtc,
  });
}

class _RootCauseStrip extends StatelessWidget {
  final _CorrelationMatch match;
  final VoidCallback onInspect;

  const _RootCauseStrip({
    required this.match,
    required this.onInspect,
  });

  String _shortName(EcuNode ecu) {
    if (ecu.id.startsWith('ESP')) return 'ESP';
    if (ecu.id.startsWith('EDC')) return 'Engine';
    return ecu.id;
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: wc.borderSubtle),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: wc.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${_shortName(match.symptomEcu)} ${match.symptomDtc.code} likely caused by ${_shortName(match.rootCauseEcu)} ${match.primaryDtc.code}',
              style: TextStyle(fontSize: 13, color: wc.textPrimary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          TextButton(
            onPressed: onInspect,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text('Inspect ${match.rootCauseEcu.id}'),
          ),
        ],
      ),
    );
  }
}

class _CleanEcuTable extends StatelessWidget {
  final List<EcuNode> ecus;
  final String selectedEcuId;
  final ValueChanged<EcuNode> onSelectEcu;

  const _CleanEcuTable({
    required this.ecus,
    required this.selectedEcuId,
    required this.onSelectEcu,
  });

  String _busShort(EcuBus bus) {
    switch (bus) {
      case EcuBus.hsCan:
        return 'HS-CAN';
      case EcuBus.lsCan:
        return 'LS-CAN';
      case EcuBus.kLine:
        return 'K-Line';
      case EcuBus.vanViaBsi:
        return 'VAN';
      case EcuBus.doip:
        return 'DoIP';
    }
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 760;

        return Container(
          decoration: BoxDecoration(
            color: wc.surfaceCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: wc.borderSubtle),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Column headers
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      const SizedBox(width: 19), // aligns past 7px dot + 12px gap
                      Expanded(
                        flex: 3,
                        child: Text(
                          'ECU',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                      if (wide) ...[
                        const SizedBox(width: 16),
                        SizedBox(
                          width: 150,
                          child: Text(
                            'BUS / ID',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 3,
                          child: Text(
                            'IDENTIFICATION',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      ],
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 84,
                        child: Text(
                          'STATUS',
                          textAlign: TextAlign.right,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: wc.borderSubtle),
                Expanded(
                  child: ListView.separated(
                    itemCount: ecus.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: wc.borderSubtle),
                    itemBuilder: (context, index) {
                      final ecu = ecus[index];
                      final isSelected = ecu.id == selectedEcuId;
                      final isPresent = ecu.status == EcuScanStatus.present;
                      final isInteractive =
                          isPresent || ecu.status == EcuScanStatus.error;
                      final hasActive =
                          ecu.dtcs.any((d) => d.active || d.confirmed);
                      final txHex = ecu.txId.toRadixString(16).toUpperCase();
                      final rxHex = ecu.rxId.toRadixString(16).toUpperCase();
                      final busAndId = '${_busShort(ecu.bus)} · $txHex/$rxHex';

                      final Color dotColor;
                      final String statusText;
                      final Color statusColor;

                      switch (ecu.status) {
                        case EcuScanStatus.pending:
                          dotColor = wc.statusMuted;
                          statusText = 'Pending';
                          statusColor = wc.textSecondary;
                          break;
                        case EcuScanStatus.scanning:
                          dotColor = wc.accentCobalt;
                          statusText = 'Scanning…';
                          statusColor = wc.textSecondary;
                          break;
                        case EcuScanStatus.present:
                          if (ecu.dtcCount > 0) {
                            dotColor =
                                hasActive ? wc.statusFault : wc.statusWarn;
                            statusText =
                                '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'}';
                            statusColor = dotColor;
                          } else {
                            dotColor = wc.statusOk;
                            statusText = 'OK';
                            statusColor = wc.textSecondary;
                          }
                          break;
                        case EcuScanStatus.absent:
                          dotColor = wc.statusMuted;
                          statusText = 'Absent';
                          statusColor = wc.textSecondary;
                          break;
                        case EcuScanStatus.error:
                          dotColor = wc.statusFault;
                          statusText = 'Error';
                          statusColor = wc.statusFault;
                          break;
                      }

                      return Opacity(
                        opacity: ecu.status == EcuScanStatus.absent ? 0.55 : 1,
                        child: InkWell(
                          onTap: isInteractive ? () => onSelectEcu(ecu) : null,
                          child: Container(
                            color: isSelected
                                ? wc.accentCobalt.withValues(alpha: 0.06)
                                : Colors.transparent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 13,
                            ),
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
                                Expanded(
                                  flex: 3,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        ecu.name,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                          color: wc.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (!wide) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          '$busAndId${ecu.identification != null ? ' · ${ecu.identification}' : ''}',
                                          style: monoStyle(
                                            fontSize: 11.5,
                                            color: wc.textSecondary,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (wide) ...[
                                  const SizedBox(width: 16),
                                  SizedBox(
                                    width: 150,
                                    child: Text(
                                      busAndId,
                                      style: monoStyle(
                                        fontSize: 12,
                                        color: wc.textSecondary,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    flex: 3,
                                    child: Text(
                                      ecu.identification ?? '—',
                                      style: monoStyle(
                                        fontSize: 12,
                                        color: wc.textSecondary,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 16),
                                SizedBox(
                                  width: 84,
                                  child: Text(
                                    statusText,
                                    textAlign: TextAlign.right,
                                    style: monoStyle(
                                      fontSize: 12.5,
                                      fontWeight: ecu.dtcCount > 0
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: statusColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';
import 'bus_topology_painter.dart';

enum _MatrixFilter { all, faults, hsCan, lsCan }

final _isTopologyViewProvider = StateProvider<bool>((ref) => true);
final _matrixFilterProvider =
    StateProvider<_MatrixFilter>((ref) => _MatrixFilter.all);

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
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: wc.borderActive),
          ),
          title: Row(
            children: [
              Icon(Icons.cleaning_services_outlined, color: wc.statusCaution),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('Clear All Vehicle Faults?'),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: wc.statusOkBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: wc.statusOk.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.verified_user_outlined,
                            size: 18, color: wc.statusOk),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Pre-clear diagnostic snapshot will be archived for ${vehicle.make} ${vehicle.model} (${vehicle.vin}) before sending UDS 0x14 FF FF.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: wc.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'PRE-CLEAR SNAPSHOT SUMMARY ($totalDtcs DTCs across ${ecusWithFaults.length} ECUs)',
                    style: monoStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: wc.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final ecu in ecusWithFaults)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: wc.surfaceInset,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: wc.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  ecu.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              Text(
                                '${ecu.dtcCount} DTC${ecu.dtcCount == 1 ? '' : 's'}',
                                style: monoStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: wc.statusFault,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final dtc in ecu.dtcs)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (dtc.active || dtc.confirmed)
                                        ? wc.statusFaultBg
                                        : wc.statusWarnBg,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: ((dtc.active || dtc.confirmed)
                                              ? wc.statusFault
                                              : wc.statusWarn)
                                          .withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Text(
                                    dtc.code,
                                    style: monoStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: (dtc.active || dtc.confirmed)
                                          ? wc.statusFault
                                          : wc.statusWarn,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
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
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('Archive & Clear All'),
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
              'Archived snapshot & cleared $totalDtcs fault(s) across ${ecusWithFaults.length} ECU(s).',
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
    final filter = ref.watch(_matrixFilterProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final vehicle = ref.watch(activeGarageVehicleProvider);

    final scannedCount = ecus
        .where((e) =>
            e.status == EcuScanStatus.present ||
            e.status == EcuScanStatus.absent ||
            e.status == EcuScanStatus.error)
        .length;
    final presentCount =
        ecus.where((e) => e.status == EcuScanStatus.present).length;
    final ecusWithFaults = ecus.where((e) => e.dtcCount > 0).toList();
    final totalDtcs = ecus.fold<int>(0, (sum, e) => sum + e.dtcCount);
    final activeDtcs = ecus.fold<int>(
      0,
      (sum, e) => sum + e.dtcs.where((d) => d.active || d.confirmed).length,
    );
    final pendingDtcs = totalDtcs - activeDtcs;

    // Cross-ECU Root-Cause Correlation detection
    final cascadedPairs = <_CorrelationMatch>[];
    for (final ecu in ecus) {
      for (final dtc in ecu.dtcs) {
        if (dtc.isCascadedSymptom && dtc.suspectedRootCauseEcu != null) {
          final rootEcu = ecus.cast<EcuNode?>().firstWhere(
                (e) => e?.id == dtc.suspectedRootCauseEcu,
                orElse: () => null,
              );
          if (rootEcu != null && rootEcu.dtcs.isNotEmpty) {
            cascadedPairs.add(
              _CorrelationMatch(
                symptomEcu: ecu,
                symptomDtc: dtc,
                rootCauseEcu: rootEcu,
                primaryDtc: rootEcu.dtcs.first,
              ),
            );
          }
        }
      }
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top Header Bar
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: wc.surfaceCard,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: wc.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.hub_outlined,
                                size: 20, color: wc.accentCobalt),
                            const SizedBox(width: 8),
                            Text(
                              'Global Test · ${vehicle.make} ${vehicle.model}',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${vehicle.architecture} · $presentCount responding · $activeDtcs active · $pendingDtcs pending',
                          style: monoStyle(
                            fontSize: 12,
                            color: wc.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // View Mode Segmented Toggle
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment<bool>(
                              value: true,
                              icon: Icon(Icons.account_tree_outlined, size: 16),
                              label: Text('Bus Topology'),
                            ),
                            ButtonSegment<bool>(
                              value: false,
                              icon: Icon(Icons.table_rows_outlined, size: 16),
                              label: Text('ECU Matrix'),
                            ),
                          ],
                          selected: {isTopology},
                          onSelectionChanged: (sel) {
                            ref.read(_isTopologyViewProvider.notifier).state =
                                sel.first;
                          },
                        ),
                        // Clear All Faults Button
                        OutlinedButton.icon(
                          onPressed: totalDtcs > 0 && !isRunning
                              ? () => _showClearAllModal(
                                    context,
                                    ref,
                                    ecusWithFaults,
                                    totalDtcs,
                                  )
                              : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor:
                                totalDtcs > 0 ? wc.statusFault : wc.textSecondary,
                            side: BorderSide(
                              color: totalDtcs > 0
                                  ? wc.statusFault.withValues(alpha: 0.6)
                                  : wc.borderSubtle,
                            ),
                          ),
                          icon: const Icon(Icons.cleaning_services_outlined,
                              size: 16),
                          label: Text(
                            totalDtcs > 0
                                ? 'Clear All Faults ($totalDtcs)'
                                : 'No Faults',
                          ),
                        ),
                        // Start / Rescan / Stop Button
                        if (isRunning)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: wc.statusWarn,
                              foregroundColor: Colors.black,
                            ),
                            onPressed: () => ref
                                .read(ecuNodesProvider.notifier)
                                .stopGlobalTest(),
                            icon: const Icon(Icons.stop_circle_outlined,
                                size: 18),
                            label: const Text('Stop Scan'),
                          )
                        else
                          FilledButton.icon(
                            onPressed: () => ref
                                .read(ecuNodesProvider.notifier)
                                .startGlobalTest(),
                            icon: Icon(
                              scannedCount > 0
                                  ? Icons.refresh
                                  : Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(
                              scannedCount > 0 ? 'Rescan' : 'Start Global Test',
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // Animated Progress Bar
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: TweenAnimationBuilder<double>(
                          tween: Tween<double>(end: progress),
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, _) {
                            return LinearProgressIndicator(
                              value: value,
                              minHeight: 7,
                              backgroundColor: wc.surfaceInset,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                isRunning
                                    ? wc.statusBus
                                    : (totalDtcs > 0
                                        ? wc.statusWarn
                                        : wc.statusOk),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '$scannedCount / ${ecus.length} ECUs',
                      style: monoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isRunning ? wc.statusBus : wc.textPrimary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Cross-ECU Root-Cause Correlation Banner
          if (cascadedPairs.isNotEmpty) ...[
            const SizedBox(height: 12),
            _RootCauseCorrelationBanner(
              match: cascadedPairs.first,
              onInspectRootCause: () =>
                  _openEcuWorkspace(ref, cascadedPairs.first.rootCauseEcu),
            ),
          ],

          const SizedBox(height: 12),

          // Main Content: Bus Topology or ECU Matrix Table
          Expanded(
            child: isTopology
                ? BusTopologyView(
                    ecus: ecus,
                    selectedEcuId: selectedEcuId,
                    isScanning: isRunning,
                    adapterCapabilities: adapter?.capabilities,
                    onSelectEcu: (ecu) => _openEcuWorkspace(ref, ecu),
                  )
                : _EcuMatrixView(
                    ecus: ecus,
                    filter: filter,
                    selectedEcuId: selectedEcuId,
                    onFilterChanged: (f) =>
                        ref.read(_matrixFilterProvider.notifier).state = f,
                    onSelectEcu: (ecu) => _openEcuWorkspace(ref, ecu),
                  ),
          ),
        ],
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

class _RootCauseCorrelationBanner extends StatelessWidget {
  final _CorrelationMatch match;
  final VoidCallback onInspectRootCause;

  const _RootCauseCorrelationBanner({
    required this.match,
    required this.onInspectRootCause,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: wc.statusWarnBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: wc.statusWarn.withValues(alpha: 0.65)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: wc.statusWarn.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.auto_graph_rounded,
                    size: 18, color: wc.statusWarn),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'CROSS-ECU ROOT-CAUSE CORRELATION',
                          style: monoStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: wc.statusWarn,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    RichText(
                      text: TextSpan(
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontSize: 13,
                            ),
                        children: [
                          TextSpan(
                            text: '${match.symptomEcu.id} (${match.symptomDtc.code})',
                            style: monoStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: wc.textPrimary,
                            ),
                          ),
                          const TextSpan(
                            text:
                                ' is likely a cascaded U-code symptom triggered by primary fault ',
                          ),
                          TextSpan(
                            text:
                                '${match.rootCauseEcu.id} (${match.primaryDtc.code})',
                            style: monoStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: wc.statusFault,
                            ),
                          ),
                          const TextSpan(
                            text: '. Diagnose the primary ECU first.',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: wc.statusWarn,
              foregroundColor: Colors.black,
            ),
            onPressed: onInspectRootCause,
            icon: const Icon(Icons.arrow_forward_rounded, size: 16),
            label: Text('Inspect ${match.rootCauseEcu.id}'),
          ),
        ],
      ),
    );
  }
}

class _EcuMatrixView extends StatelessWidget {
  final List<EcuNode> ecus;
  final _MatrixFilter filter;
  final String selectedEcuId;
  final ValueChanged<_MatrixFilter> onFilterChanged;
  final ValueChanged<EcuNode> onSelectEcu;

  const _EcuMatrixView({
    required this.ecus,
    required this.filter,
    required this.selectedEcuId,
    required this.onFilterChanged,
    required this.onSelectEcu,
  });

  String _busLabel(EcuBus bus) {
    switch (bus) {
      case EcuBus.hsCan:
        return 'HS-CAN 500k';
      case EcuBus.lsCan:
        return 'LS-CAN 125k';
      case EcuBus.kLine:
        return 'K-Line Mux';
      case EcuBus.vanViaBsi:
        return 'VAN via BSI';
      case EcuBus.doip:
        return 'DoIP';
    }
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final filtered = ecus.where((e) {
      switch (filter) {
        case _MatrixFilter.all:
          return true;
        case _MatrixFilter.faults:
          return e.dtcCount > 0;
        case _MatrixFilter.hsCan:
          return e.bus == EcuBus.hsCan;
        case _MatrixFilter.lsCan:
          return e.bus == EcuBus.lsCan;
      }
    }).toList();

    final faultEcuCount = ecus.where((e) => e.dtcCount > 0).length;

    return Container(
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: wc.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilterChip(
                  label: Text('All (${ecus.length})'),
                  selected: filter == _MatrixFilter.all,
                  onSelected: (_) => onFilterChanged(_MatrixFilter.all),
                ),
                FilterChip(
                  label: Text('With Faults ($faultEcuCount)'),
                  selected: filter == _MatrixFilter.faults,
                  onSelected: (_) => onFilterChanged(_MatrixFilter.faults),
                ),
                FilterChip(
                  label: const Text('HS-CAN 500k'),
                  selected: filter == _MatrixFilter.hsCan,
                  onSelected: (_) => onFilterChanged(_MatrixFilter.hsCan),
                ),
                FilterChip(
                  label: const Text('LS-CAN 125k'),
                  selected: filter == _MatrixFilter.lsCan,
                  onSelected: (_) => onFilterChanged(_MatrixFilter.lsCan),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final ecu = filtered[index];
                final isSelected = ecu.id == selectedEcuId;
                final isPresent = ecu.status == EcuScanStatus.present;
                final hasActive = ecu.dtcs.any((d) => d.active || d.confirmed);
                final txHex = '0x${ecu.txId.toRadixString(16).toUpperCase()}';
                final rxHex = '0x${ecu.rxId.toRadixString(16).toUpperCase()}';

                final Color badgeColor;
                final String badgeText;
                switch (ecu.status) {
                  case EcuScanStatus.pending:
                    badgeColor = wc.statusMuted;
                    badgeText = 'PENDING';
                    break;
                  case EcuScanStatus.scanning:
                    badgeColor = wc.statusBus;
                    badgeText = 'SCANNING';
                    break;
                  case EcuScanStatus.present:
                    if (ecu.dtcCount > 0) {
                      badgeColor = hasActive ? wc.statusFault : wc.statusWarn;
                      badgeText = '${ecu.dtcCount} DTC${ecu.dtcCount == 1 ? '' : 's'}';
                    } else {
                      badgeColor = wc.statusOk;
                      badgeText = 'OK · 0 DTCs';
                    }
                    break;
                  case EcuScanStatus.absent:
                    badgeColor = wc.statusMuted;
                    badgeText = 'ABSENT';
                    break;
                  case EcuScanStatus.error:
                    badgeColor = wc.statusFault;
                    badgeText = 'ERROR';
                    break;
                }

                return InkWell(
                  onTap: isPresent ? () => onSelectEcu(ecu) : null,
                  child: Container(
                    color: isSelected
                        ? wc.accentCobalt.withValues(alpha: 0.08)
                        : Colors.transparent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: badgeColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                ecu.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                ecu.identification ?? ecu.family,
                                style: monoStyle(
                                  fontSize: 11.5,
                                  color: wc.textSecondary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: wc.surfaceElevated,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: wc.borderSubtle),
                          ),
                          child: Text(
                            _busLabel(ecu.bus),
                            style: monoStyle(
                              fontSize: 11,
                              color: wc.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 110,
                          child: Text(
                            '$txHex / $rxHex',
                            style: monoStyle(
                              fontSize: 12,
                              color: wc.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          width: 96,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badgeText,
                            style: monoStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: badgeColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: isPresent
                              ? wc.textSecondary
                              : wc.borderSubtle,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

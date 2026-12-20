import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';
import '../ecu_workspace/ecu_workspace_screen.dart';
import 'bus_topology_painter.dart';

final _isTopologyViewProvider = StateProvider<bool>((ref) => false);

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

IconData _iconForEcu(EcuNode ecu) {
  final id = ecu.id.toLowerCase();
  if (id.contains('edc') || id.contains('ecm')) return Icons.engineering_rounded;
  if (id.contains('tcm') || id.contains('bva')) return Icons.tune_rounded;
  if (id.contains('abs') || id.contains('esp')) return Icons.tire_repair_rounded;
  if (id.contains('airbag')) return Icons.health_and_safety_rounded;
  if (id.contains('dae')) return Icons.explore_rounded;
  if (id.contains('bsi')) return Icons.hub_rounded;
  if (id.contains('comb')) return Icons.speed_rounded;
  if (id.contains('clim')) return Icons.ac_unit_rounded;
  if (id.contains('com200')) return Icons.toggle_on_rounded;
  if (id.contains('radio')) return Icons.radio_rounded;
  if (id.contains('aas')) return Icons.sensors_rounded;
  if (id.contains('bsr')) return Icons.rv_hookup_rounded;
  return Icons.memory_rounded;
}

String _humanTitleForEcu(EcuNode ecu) {
  final id = ecu.id.toLowerCase();
  if (id.contains('bsi')) return 'Main Body Computer (BSI)';
  if (id.contains('edc') || id.contains('ecm')) return 'Engine';
  if (id.contains('tcm') || id.contains('bva')) return 'Gearbox';
  if (id.contains('abs') || id.contains('esp')) return 'ABS / ESP Brakes';
  if (id.contains('airbag')) return 'Airbags & Seatbelts';
  if (id.contains('dae')) return 'Power Steering';
  if (id.contains('comb')) return 'Dashboard & Gauges';
  if (id.contains('clim')) return 'Climate & A/C';
  if (id.contains('com200')) return 'Steering Column Stalks';
  if (id.contains('radio')) return 'Radio & Display';
  if (id.contains('aas')) return 'Parking Sensors';
  if (id.contains('bsr')) return 'Towbar / Trailer';
  return ecu.name;
}

String _descriptionForEcu(EcuNode ecu) {
  final id = ecu.id.toLowerCase();
  if (id.contains('bsi')) {
    return 'Locks, lights, wipers, immobilizer & bus gateway';
  }
  if (id.contains('edc') || id.contains('ecm')) {
    return 'Fuel injection, turbo boost, EGR & DPF/FAP';
  }
  if (id.contains('tcm') || id.contains('bva')) {
    return 'Automatic / EGS gear shifts & clutch actuator';
  }
  if (id.contains('abs') || id.contains('esp')) {
    return 'Wheel speed sensors, anti-lock braking & stability';
  }
  if (id.contains('airbag')) {
    return 'Front/side airbags, pretensioners & impact sensors';
  }
  if (id.contains('dae')) {
    return 'Electric steering assist motor & angle sensor';
  }
  if (id.contains('comb')) {
    return 'Speedometer, odometer, trip computer & warnings';
  }
  if (id.contains('clim')) {
    return 'Cabin temperature, A/C compressor & blower fan';
  }
  if (id.contains('com200')) {
    return 'Indicator/wiper stalks, horn & key transponder';
  }
  if (id.contains('radio')) {
    return 'Audio head unit, Bluetooth & multifunction screen';
  }
  if (id.contains('aas')) {
    return 'Front & rear bumper ultrasonic parking sensors';
  }
  if (id.contains('bsr')) {
    return 'Towbar lighting relay & trailer detection';
  }
  return '${ecu.family} control module (${ecu.protocol})';
}

class GlobalTestScreen extends ConsumerWidget {
  const GlobalTestScreen({super.key});

  void _openEcuWorkspace(WidgetRef ref, EcuNode ecu) {
    ref.read(selectedEcuIdProvider.notifier).state = ecu.id;
    ref.read(ecuMenuSectionProvider.notifier).state = null;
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
      builder: (ctx) => AlertDialog(
        title: const Text('Clear all faults?'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'A pre-clear snapshot will be saved for ${vehicle.make} ${vehicle.model} (${vehicle.vin}) before clearing.',
                  style: TextStyle(fontSize: 13, color: wc.textSecondary),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: wc.borderSubtle),
                for (final ecu in ecusWithFaults) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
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
                              Text(
                                ecu.dtcs.map((d) => d.code).join(', '),
                                style: monoStyle(
                                  fontSize: 11.5,
                                  color: wc.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'}',
                          style: monoStyle(fontSize: 12, color: wc.statusFault),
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
      ),
    );

    if (confirmed == true) {
      await ref.read(ecuNodesProvider.notifier).clearAllDtcs();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final ecus = ref.watch(ecuNodesProvider);
    final isRunning = ref.watch(globalTestRunningProvider);
    final progress = ref.watch(globalTestProgressProvider);
    final scanStage = ref.watch(globalScanStageProvider);
    final selectedEcuId = ref.watch(selectedEcuIdProvider);
    final isTopology = ref.watch(_isTopologyViewProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final vehicle = ref.watch(activeGarageVehicleProvider);

    final presentCount =
        ecus.where((e) => e.status == EcuScanStatus.present).length;
    final scannedCount =
        ecus.where((e) => e.status != EcuScanStatus.pending).length;
    final hasBeenScanned = scannedCount > 0;
    final ecusWithFaults = ecus.where((e) => e.dtcCount > 0).toList();
    final totalDtcs = ecus.fold<int>(0, (sum, e) => sum + e.dtcCount);

    // Cross-ECU Root-Cause Correlation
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 680;
        final pad = compact ? 16.0 : 28.0;
        final cols = constraints.maxWidth >= 980
            ? 3
            : constraints.maxWidth >= 620
                ? 2
                : 1;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Vehicle Hero + Primary Full Scan Bar (DiagBox-inspired)
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 20, pad, 14),
              child: Row(
                children: [
                  if (vehicle.imageAssetPath != null && !compact) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 96,
                        height: 64,
                        child: Image.asset(
                          vehicle.imageAssetPath!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              Container(color: wc.surfaceInset),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${vehicle.make} ${vehicle.model}',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          hasBeenScanned
                              ? '${vehicle.vin} · $presentCount / ${ecus.length} responding · $totalDtcs ${totalDtcs == 1 ? 'fault' : 'faults'}'
                              : '${vehicle.vin} · ${ecus.length} computers · Not scanned yet',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoStyle(
                            fontSize: 12,
                            color: wc.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (!compact) ...[
                    TextButton(
                      onPressed: () => ref
                          .read(activeDestinationProvider.notifier)
                          .state = AppDestination.dpfCenter,
                      child: const Text('DPF / FAP'),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: () => ref
                          .read(_isTopologyViewProvider.notifier)
                          .state = !isTopology,
                      child: Text(isTopology ? 'Cards' : 'Topology'),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (totalDtcs > 0) ...[
                    TextButton(
                      onPressed: isRunning
                          ? null
                          : () => _showClearAllModal(
                                context,
                                ref,
                                ecusWithFaults,
                                totalDtcs,
                              ),
                      child: const Text('Clear Faults'),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (isRunning)
                    OutlinedButton(
                      onPressed: () => ref
                          .read(ecuNodesProvider.notifier)
                          .stopGlobalTest(),
                      child: const Text('Stop Scan'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => ref
                          .read(ecuNodesProvider.notifier)
                          .startGlobalTest(),
                      icon: const Icon(Icons.radar_rounded, size: 17),
                      label: const Text('Full Scan'),
                    ),
                ],
              ),
            ),

            if (isRunning)
              TweenAnimationBuilder<double>(
                tween: Tween<double>(
                  end: scanStage.total > 0 ? scanStage.progress : progress,
                ),
                duration: const Duration(milliseconds: 240),
                builder: (_, value, __) => LinearProgressIndicator(
                  value: value,
                  minHeight: 3,
                  backgroundColor: wc.borderSubtle,
                  valueColor: AlwaysStoppedAnimation<Color>(wc.accentCobalt),
                ),
              )
            else
              Divider(height: 1, color: wc.borderSubtle),

            // Live Step-by-Step Scan Progress / Completion Banner
            if (isRunning || scanStage.completed || scanStage.cancelled)
              Padding(
                padding: EdgeInsets.fromLTRB(pad, 14, pad, 0),
                child: _ScanStatusBanner(
                  stage: scanStage,
                  isRunning: isRunning,
                  fallbackProgress: progress,
                  onDismiss: () => ref
                      .read(globalScanStageProvider.notifier)
                      .state = const GlobalScanStage(),
                ),
              ),

            // Quiet single-line correlation note
            if (correlation != null)
              Padding(
                padding: EdgeInsets.fromLTRB(pad, 14, pad, 0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: wc.surfaceCard,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: wc.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: wc.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${correlation.symptomEcu.id} ${correlation.symptomDtc.code} likely caused by ${correlation.rootCauseEcu.name} ${correlation.primaryDtc.code}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: wc.textPrimary,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            _openEcuWorkspace(ref, correlation!.rootCauseEcu),
                        child: const Text('Inspect'),
                      ),
                    ],
                  ),
                ),
              ),

            // Main Content: Big Computer Cards Grid (default) or Bus Topology
            Expanded(
              child: isTopology
                  ? Padding(
                      padding: EdgeInsets.all(pad),
                      child: BusTopologyView(
                        ecus: ecus,
                        selectedEcuId: selectedEcuId,
                        isScanning: isRunning,
                        adapterCapabilities: adapter?.capabilities,
                        onSelectEcu: (ecu) => _openEcuWorkspace(ref, ecu),
                      ),
                    )
                  : GridView.builder(
                      padding: EdgeInsets.fromLTRB(pad, 18, pad, 28),
                      itemCount: ecus.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                        childAspectRatio: compact ? 1.85 : 1.55,
                      ),
                      itemBuilder: (context, index) {
                        final ecu = ecus[index];
                        return _BigComputerCard(
                          ecu: ecu,
                          category: _ecuCategoryFor(ecu),
                          onTap: () => _openEcuWorkspace(ref, ecu),
                          onScan: () => ref
                              .read(ecuNodesProvider.notifier)
                              .scanSingleEcu(ecu.id, force: true),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _BigComputerCard extends StatefulWidget {
  final EcuNode ecu;
  final String category;
  final VoidCallback onTap;
  final VoidCallback onScan;

  const _BigComputerCard({
    required this.ecu,
    required this.category,
    required this.onTap,
    required this.onScan,
  });

  @override
  State<_BigComputerCard> createState() => _BigComputerCardState();
}

class _BigComputerCardState extends State<_BigComputerCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final ecu = widget.ecu;
    final isAbsent = ecu.status == EcuScanStatus.absent;
    final isScanning = ecu.status == EcuScanStatus.scanning;
    final hasFaults = ecu.dtcCount > 0;

    final Color dotColor;
    final String statusLabel;
    if (isScanning) {
      dotColor = c.accentCobalt;
      statusLabel = 'Checking dialogue...';
    } else if (hasFaults) {
      dotColor = c.statusFault;
      statusLabel = '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'Fault' : 'Faults'}';
    } else if (ecu.status == EcuScanStatus.present) {
      dotColor = c.statusOk;
      statusLabel = 'Dialogue OK · No faults';
    } else if (isAbsent) {
      dotColor = c.statusMuted;
      statusLabel = 'No dialogue';
    } else {
      dotColor = c.statusMuted;
      statusLabel = 'Not scanned yet';
    }

    final txHex = ecu.txId.toRadixString(16).toUpperCase().padLeft(3, '0');
    final rxHex = ecu.rxId.toRadixString(16).toUpperCase().padLeft(3, '0');

    return MouseRegion(
      cursor: isAbsent ? SystemMouseCursors.basic : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: isAbsent ? null : widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: isScanning
                ? c.accentCobalt.withAlpha(14)
                : (_hovered && !isAbsent ? c.surfaceInset : c.surfaceCard),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              width: isScanning ? 1.5 : 1.0,
              color: isScanning
                  ? c.accentCobalt
                  : (_hovered && !isAbsent
                      ? c.accentCobalt.withAlpha(180)
                      : c.borderSubtle),
            ),
          ),
          child: Opacity(
            opacity: isAbsent ? 0.5 : 1.0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: hasFaults
                            ? c.statusFault.withAlpha(24)
                            : ecu.status == EcuScanStatus.present
                                ? c.statusOk.withAlpha(20)
                                : c.surfaceInset,
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(
                        _iconForEcu(ecu),
                        size: 32,
                        color: hasFaults
                            ? c.statusFault
                            : ecu.status == EcuScanStatus.present
                                ? c.statusOk
                                : (isAbsent ? c.statusMuted : c.textPrimary),
                      ),
                    ),
                    const Spacer(),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isScanning) ...[
                          SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: c.accentCobalt,
                            ),
                          ),
                          const SizedBox(width: 7),
                        ] else ...[
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: dotColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          statusLabel,
                          style: monoStyle(
                            fontSize: 12,
                            fontWeight: (hasFaults || isScanning)
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: isScanning
                                ? c.accentCobalt
                                : (hasFaults ? c.statusFault : c.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const Spacer(),
                Text(
                  _humanTitleForEcu(ecu),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  ecu.identification ?? _descriptionForEcu(ecu),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: ecu.identification != null
                        ? c.textPrimary
                        : c.textSecondary,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        ecu.status == EcuScanStatus.present
                            ? '${ecu.protocol} · ${widget.category}'
                            : '${widget.category} · ${ecu.protocol}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoStyle(
                          fontSize: 11,
                          color: c.statusMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: isScanning ? null : widget.onScan,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: c.surfaceInset,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: c.borderSubtle),
                        ),
                        child: Text(
                          isScanning
                              ? 'Scanning...'
                              : ecu.status == EcuScanStatus.pending
                                  ? 'Scan'
                                  : 'Rescan',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ScanStatusBanner extends StatelessWidget {
  final GlobalScanStage stage;
  final bool isRunning;
  final double fallbackProgress;
  final VoidCallback onDismiss;

  const _ScanStatusBanner({
    required this.stage,
    required this.isRunning,
    required this.fallbackProgress,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final pct = ((stage.total > 0 ? stage.progress : fallbackProgress) * 100)
        .round()
        .clamp(0, 100);

    final Color accent;
    final IconData icon;
    final String headline;
    final String detail;

    if (isRunning) {
      accent = c.accentCobalt;
      icon = Icons.radar_rounded;
      final stepLabel = stage.total > 0
          ? 'Scanning ${stage.currentIndex + 1} of ${stage.total}'
          : 'Scanning vehicle';
      headline = stage.currentEcuName.isNotEmpty
          ? '$stepLabel — ${stage.currentEcuName}'
          : '$stepLabel…';
      detail = stage.currentBusHint.isNotEmpty
          ? (stage.lastResultNote != null
              ? '${stage.currentBusHint}  ·  Last: ${stage.lastResultNote}'
              : stage.currentBusHint)
          : 'Probing vehicle computers one by one…';
    } else if (stage.cancelled) {
      accent = c.statusWarn;
      icon = Icons.stop_circle_outlined;
      headline = 'Scan stopped';
      detail =
          '${stage.foundCount} responded · ${stage.faultCount} ${stage.faultCount == 1 ? 'fault' : 'faults'} · ${stage.absentCount} no dialogue';
    } else {
      accent = stage.faultCount > 0 ? c.statusFault : c.statusOk;
      icon = stage.faultCount > 0
          ? Icons.warning_amber_rounded
          : Icons.check_circle_outline_rounded;
      headline = stage.faultCount > 0
          ? 'Full scan complete — ${stage.faultCount} ${stage.faultCount == 1 ? 'fault' : 'faults'} found'
          : 'Full scan complete — No faults found';
      detail =
          '${stage.foundCount} of ${stage.total} computers responded · ${stage.absentCount} not fitted / no dialogue';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: accent.withAlpha(14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withAlpha(90)),
      ),
      child: Row(
        children: [
          if (isRunning)
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: accent,
              ),
            )
          else
            Icon(icon, size: 20, color: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isRunning)
            Text(
              '$pct%',
              style: monoStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: accent,
              ),
            )
          else
            IconButton(
              icon: Icon(Icons.close_rounded, size: 16, color: c.textSecondary),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              tooltip: 'Dismiss',
              onPressed: onDismiss,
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

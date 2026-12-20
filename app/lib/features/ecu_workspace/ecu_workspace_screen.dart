import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';
import '../live_data/live_data_tab.dart';
import 'actuator_tab.dart';
import 'faults_tab.dart';
import 'guided_tab.dart';
import 'telecoding_tab.dart';

enum EcuMenuSection {
  identification,
  faults,
  liveData,
  actuators,
  telecoding,
  guided,
}

/// `null` means show the DiagBox-style Computer Menu (list of functions).
final ecuMenuSectionProvider = StateProvider<EcuMenuSection?>((ref) => null);

class EcuWorkspaceScreen extends ConsumerStatefulWidget {
  const EcuWorkspaceScreen({super.key});

  @override
  ConsumerState<EcuWorkspaceScreen> createState() => _EcuWorkspaceScreenState();
}

class _EcuWorkspaceScreenState extends ConsumerState<EcuWorkspaceScreen> {
  String? _lastEcuId;

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final ecus = ref.watch(ecuNodesProvider);
    final selectedEcu = ref.watch(selectedEcuProvider);
    final section = ref.watch(ecuMenuSectionProvider);
    final dirtyTelecodingCount =
        ref.watch(telecodingParamsProvider).where((p) => p.isDirty).length;

    final activeEcu = selectedEcu ?? (ecus.isNotEmpty ? ecus.first : null);

    // Reset to the Computer Menu whenever switching to a different computer.
    if (activeEcu != null && _lastEcuId != activeEcu.id) {
      final hadPrevious = _lastEcuId != null;
      _lastEcuId = activeEcu.id;
      if (hadPrevious && section != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref.read(ecuMenuSectionProvider.notifier).state = null;
          }
        });
      }
    }

    if (activeEcu == null) {
      return const Center(child: Text('No computer selected'));
    }

    final txHex = activeEcu.txId.toRadixString(16).toUpperCase().padLeft(3, '0');
    final rxHex = activeEcu.rxId.toRadixString(16).toUpperCase().padLeft(3, '0');

    // Inside a specific function (Faults, Live Data, etc.)
    if (section != null) {
      final sectionTitle = switch (section) {
        EcuMenuSection.identification => 'Identification',
        EcuMenuSection.faults => 'Faults',
        EcuMenuSection.liveData => 'Parameter Measurements',
        EcuMenuSection.actuators => 'Actuator Tests',
        EcuMenuSection.telecoding => 'Configuration (Telecoding)',
        EcuMenuSection.guided => 'Guided Procedures',
      };

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: () =>
                      ref.read(ecuMenuSectionProvider.notifier).state = null,
                  icon: const Icon(Icons.arrow_back_rounded, size: 17),
                  label: Text(activeEcu.name),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded,
                    size: 16, color: wc.statusMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    sectionTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(
                  '$txHex/$rxHex · ${activeEcu.protocol}',
                  style: monoStyle(fontSize: 11.5, color: wc.statusMuted),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: wc.borderSubtle),
          Expanded(
            child: switch (section) {
              EcuMenuSection.identification =>
                _IdentificationView(ecu: activeEcu),
              EcuMenuSection.faults => FaultsTab(
                  onPlotRelatedPids: () {
                    ref.read(ecuMenuSectionProvider.notifier).state =
                        EcuMenuSection.liveData;
                  },
                ),
              EcuMenuSection.liveData => const LiveDataTab(),
              EcuMenuSection.actuators => const ActuatorTab(),
              EcuMenuSection.telecoding => const TelecodingTab(),
              EcuMenuSection.guided => const GuidedTab(),
            },
          ),
        ],
      );
    }

    // Default: Classic DiagBox / PP2000 Computer Menu (list of functions)
    final isScanning = activeEcu.status == EcuScanStatus.scanning;
    final hasFaults = activeEcu.dtcCount > 0;

    final menuItems = <({
      EcuMenuSection section,
      IconData icon,
      String title,
      String subtitle,
      String? trailing,
      Color? trailingColor,
    })>[
      (
        section: EcuMenuSection.identification,
        icon: Icons.badge_outlined,
        title: 'Identification',
        subtitle: 'Part numbers, software version, supplier & VIN stored in this computer',
        trailing: activeEcu.identification != null ? 'Ready' : null,
        trailingColor: wc.textSecondary,
      ),
      (
        section: EcuMenuSection.faults,
        icon: Icons.warning_amber_rounded,
        title: 'Faults',
        subtitle: 'Read stored & intermittent fault codes, freeze-frames, and clear faults',
        trailing: isScanning
            ? 'Checking...'
            : hasFaults
                ? '${activeEcu.dtcCount} ${activeEcu.dtcCount == 1 ? 'fault' : 'faults'}'
                : activeEcu.status == EcuScanStatus.present
                    ? 'No faults'
                    : null,
        trailingColor: hasFaults
            ? wc.statusFault
            : activeEcu.status == EcuScanStatus.present
                ? wc.statusOk
                : wc.textSecondary,
      ),
      (
        section: EcuMenuSection.liveData,
        icon: Icons.show_chart_rounded,
        title: 'Parameter Measurements (Live Data)',
        subtitle: 'Live sensor values, real-time oscilloscope graphs & CSV recording',
        trailing: null,
        trailingColor: null,
      ),
      (
        section: EcuMenuSection.actuators,
        icon: Icons.play_circle_outline_rounded,
        title: 'Actuator Tests',
        subtitle: 'Command cooling fans, pumps, valves, relays & injectors directly',
        trailing: null,
        trailingColor: null,
      ),
      (
        section: EcuMenuSection.telecoding,
        icon: Icons.tune_rounded,
        title: 'Configuration (Telecoding)',
        subtitle: 'View and modify computer options with automatic pre-write backup',
        trailing: dirtyTelecodingCount > 0
            ? '$dirtyTelecodingCount staged'
            : null,
        trailingColor: wc.statusWarn,
      ),
      (
        section: EcuMenuSection.guided,
        icon: Icons.checklist_rounded,
        title: 'Guided Procedures',
        subtitle: 'Service resets, component replacement & calibration routines',
        trailing: null,
        trailingColor: null,
      ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Computer header
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      activeEcu.name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${activeEcu.id} · ${activeEcu.protocol} · $txHex/$rxHex'
                      '${activeEcu.identification != null ? ' · ${activeEcu.identification}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(fontSize: 12, color: wc.textSecondary),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: isScanning
                    ? null
                    : () => ref
                        .read(ecuNodesProvider.notifier)
                        .scanSingleEcu(activeEcu.id, force: true),
                icon: const Icon(Icons.radar_rounded, size: 16),
                label: Text(
                  isScanning
                      ? 'Scanning...'
                      : activeEcu.status == EcuScanStatus.pending
                          ? 'Scan'
                          : 'Rescan',
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => ref
                    .read(activeDestinationProvider.notifier)
                    .state = AppDestination.globalTest,
                icon: const Icon(Icons.arrow_back_rounded, size: 16),
                label: const Text('All Computers'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: wc.borderSubtle),
          const SizedBox(height: 12),

          // DiagBox-style function list
          Expanded(
            child: ListView.separated(
              itemCount: menuItems.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 1, color: wc.borderSubtle),
              itemBuilder: (context, index) {
                final item = menuItems[index];
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    if (item.section == EcuMenuSection.faults ||
                        item.section == EcuMenuSection.identification) {
                      ref
                          .read(ecuNodesProvider.notifier)
                          .scanSingleEcu(activeEcu.id);
                    }
                    ref.read(ecuMenuSectionProvider.notifier).state =
                        item.section;
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 16,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: wc.surfaceCard,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: wc.borderSubtle),
                          ),
                          child: Icon(
                            item.icon,
                            size: 22,
                            color: item.section == EcuMenuSection.faults &&
                                    hasFaults
                                ? wc.statusFault
                                : wc.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: wc.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                item.subtitle,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: wc.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (item.trailing != null) ...[
                          const SizedBox(width: 12),
                          Text(
                            item.trailing!,
                            style: monoStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: item.trailingColor ?? wc.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(width: 10),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: wc.statusMuted,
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

class _IdentificationView extends ConsumerWidget {
  final EcuNode ecu;
  const _IdentificationView({required this.ecu});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final txHex = ecu.txId.toRadixString(16).toUpperCase().padLeft(3, '0');
    final rxHex = ecu.rxId.toRadixString(16).toUpperCase().padLeft(3, '0');

    final rows = <(String, String)>[
      ('Computer Name', ecu.name),
      ('ECU Identifier', ecu.id),
      ('System Family', ecu.family),
      ('Software / Reference', ecu.identification ?? 'Pending read (0x21 80 / 0x22 F180)'),
      ('Diagnostic Protocol', ecu.protocol),
      ('CAN TX / RX Address', '0x$txHex / 0x$rxHex'),
      ('Vehicle Bus', ecu.bus.name.toUpperCase()),
      ('Stored VIN', vehicle.vin),
      ('Dialogue Status', ecu.status.name),
    ];

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(28, 16, 28, 28),
      itemCount: rows.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: wc.borderSubtle),
      itemBuilder: (_, index) {
        final (label, value) = rows[index];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            children: [
              SizedBox(
                width: 210,
                child: Text(
                  label,
                  style: TextStyle(fontSize: 13, color: wc.textSecondary),
                ),
              ),
              Expanded(
                child: Text(
                  value,
                  style: monoStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: wc.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

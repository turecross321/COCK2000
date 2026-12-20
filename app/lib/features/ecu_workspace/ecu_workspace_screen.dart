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

class EcuWorkspaceScreen extends ConsumerWidget {
  const EcuWorkspaceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final ecus = ref.watch(ecuNodesProvider);
    final selectedEcu = ref.watch(selectedEcuProvider);
    final dirtyTelecodingCount =
        ref.watch(telecodingParamsProvider).where((p) => p.isDirty).length;

    final respondingEcus = ecus
        .where((e) =>
            e.status == EcuScanStatus.present ||
            e.status == EcuScanStatus.error)
        .toList();
    final stripEcus = respondingEcus.isNotEmpty ? respondingEcus : ecus;

    return DefaultTabController(
      length: 5,
      child: Builder(
        builder: (tabContext) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ECU Selector Chip Strip for quick switching between responding ECUs
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: stripEcus.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final ecu = stripEcus[index];
                      final isSelected = ecu.id == selectedEcu?.id;
                      final hasFaults = ecu.dtcCount > 0;
                      final hasActive =
                          ecu.dtcs.any((d) => d.active || d.confirmed);
                      final dotColor = hasFaults
                          ? (hasActive ? wc.statusFault : wc.statusWarn)
                          : wc.statusOk;

                      return ChoiceChip(
                        selected: isSelected,
                        onSelected: (_) {
                          ref.read(selectedEcuIdProvider.notifier).state =
                              ecu.id;
                        },
                        avatar: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: dotColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(ecu.id),
                            if (hasFaults) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: dotColor.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '${ecu.dtcCount}',
                                  style: monoStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: dotColor,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),

                // Active ECU Header + 5 Non-Blocking Tabs
                Container(
                  decoration: BoxDecoration(
                    color: wc.surfaceCard,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: wc.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (selectedEcu != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 6,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    selectedEcu.name,
                                    style:
                                        Theme.of(context).textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${selectedEcu.identification ?? selectedEcu.family} · ${selectedEcu.protocol} · 0x${selectedEcu.txId.toRadixString(16).toUpperCase()}/0x${selectedEcu.rxId.toRadixString(16).toUpperCase()}',
                                    style: monoStyle(
                                      fontSize: 11.5,
                                      color: wc.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: wc.statusBusBg,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color:
                                            wc.statusBus.withValues(alpha: 0.45),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            color: wc.statusBus,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Keepalive 0x3E · 3.0s',
                                          style: monoStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: wc.statusBus,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      TabBar(
                        isScrollable: true,
                        tabAlignment: TabAlignment.start,
                        indicatorColor: wc.accentCobalt,
                        labelColor: wc.accentCobalt,
                        unselectedLabelColor: wc.textSecondary,
                        dividerColor: wc.borderSubtle,
                        tabs: [
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.report_problem_outlined,
                                    size: 16),
                                const SizedBox(width: 6),
                                Text(
                                  selectedEcu != null && selectedEcu.dtcCount > 0
                                      ? 'Faults (${selectedEcu.dtcCount})'
                                      : 'Faults',
                                ),
                              ],
                            ),
                          ),
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.show_chart_rounded, size: 16),
                                SizedBox(width: 6),
                                Text('Live Data'),
                              ],
                            ),
                          ),
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.precision_manufacturing_outlined,
                                    size: 16),
                                SizedBox(width: 6),
                                Text('Actuators'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.tune_rounded, size: 16),
                                const SizedBox(width: 6),
                                Text(
                                  dirtyTelecodingCount > 0
                                      ? 'Telecoding ($dirtyTelecodingCount)'
                                      : 'Telecoding',
                                ),
                              ],
                            ),
                          ),
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.checklist_rtl_rounded, size: 16),
                                SizedBox(width: 6),
                                Text('Guided'),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Non-blocking Tab Views
                Expanded(
                  child: TabBarView(
                    children: [
                      FaultsTab(
                        onPlotRelatedPids: () {
                          DefaultTabController.of(tabContext).animateTo(1);
                        },
                      ),
                      const LiveDataTab(),
                      const ActuatorTab(),
                      const TelecodingTab(),
                      const GuidedTab(),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

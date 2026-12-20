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

  Color _ecuDotColor(WorkshopColors wc, EcuNode ecu) {
    if (ecu.status == EcuScanStatus.error) return wc.statusFault;
    if (ecu.dtcCount > 0) {
      final hasActive = ecu.dtcs.any((d) => d.active || d.confirmed);
      return hasActive ? wc.statusFault : wc.statusWarn;
    }
    return ecu.status == EcuScanStatus.present ? wc.statusOk : wc.statusMuted;
  }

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
    final selectorEcus = respondingEcus.isNotEmpty ? respondingEcus : ecus;
    final activeEcu = selectedEcu != null &&
            selectorEcus.any((e) => e.id == selectedEcu.id)
        ? selectedEcu
        : (selectorEcus.isNotEmpty ? selectorEcus.first : null);

    return DefaultTabController(
      length: 5,
      child: Builder(
        builder: (tabContext) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Clean top bar: ECU selector dropdown + subtle metadata
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    if (activeEcu != null)
                      _EcuDropdownSelector(
                        ecus: selectorEcus,
                        selectedEcu: activeEcu,
                        dotColorBuilder: (ecu) => _ecuDotColor(wc, ecu),
                        onSelected: (ecuId) {
                          ref.read(selectedEcuIdProvider.notifier).state =
                              ecuId;
                        },
                      ),
                    if (activeEcu != null)
                      Text(
                        '${activeEcu.identification ?? activeEcu.family} · ${activeEcu.protocol}',
                        style: monoStyle(
                          fontSize: 12,
                          color: wc.textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Clean underline TabBar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  indicatorColor: wc.accentCobalt,
                  indicatorWeight: 2,
                  labelColor: wc.textPrimary,
                  unselectedLabelColor: wc.textSecondary,
                  labelStyle: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                  unselectedLabelStyle: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                  dividerColor: wc.borderSubtle,
                  labelPadding: const EdgeInsets.only(right: 24),
                  tabs: [
                    Tab(
                      text: activeEcu != null && activeEcu.dtcCount > 0
                          ? 'Faults (${activeEcu.dtcCount})'
                          : 'Faults',
                    ),
                    const Tab(text: 'Live Data'),
                    const Tab(text: 'Actuators'),
                    Tab(
                      text: dirtyTelecodingCount > 0
                          ? 'Telecoding ($dirtyTelecodingCount)'
                          : 'Telecoding',
                    ),
                    const Tab(text: 'Guided'),
                  ],
                ),
              ),

              // Tab content directly on neutral canvas
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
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
              ),
            ],
          );
        },
      ),
    );
  }
}

class _EcuDropdownSelector extends StatelessWidget {
  final List<EcuNode> ecus;
  final EcuNode selectedEcu;
  final Color Function(EcuNode) dotColorBuilder;
  final ValueChanged<String> onSelected;

  const _EcuDropdownSelector({
    required this.ecus,
    required this.selectedEcu,
    required this.dotColorBuilder,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final txHex = '0x${selectedEcu.txId.toRadixString(16).toUpperCase()}';

    return PopupMenuButton<String>(
      initialValue: selectedEcu.id,
      onSelected: onSelected,
      color: wc.surfaceCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: wc.borderSubtle),
      ),
      offset: const Offset(0, 42),
      itemBuilder: (context) => [
        for (final ecu in ecus)
          PopupMenuItem<String>(
            value: ecu.id,
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColorBuilder(ecu),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    ecu.name,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: ecu.id == selectedEcu.id
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: wc.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '0x${ecu.txId.toRadixString(16).toUpperCase()}',
                  style: monoStyle(fontSize: 11.5, color: wc.textSecondary),
                ),
                if (ecu.dtcCount > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '${ecu.dtcCount}',
                    style: monoStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: dotColorBuilder(ecu),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: wc.surfaceCard,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: wc.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: dotColorBuilder(selectedEcu),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                '${selectedEcu.name} · $txHex',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: wc.textPrimary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.unfold_more_rounded,
              size: 16,
              color: wc.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

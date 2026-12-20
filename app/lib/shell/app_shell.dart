import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai_copilot/ai_copilot_screen.dart';
import '../features/bus_monitor/bus_monitor_drawer.dart';
import '../features/connection/adapter_hub_screen.dart';
import '../features/dpf_center/dpf_command_center.dart';
import '../features/ecu_workspace/ecu_workspace_screen.dart';
import '../features/garage/garage_screen.dart';
import '../features/global_test/global_test_screen.dart';
import '../models/diagnostic_models.dart';
import '../state/diagnostic_state.dart';
import '../theme/workshop_theme.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _railExtended = false;
  double _busDrawerHeight = 230;

  static const _navItems = [
    (
      dest: AppDestination.adapterHub,
      label: 'Adapters',
      icon: Icons.usb_rounded,
    ),
    (
      dest: AppDestination.garage,
      label: 'Garage',
      icon: Icons.directions_car_rounded,
    ),
    (
      dest: AppDestination.globalTest,
      label: 'Global Test',
      icon: Icons.radar_rounded,
    ),
    (
      dest: AppDestination.ecuWorkspace,
      label: 'ECU',
      icon: Icons.memory_rounded,
    ),
    (
      dest: AppDestination.dpfCenter,
      label: 'DPF',
      icon: Icons.local_fire_department_rounded,
    ),
    (
      dest: AppDestination.aiCopilot,
      label: 'AI',
      icon: Icons.auto_awesome_rounded,
    ),
  ];

  Widget _buildActiveScreen(AppDestination destination) {
    return switch (destination) {
      AppDestination.adapterHub => const AdapterHubScreen(),
      AppDestination.garage => const GarageScreen(),
      AppDestination.globalTest => const GlobalTestScreen(),
      AppDestination.ecuWorkspace => const EcuWorkspaceScreen(),
      AppDestination.dpfCenter => const DpfCommandCenterScreen(),
      AppDestination.aiCopilot => const AiCopilotScreen(),
    };
  }

  void _openMobileBusSheet(BuildContext context) {
    final c = context.workshopColors;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.surfaceCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.65,
        minChildSize: 0.35,
        maxChildSize: 0.92,
        expand: false,
        builder: (_, __) => const BusMonitorDrawer(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final destination = ref.watch(activeDestinationProvider);
    final busOpen = ref.watch(busMonitorOpenProvider);
    final selectedIndex = _navItems.indexWhere((i) => i.dest == destination);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isPhone = width < 600;
        final isDesktop = width >= 1100;

        void handleBusToggle() {
          if (isPhone) {
            _openMobileBusSheet(context);
          } else {
            ref.read(busMonitorOpenProvider.notifier).state = !busOpen;
          }
        }

        final mainCanvas = _buildActiveScreen(destination);

        return Scaffold(
          backgroundColor: c.surfaceBase,
          body: SafeArea(
            child: Column(
              children: [
                // Persistent Global Status Bar
                _GlobalStatusBar(
                  isPhone: isPhone,
                  busOpen: busOpen,
                  onToggleBus: handleBusToggle,
                ),
                Divider(height: 1, color: c.borderSubtle),

                // Body (Adaptive 4-form-factor layout)
                Expanded(
                  child: isPhone
                      ? mainCanvas
                      : Row(
                          children: [
                            // NavigationRail (collapsible on tablet, compact on desktop)
                            NavigationRail(
                              extended: !isDesktop && _railExtended,
                              minWidth: 64,
                              minExtendedWidth: 184,
                              selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
                              onDestinationSelected: (idx) {
                                ref
                                    .read(activeDestinationProvider.notifier)
                                    .state = _navItems[idx].dest;
                              },
                              leading: !isDesktop
                                  ? IconButton(
                                      tooltip: _railExtended
                                          ? 'Collapse rail'
                                          : 'Expand rail',
                                      icon: Icon(
                                        _railExtended
                                            ? Icons.chevron_left_rounded
                                            : Icons.chevron_right_rounded,
                                        color: c.textSecondary,
                                      ),
                                      onPressed: () => setState(
                                        () => _railExtended = !_railExtended,
                                      ),
                                    )
                                  : null,
                              labelType: (!isDesktop && _railExtended)
                                  ? NavigationRailLabelType.none
                                  : NavigationRailLabelType.all,
                              destinations: [
                                for (final item in _navItems)
                                  NavigationRailDestination(
                                    icon: Icon(item.icon),
                                    label: Text(item.label),
                                  ),
                              ],
                            ),
                            VerticalDivider(width: 1, color: c.borderSubtle),

                            // Desktop 3-Pane Workshop IDE: ECU Quick-List Sidebar
                            if (isDesktop) ...[
                              const SizedBox(
                                width: 264,
                                child: _EcuQuickSidebar(),
                              ),
                              VerticalDivider(width: 1, color: c.borderSubtle),
                            ],

                            // Main Diagnostic Canvas + Docked Resizable Bus Monitor Drawer
                            Expanded(
                              child: Column(
                                children: [
                                  Expanded(child: mainCanvas),
                                  if (busOpen) ...[
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onVerticalDragUpdate: (details) {
                                        setState(() {
                                          _busDrawerHeight =
                                              (_busDrawerHeight - details.delta.dy)
                                                  .clamp(140.0, 440.0);
                                        });
                                      },
                                      child: MouseRegion(
                                        cursor: SystemMouseCursors.resizeRow,
                                        child: Container(
                                          height: 8,
                                          color: c.surfaceElevated,
                                          alignment: Alignment.center,
                                          child: Container(
                                            width: 44,
                                            height: 3,
                                            decoration: BoxDecoration(
                                              color: c.borderActive,
                                              borderRadius:
                                                  BorderRadius.circular(2),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(
                                      height: _busDrawerHeight,
                                      child: const BusMonitorDrawer(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),

          // Phone Portrait Bottom Navigation Bar
          bottomNavigationBar: isPhone
              ? NavigationBar(
                  selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
                  onDestinationSelected: (idx) {
                    ref.read(activeDestinationProvider.notifier).state =
                        _navItems[idx].dest;
                  },
                  destinations: [
                    for (final item in _navItems)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.label,
                      ),
                  ],
                )
              : null,
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Persistent Global Status Bar
// ---------------------------------------------------------------------------

class _GlobalStatusBar extends ConsumerWidget {
  final bool isPhone;
  final bool busOpen;
  final VoidCallback onToggleBus;

  const _GlobalStatusBar({
    required this.isPhone,
    required this.busOpen,
    required this.onToggleBus,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final adapter = ref.watch(activeAdapterProvider);
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final voltageAsync = ref.watch(batteryVoltageProvider);
    final voltage = voltageAsync.valueOrNull ?? 12.6;
    final busActivity = ref.watch(busActivityProvider);
    final themeMode = ref.watch(themeModeProvider);

    final (Color voltColor, Color voltBg, String voltTag) = voltage < 11.8
        ? (c.statusFault, c.statusFaultBg, 'CRIT')
        : voltage < 12.2
            ? (c.statusWarn, c.statusWarnBg, 'LOW')
            : (c.statusOk, c.statusOkBg, voltage >= 13.5 ? 'CHG' : 'OK');

    final adapterColor = adapter == null
        ? c.statusMuted
        : adapter.isCheapElmClone
            ? c.statusFault
            : c.statusOk;
    final adapterLabel = adapter == null
        ? 'No Adapter'
        : adapter.transport == AdapterTransport.mock
            ? 'DEMO · 308 T7'
            : adapter.name;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isPhone ? 10 : 14,
        vertical: 7,
      ),
      color: c.surfaceCard,
      child: Row(
        children: [
          // Brand mark
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: c.accentCobalt.withAlpha(32),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: c.accentCobalt.withAlpha(110)),
            ),
            child: Tooltip(
              message: 'CAN & OBD Communication Kit 2000',
              child: Text(
                'COCK2000',
                style: monoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: c.accentCobalt,
                ),
              ),
            ),
          ),
          if (ref.watch(fakeDataModeProvider)) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: 'Running with simulated Peugeot 308 T7 fake data (--fake-data)',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: c.statusWarn.withAlpha(32),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: c.statusWarn.withAlpha(140)),
                ),
                child: Text(
                  'FAKE DATA',
                  style: monoStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: c.statusWarn,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),

          // Adapter Pill (clickable -> Adapter Hub)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => ref.read(activeDestinationProvider.notifier).state =
                AppDestination.adapterHub,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: c.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: adapterColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: isPhone ? 105 : 190),
                    child: Text(
                      adapterLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(fontSize: 11.5, color: c.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),

          // TX / RX Activity LEDs
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onToggleBus,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _LedIndicator(
                    label: 'TX',
                    active: busActivity.txActive,
                    activeColor: c.statusBus,
                  ),
                  const SizedBox(width: 7),
                  _LedIndicator(
                    label: 'RX',
                    active: busActivity.rxActive,
                    activeColor: c.statusOk,
                  ),
                ],
              ),
            ),
          ),

          if (!isPhone) ...[
            const SizedBox(width: 10),
            // Active Vehicle / VIN Chip
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => ref.read(activeDestinationProvider.notifier).state =
                    AppDestination.garage,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: c.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.directions_car_rounded,
                        size: 15,
                        color: c.textSecondary,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          '${vehicle.make} ${vehicle.model} · ${vehicle.vin}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoStyle(fontSize: 11.5, color: c.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ] else
            const Spacer(),

          const SizedBox(width: 8),

          // Battery Voltage Safety Pill
          Tooltip(
            message:
                'Battery Voltage (+BAT): ${voltage.toStringAsFixed(2)} V ($voltTag)',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: voltBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: voltColor.withAlpha(140)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.bolt_rounded, size: 14, color: voltColor),
                  const SizedBox(width: 3),
                  Text(
                    '${voltage.toStringAsFixed(1)} V',
                    style: monoStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: voltColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),

          // Bus Monitor Toggle Button
          IconButton(
            tooltip: 'Toggle Bus Monitor / Raw UDS Console',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleBus,
            style: IconButton.styleFrom(
              backgroundColor: busOpen ? c.statusBusBg : Colors.transparent,
              foregroundColor: busOpen ? c.statusBus : c.textSecondary,
            ),
            icon: const Icon(Icons.terminal_rounded, size: 19),
          ),

          // Dark / Daylight Theme Toggle
          IconButton(
            tooltip: themeMode == ThemeMode.dark
                ? 'Switch to Daylight High-Contrast'
                : 'Switch to Garage Dark',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              ref.read(themeModeProvider.notifier).state =
                  themeMode == ThemeMode.dark
                      ? ThemeMode.light
                      : ThemeMode.dark;
            },
            icon: Icon(
              themeMode == ThemeMode.dark
                  ? Icons.light_mode_rounded
                  : Icons.dark_mode_rounded,
              size: 19,
              color: c.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _LedIndicator extends StatelessWidget {
  final String label;
  final bool active;
  final Color activeColor;

  const _LedIndicator({
    required this.label,
    required this.active,
    required this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: monoStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: active ? activeColor : c.textSecondary,
          ),
        ),
        const SizedBox(width: 3),
        AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: active ? activeColor : c.statusMuted.withAlpha(110),
            shape: BoxShape.circle,
            boxShadow: active
                ? [BoxShadow(color: activeColor.withAlpha(160), blurRadius: 6)]
                : null,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Desktop 3-Pane ECU Quick-List Sidebar
// ---------------------------------------------------------------------------

class _EcuQuickSidebar extends ConsumerWidget {
  const _EcuQuickSidebar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final ecus = ref.watch(ecuNodesProvider);
    final selectedId = ref.watch(selectedEcuIdProvider);
    final isScanning = ref.watch(globalTestRunningProvider);

    final hsEcus = ecus.where((e) => e.bus == EcuBus.hsCan).toList();
    final lsEcus = ecus.where((e) => e.bus != EcuBus.hsCan).toList();

    return Container(
      color: c.surfaceCard,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'VEHICLE ECUS (${ecus.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          letterSpacing: 0.7,
                        ),
                  ),
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: isScanning
                      ? () => ref.read(ecuNodesProvider.notifier).stopGlobalTest()
                      : () => ref.read(ecuNodesProvider.notifier).startGlobalTest(),
                  icon: Icon(
                    isScanning ? Icons.stop_rounded : Icons.refresh_rounded,
                    size: 15,
                  ),
                  label: Text(isScanning ? 'Stop' : 'Scan'),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.borderSubtle),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
              children: [
                _BusGroupHeader(title: 'HS-CAN 500k (Pins 6/14)'),
                for (final ecu in hsEcus)
                  _SidebarEcuTile(
                    ecu: ecu,
                    selected: ecu.id == selectedId,
                    onTap: () {
                      ref.read(selectedEcuIdProvider.notifier).state = ecu.id;
                      ref.read(activeDestinationProvider.notifier).state =
                          AppDestination.ecuWorkspace;
                    },
                  ),
                const SizedBox(height: 10),
                _BusGroupHeader(title: 'LS-CAN 125k (Pins 3/8)'),
                for (final ecu in lsEcus)
                  _SidebarEcuTile(
                    ecu: ecu,
                    selected: ecu.id == selectedId,
                    onTap: () {
                      ref.read(selectedEcuIdProvider.notifier).state = ecu.id;
                      ref.read(activeDestinationProvider.notifier).state =
                          AppDestination.ecuWorkspace;
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BusGroupHeader extends StatelessWidget {
  final String title;

  const _BusGroupHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      child: Text(
        title,
        style: monoStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: c.textSecondary,
        ),
      ),
    );
  }
}

class _SidebarEcuTile extends StatelessWidget {
  final EcuNode ecu;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarEcuTile({
    required this.ecu,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final hasActive = ecu.dtcs.any((d) => d.active || d.confirmed);
    final hasPending = ecu.dtcs.any((d) => d.pending);

    final (Color badgeColor, Color badgeBg, String badgeText) = switch (ecu.status) {
      EcuScanStatus.scanning => (c.statusBus, c.statusBusBg, '...'),
      EcuScanStatus.absent => (c.statusMuted, c.statusMutedBg, '—'),
      EcuScanStatus.error => (c.statusFault, c.statusFaultBg, 'ERR'),
      EcuScanStatus.pending => (c.statusMuted, c.statusMutedBg, '·'),
      EcuScanStatus.present => hasActive
          ? (c.statusFault, c.statusFaultBg, '${ecu.dtcCount}')
          : hasPending
              ? (c.statusWarn, c.statusWarnBg, '${ecu.dtcCount}')
              : (c.statusOk, c.statusOkBg, 'OK'),
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? c.surfaceElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? c.accentCobalt.withAlpha(150) : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                padding: const EdgeInsets.symmetric(vertical: 2),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  badgeText,
                  style: monoStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ecu.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      ecu.family,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontSize: 11,
                          ),
                    ),
                  ],
                ),
              ),
              Text(
                '0x${ecu.txId.toRadixString(16).toUpperCase()}',
                style: monoStyle(fontSize: 10, color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

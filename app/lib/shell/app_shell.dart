import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai_copilot/ai_copilot_screen.dart';
import '../features/bus_monitor/bus_monitor_drawer.dart';
import '../features/connection/adapter_hub_screen.dart';
import '../features/dpf_center/dpf_command_center.dart';
import '../features/ecu_workspace/ecu_workspace_screen.dart';
import '../features/garage/garage_screen.dart';
import '../features/global_test/global_test_screen.dart';
import '../state/diagnostic_state.dart';
import '../theme/workshop_theme.dart';

/// Clean, full-width drill-down shell inspired by DiagBox / PP2000:
/// Garage -> Vehicle Computers -> ECU Workspace (no permanent left sidebar).
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  double _busDrawerHeight = 220;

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
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.35,
        maxChildSize: 0.9,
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 720;

        void handleBusToggle() {
          if (isCompact) {
            _openMobileBusSheet(context);
          } else {
            ref.read(busMonitorOpenProvider.notifier).state = !busOpen;
          }
        }

        return Scaffold(
          backgroundColor: c.surfaceBase,
          body: SafeArea(
            child: Column(
              children: [
                _TopDrilldownBar(
                  destination: destination,
                  compact: isCompact,
                  busOpen: busOpen,
                  onToggleBus: handleBusToggle,
                ),
                Divider(height: 1, color: c.borderSubtle),
                Expanded(
                  child: Column(
                    children: [
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1200),
                            child: _buildActiveScreen(destination),
                          ),
                        ),
                      ),
                      if (!isCompact && busOpen) ...[
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeRow,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onVerticalDragUpdate: (details) {
                              setState(() {
                                _busDrawerHeight =
                                    (_busDrawerHeight - details.delta.dy)
                                        .clamp(150.0, 420.0);
                              });
                            },
                            child: Container(
                              height: 6,
                              decoration: BoxDecoration(
                                color: c.surfaceCard,
                                border: Border(
                                  top: BorderSide(color: c.borderSubtle),
                                ),
                              ),
                              child: Center(
                                child: Container(
                                  width: 32,
                                  height: 2,
                                  decoration: BoxDecoration(
                                    color: c.borderSubtle,
                                    borderRadius: BorderRadius.circular(1),
                                  ),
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
        );
      },
    );
  }
}

class _TopDrilldownBar extends ConsumerWidget {
  final AppDestination destination;
  final bool compact;
  final bool busOpen;
  final VoidCallback onToggleBus;

  const _TopDrilldownBar({
    required this.destination,
    required this.compact,
    required this.busOpen,
    required this.onToggleBus,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final adapter = ref.watch(activeAdapterProvider);
    final voltageAsync = ref.watch(batteryVoltageProvider);
    final voltage = voltageAsync.valueOrNull;
    final fakeData = ref.watch(fakeDataModeProvider);
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final selectedEcu = ref.watch(selectedEcuProvider);
    final themeMode = ref.watch(themeModeProvider);
    final isDark = themeMode == ThemeMode.dark;
    final linkedAi = ref.watch(linkedAiAccountProvider);

    final hasAdapter = adapter != null;
    final vColor = voltage == null
        ? c.statusMuted
        : voltage < 11.8
            ? c.statusFault
            : voltage < 12.2
                ? c.statusWarn
                : c.textSecondary;

    void go(AppDestination d) {
      ref.read(activeDestinationProvider.notifier).state = d;
    }

    return Container(
      height: 50,
      color: c.surfaceCard,
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 20),
      child: Row(
        children: [
          // Brand / Home (Garage)
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => go(AppDestination.garage),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'COCK2000',
                    style: monoStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                  if (fakeData) ...[
                    const SizedBox(width: 8),
                    Text(
                      'FAKE DATA',
                      style: monoStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: c.statusWarn,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Linear DiagBox-style breadcrumb trail
          if (!compact) ...[
            if (destination == AppDestination.globalTest ||
                destination == AppDestination.ecuWorkspace ||
                destination == AppDestination.dpfCenter) ...[
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: 'Garage',
                active: false,
                onTap: () => go(AppDestination.garage),
              ),
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: '${vehicle.make} ${vehicle.model}',
                active: destination == AppDestination.globalTest,
                onTap: () => go(AppDestination.globalTest),
              ),
            ],
            if (destination == AppDestination.ecuWorkspace) ...[
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: selectedEcu?.name ?? 'Computer',
                active: true,
                onTap: () {},
              ),
            ],
            if (destination == AppDestination.dpfCenter) ...[
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: 'DPF / FAP',
                active: true,
                onTap: () {},
              ),
            ],
            if (destination == AppDestination.adapterHub) ...[
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: 'Adapters',
                active: true,
                onTap: () {},
              ),
            ],
            if (destination == AppDestination.aiCopilot) ...[
              _BreadcrumbSep(color: c.statusMuted),
              _BreadcrumbLink(
                label: 'AI Co-Pilot',
                active: true,
                onTap: () {},
              ),
            ],
          ],

          const Spacer(),

          // Quiet right-side utility controls
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => go(AppDestination.adapterHub),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: destination == AppDestination.adapterHub
                    ? c.surfaceInset
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: hasAdapter ? c.statusOk : c.statusMuted,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    hasAdapter
                        ? (compact ? 'Connected' : adapter.name.split('(').first.trim())
                        : 'Adapters',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: hasAdapter ? c.textPrimary : c.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (voltage != null) ...[
                    const SizedBox(width: 10),
                    Text(
                      '${voltage.toStringAsFixed(1)} V',
                      style: monoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: vColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(width: 4),

          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => go(
              destination == AppDestination.aiCopilot
                  ? AppDestination.garage
                  : AppDestination.aiCopilot,
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: destination == AppDestination.aiCopilot
                    ? c.surfaceInset
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.auto_awesome_outlined,
                    size: 16,
                    color: linkedAi != null ||
                            destination == AppDestination.aiCopilot
                        ? c.accentCobalt
                        : c.textSecondary,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    Text(
                      linkedAi != null ? linkedAi.shortLabel : 'AI',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: linkedAi != null
                            ? c.textPrimary
                            : c.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          IconButton(
            tooltip: 'Bus Monitor',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleBus,
            icon: Icon(
              Icons.terminal_rounded,
              size: 18,
              color: busOpen ? c.accentCobalt : c.textSecondary,
            ),
          ),

          IconButton(
            tooltip: isDark ? 'Switch to light mode' : 'Switch to dark mode',
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(themeModeProvider.notifier).state =
                isDark ? ThemeMode.light : ThemeMode.dark,
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              size: 18,
              color: c.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _BreadcrumbSep extends StatelessWidget {
  final Color color;
  const _BreadcrumbSep({required this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Icon(Icons.chevron_right_rounded, size: 16, color: color),
    );
  }
}

class _BreadcrumbLink extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _BreadcrumbLink({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: active ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? c.textPrimary : c.textSecondary,
          ),
        ),
      ),
    );
  }
}

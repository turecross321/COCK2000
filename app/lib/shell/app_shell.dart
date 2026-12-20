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
  double _busDrawerHeight = 220;

  static const _navItems = [
    (
      dest: AppDestination.garage,
      label: 'Garage',
      icon: Icons.directions_car_outlined,
      activeIcon: Icons.directions_car_rounded,
    ),
    (
      dest: AppDestination.globalTest,
      label: 'Global Test',
      icon: Icons.radar_outlined,
      activeIcon: Icons.radar_rounded,
    ),
    (
      dest: AppDestination.ecuWorkspace,
      label: 'ECU',
      icon: Icons.memory_outlined,
      activeIcon: Icons.memory_rounded,
    ),
    (
      dest: AppDestination.dpfCenter,
      label: 'DPF',
      icon: Icons.local_fire_department_outlined,
      activeIcon: Icons.local_fire_department_rounded,
    ),
    (
      dest: AppDestination.aiCopilot,
      label: 'AI',
      icon: Icons.auto_awesome_outlined,
      activeIcon: Icons.auto_awesome_rounded,
    ),
    (
      dest: AppDestination.adapterHub,
      label: 'Adapters',
      icon: Icons.usb_outlined,
      activeIcon: Icons.usb_rounded,
    ),
  ];

  Widget _buildActiveScreen(AppDestination destination) {
    return switch (destination) {
      AppDestination.garage => const GarageScreen(),
      AppDestination.globalTest => const GlobalTestScreen(),
      AppDestination.ecuWorkspace => const EcuWorkspaceScreen(),
      AppDestination.dpfCenter => const DpfCommandCenterScreen(),
      AppDestination.aiCopilot => const AiCopilotScreen(),
      AppDestination.adapterHub => const AdapterHubScreen(),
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
        initialChildSize: 0.62,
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
    final selectedIndex = _navItems.indexWhere((i) => i.dest == destination);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 960;

        void handleBusToggle() {
          if (!isDesktop) {
            _openMobileBusSheet(context);
          } else {
            ref.read(busMonitorOpenProvider.notifier).state = !busOpen;
          }
        }

        final mainCanvas = SizedBox.expand(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: SizedBox.expand(
                child: _buildActiveScreen(destination),
              ),
            ),
          ),
        );

        if (isDesktop) {
          return Scaffold(
            backgroundColor: c.surfaceBase,
            body: SafeArea(
              child: Row(
                children: [
                  _DesktopSidebar(
                    items: _navItems,
                    activeDestination: destination,
                    busOpen: busOpen,
                    onSelectDestination: (dest) {
                      ref.read(activeDestinationProvider.notifier).state = dest;
                    },
                    onToggleBus: handleBusToggle,
                  ),
                  VerticalDivider(width: 1, color: c.borderSubtle),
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
                                height: 7,
                                decoration: BoxDecoration(
                                  color: c.surfaceCard,
                                  border: Border(
                                    top: BorderSide(color: c.borderSubtle),
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Container(
                                  width: 36,
                                  height: 2,
                                  decoration: BoxDecoration(
                                    color: c.borderActive,
                                    borderRadius: BorderRadius.circular(1),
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
        }

        return Scaffold(
          backgroundColor: c.surfaceBase,
          body: SafeArea(
            child: Column(
              children: [
                _MobileTopBar(
                  busOpen: busOpen,
                  onToggleBus: handleBusToggle,
                ),
                Divider(height: 1, color: c.borderSubtle),
                Expanded(child: mainCanvas),
              ],
            ),
          ),
          bottomNavigationBar: Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.borderSubtle)),
            ),
            child: NavigationBar(
              selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
              onDestinationSelected: (idx) {
                ref.read(activeDestinationProvider.notifier).state =
                    _navItems[idx].dest;
              },
              destinations: [
                for (final item in _navItems)
                  NavigationDestination(
                    icon: Icon(item.icon),
                    selectedIcon: Icon(item.activeIcon),
                    label: item.label,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

typedef _NavItem = ({
  AppDestination dest,
  String label,
  IconData icon,
  IconData activeIcon,
});

// ---------------------------------------------------------------------------
// Slim 216px Desktop Sidebar
// ---------------------------------------------------------------------------

class _DesktopSidebar extends ConsumerWidget {
  final List<_NavItem> items;
  final AppDestination activeDestination;
  final bool busOpen;
  final ValueChanged<AppDestination> onSelectDestination;
  final VoidCallback onToggleBus;

  const _DesktopSidebar({
    required this.items,
    required this.activeDestination,
    required this.busOpen,
    required this.onSelectDestination,
    required this.onToggleBus,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sidebarBg = isDark ? const Color(0xFF12151A) : c.surfaceCard;
    final isFakeData = ref.watch(fakeDataModeProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final themeMode = ref.watch(themeModeProvider);

    final statusDotColor = adapter == null
        ? c.statusMuted
        : adapter.isCheapElmClone
            ? c.statusFault
            : c.statusOk;
    final adapterShortName = _shortAdapterName(adapter);
    final voltageColor = voltage < 11.8
        ? c.statusFault
        : voltage < 12.2
            ? c.statusWarn
            : c.textSecondary;

    return Container(
      width: 216,
      color: sidebarBg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top Wordmark
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'COCK2000',
                  style: monoStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: c.textPrimary,
                  ),
                ),
                if (isFakeData) ...[
                  const SizedBox(height: 3),
                  Text(
                    'FAKE DATA',
                    style: monoStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                      color: c.statusWarn,
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Navigation Items
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              children: [
                for (final item in items)
                  _SidebarNavRow(
                    item: item,
                    selected: item.dest == activeDestination,
                    onTap: () => onSelectDestination(item.dest),
                  ),
              ],
            ),
          ),

          // Quiet Status Footer
          Divider(height: 1, color: c.borderSubtle),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => onSelectDestination(AppDestination.adapterHub),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: statusDotColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            adapterShortName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  fontSize: 12,
                                  color: adapter == null
                                      ? c.statusMuted
                                      : c.textSecondary,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Tooltip(
                        message: 'Battery voltage (+BAT)',
                        child: Text(
                          '${voltage.toStringAsFixed(1)} V',
                          style: monoStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: voltageColor,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Bus Monitor',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: onToggleBus,
                      icon: Icon(
                        Icons.terminal_rounded,
                        size: 17,
                        color: busOpen ? c.accentCobalt : c.statusMuted,
                      ),
                    ),
                    IconButton(
                      tooltip: themeMode == ThemeMode.dark
                          ? 'Switch to Daylight mode'
                          : 'Switch to Dark mode',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        ref.read(themeModeProvider.notifier).state =
                            themeMode == ThemeMode.dark
                                ? ThemeMode.light
                                : ThemeMode.dark;
                      },
                      icon: Icon(
                        themeMode == ThemeMode.dark
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined,
                        size: 17,
                        color: c.statusMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarNavRow extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarNavRow({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? c.surfaceInset : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Icon(
                  selected ? item.activeIcon : item.icon,
                  size: 18,
                  color: selected ? c.accentCobalt : c.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected ? c.textPrimary : c.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Minimal 48px Mobile Top Bar (< 960px)
// ---------------------------------------------------------------------------

class _MobileTopBar extends ConsumerWidget {
  final bool busOpen;
  final VoidCallback onToggleBus;

  const _MobileTopBar({
    required this.busOpen,
    required this.onToggleBus,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final isFakeData = ref.watch(fakeDataModeProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final themeMode = ref.watch(themeModeProvider);

    final statusDotColor = adapter == null
        ? c.statusMuted
        : adapter.isCheapElmClone
            ? c.statusFault
            : c.statusOk;
    final voltageColor = voltage < 11.8
        ? c.statusFault
        : voltage < 12.2
            ? c.statusWarn
            : c.textSecondary;

    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      color: c.surfaceCard,
      child: Row(
        children: [
          Text(
            'COCK2000',
            style: monoStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: c.textPrimary,
            ),
          ),
          if (isFakeData) ...[
            const SizedBox(width: 8),
            Text(
              'FAKE DATA',
              style: monoStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: c.statusWarn,
              ),
            ),
          ],
          const Spacer(),
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => ref.read(activeDestinationProvider.notifier).state =
                AppDestination.adapterHub,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: statusDotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${voltage.toStringAsFixed(1)} V',
                    style: monoStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: voltageColor,
                    ),
                  ),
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
              color: busOpen ? c.accentCobalt : c.statusMuted,
            ),
          ),
          IconButton(
            tooltip: themeMode == ThemeMode.dark
                ? 'Switch to Daylight mode'
                : 'Switch to Dark mode',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              ref.read(themeModeProvider.notifier).state =
                  themeMode == ThemeMode.dark
                      ? ThemeMode.light
                      : ThemeMode.dark;
            },
            icon: Icon(
              themeMode == ThemeMode.dark
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
              size: 18,
              color: c.statusMuted,
            ),
          ),
        ],
      ),
    );
  }
}

String _shortAdapterName(AdapterInfo? adapter) {
  if (adapter == null) return 'Not connected';
  if (adapter.transport == AdapterTransport.mock) return 'Demo · 308 T7';
  return adapter.name;
}

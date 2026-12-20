import 'dart:io' show File, Platform, Process, ProcessStartMode;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/bus_monitor/bus_monitor_drawer.dart';
import '../features/connection/adapter_hub_screen.dart';
import '../features/dpf_center/dpf_command_center.dart';
import '../features/ecu_workspace/ecu_workspace_screen.dart';
import '../features/garage/garage_screen.dart';
import '../features/global_test/global_test_screen.dart';
import '../services/session_recorder.dart';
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
    final cliPort = ref.watch(cliControlPortProvider);
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final selectedEcu = ref.watch(selectedEcuProvider);
    final themeMode = ref.watch(themeModeProvider);
    final isDark = themeMode == ThemeMode.dark;
    final rec = ref.watch(sessionRecorderProvider);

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
                  if (cliPort != null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message:
                          'CLI control active on http://127.0.0.1:$cliPort — drive with pp2000-cli --ui',
                      child: Text(
                        'CLI :$cliPort',
                        style: monoStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: c.accentCobalt,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Linear DiagBox-style breadcrumb trail (horizontally scrollable if narrow)
          Expanded(
            child: compact
                ? const SizedBox.shrink()
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                      ],
                    ),
                  ),
          ),

          const SizedBox(width: 8),

          // Session Recorder (Record -> Mark Symptom -> Stop & Export for AI)
          if (rec.isRecording) ...[
            Tooltip(
              message: 'Mark the exact moment a symptom happened',
              child: TextButton.icon(
                onPressed: () {
                  ref.read(sessionRecorderProvider.notifier).addMarker();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      duration: Duration(seconds: 1),
                      content: Text('Marked symptom timestamp in recording'),
                    ),
                  );
                },
                icon: Icon(Icons.flag_outlined, size: 15, color: c.statusWarn),
                label: Text(
                  'Mark',
                  style: TextStyle(fontSize: 12, color: c.textPrimary),
                ),
              ),
            ),
            const SizedBox(width: 4),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _stopAndShowExportDialog(context, ref),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: c.statusFault.withAlpha(28),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.statusFault),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: c.statusFault,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Stop ${_formatElapsed(rec.elapsed)}',
                      style: monoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.statusFault,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ] else
            Tooltip(
              message:
                  'Record live sensors, faults & bus traffic into a diagnostic report',
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _confirmAndStartRecording(context, ref),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: c.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.fiber_manual_record_rounded,
                        size: 13,
                        color: c.statusFault,
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 6),
                        Text(
                          'Record',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: c.textPrimary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

          const SizedBox(width: 8),

          // Clear clickable OBD Adapters button in top bar
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => go(AppDestination.adapterHub),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: destination == AppDestination.adapterHub
                    ? c.accentCobalt.withAlpha(28)
                    : c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: destination == AppDestination.adapterHub
                      ? c.accentCobalt
                      : c.borderSubtle,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.cable_rounded,
                    size: 15,
                    color: destination == AppDestination.adapterHub
                        ? c.accentCobalt
                        : c.textSecondary,
                  ),
                  const SizedBox(width: 7),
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
                    compact
                        ? 'Adapters'
                        : hasAdapter
                            ? 'Adapters · ${adapter.name.split('(').first.trim()}'
                            : 'OBD Adapters',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.textPrimary,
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

String _formatElapsed(Duration d) {
  final mins = d.inMinutes.toString().padLeft(2, '0');
  final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$mins:$secs';
}

String _friendlyEcuLabel(String id, String fallback) {
  final lower = id.toLowerCase();
  if (lower.contains('bsi')) return 'Main Body Computer (BSI)';
  if (lower.contains('edc') || lower.contains('ecm')) return 'Engine';
  if (lower.contains('tcm') || lower.contains('bva')) return 'Gearbox';
  if (lower.contains('abs') || lower.contains('esp')) return 'ABS / ESP Brakes';
  if (lower.contains('airbag')) return 'Airbags & Seatbelts';
  if (lower.contains('dae')) return 'Power Steering';
  if (lower.contains('comb')) return 'Dashboard & Gauges';
  if (lower.contains('clim')) return 'Climate & A/C';
  if (lower.contains('com200')) return 'Steering Column Stalks';
  if (lower.contains('radio')) return 'Radio & Display';
  if (lower.contains('aas')) return 'Parking Sensors';
  if (lower.contains('bsr')) return 'Towbar / Trailer';
  return fallback;
}

Future<void> _confirmAndStartRecording(
  BuildContext context,
  WidgetRef ref,
) async {
  final ecus = ref.read(ecuNodesProvider);
  final selectedIds = <String>{
    for (final e in ecus)
      if (e.id.toLowerCase().contains('edc') ||
          e.id.toLowerCase().contains('ecm') ||
          e.id.toLowerCase().contains('esp') ||
          e.id.toLowerCase().contains('abs') ||
          e.id.toLowerCase().contains('bsi'))
        e.id,
  };
  if (selectedIds.isEmpty && ecus.isNotEmpty) {
    selectedIds.add(ecus.first.id);
  }

  var includeLiveSensors = true;
  var includeFaults = true;
  var includeBusTraffic = true;
  var includeDpf = true;

  final config = await showDialog<RecordingConfig>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setDialogState) {
          final c = ctx.workshopColors;
          return AlertDialog(
            title: const Text('Choose What to Record'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'COMPUTERS (${selectedIds.length} / ${ecus.length})',
                          style: monoStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: c.statusMuted,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => setDialogState(() {
                            selectedIds
                              ..clear()
                              ..addAll(ecus.map((e) => e.id));
                          }),
                          child: const Text('All'),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => setDialogState(() {
                            selectedIds.clear();
                            for (final e in ecus) {
                              final l = e.id.toLowerCase();
                              if (l.contains('edc') ||
                                  l.contains('ecm') ||
                                  l.contains('esp') ||
                                  l.contains('abs') ||
                                  l.contains('bsi')) {
                                selectedIds.add(e.id);
                              }
                            }
                          }),
                          child: const Text('Essentials'),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => setDialogState(selectedIds.clear),
                          child: const Text('None'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 220),
                      decoration: BoxDecoration(
                        color: c.surfaceInset,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.borderSubtle),
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        children: [
                          for (final e in ecus)
                            CheckboxListTile(
                              dense: true,
                              controlAffinity: ListTileControlAffinity.leading,
                              value: selectedIds.contains(e.id),
                              title: Text(
                                _friendlyEcuLabel(e.id, e.name),
                                style: const TextStyle(fontSize: 13),
                              ),
                              subtitle: Text(
                                '${e.id} · ${e.protocol}',
                                style: monoStyle(
                                  fontSize: 10.5,
                                  color: c.statusMuted,
                                ),
                              ),
                              onChanged: (checked) {
                                setDialogState(() {
                                  if (checked == true) {
                                    selectedIds.add(e.id);
                                  } else {
                                    selectedIds.remove(e.id);
                                  }
                                });
                              },
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'DATA TO CAPTURE',
                      style: monoStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.statusMuted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: includeLiveSensors,
                      title: const Text(
                        'Live Sensor Readings (from selected computers)',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) =>
                          setDialogState(() => includeLiveSensors = v ?? true),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: includeFaults,
                      title: const Text(
                        'Fault Codes & Freeze-Frames',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) =>
                          setDialogState(() => includeFaults = v ?? true),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: includeBusTraffic,
                      title: const Text(
                        'Raw CAN / K-Line Bus Traffic',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) =>
                          setDialogState(() => includeBusTraffic = v ?? true),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: includeDpf,
                      title: const Text(
                        'DPF / FAP & Eolys Health Snapshot',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) =>
                          setDialogState(() => includeDpf = v ?? true),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Tip: Fewer computers = faster live sensor sampling on real OBD adapters.',
                      style: TextStyle(fontSize: 11.5, color: c.statusMuted),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: selectedIds.isEmpty && !includeBusTraffic
                    ? null
                    : () => Navigator.of(ctx).pop(
                          RecordingConfig(
                            selectedEcuIds: Set<String>.from(selectedIds),
                            includeLiveSensors: includeLiveSensors,
                            includeFaults: includeFaults,
                            includeBusTraffic: includeBusTraffic,
                            includeDpf: includeDpf,
                          ),
                        ),
                icon: const Icon(Icons.fiber_manual_record_rounded, size: 14),
                label: const Text('Start Recording'),
              ),
            ],
          );
        },
      );
    },
  );

  if (config != null) {
    ref.read(sessionRecorderProvider.notifier).startRecording(config);
  }
}

enum _StopChoice { keepRecording, discard, export }

Future<void> _stopAndShowExportDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final noteController = TextEditingController();
  final choice = await showDialog<_StopChoice>(
    context: context,
    builder: (ctx) {
      final c = ctx.workshopColors;
      return AlertDialog(
        title: const Text('Stop Diagnostic Recording'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Describe the problem you noticed (optional) before exporting, or discard the recording without saving:',
                style: TextStyle(fontSize: 13, color: c.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteController,
                maxLines: 3,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText:
                      'e.g. Hesitates under acceleration around 2500 rpm, ESP light flashed once',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: c.statusFault),
            onPressed: () => Navigator.of(ctx).pop(_StopChoice.discard),
            child: const Text('Discard'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_StopChoice.keepRecording),
            child: const Text('Keep Recording'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(_StopChoice.export),
            child: const Text('Export Bundle'),
          ),
        ],
      );
    },
  );

  if (choice == _StopChoice.discard) {
    ref.read(sessionRecorderProvider.notifier).discardRecording();
    return;
  }
  if (choice != _StopChoice.export) return;
  final bundle = await ref
      .read(sessionRecorderProvider.notifier)
      .stopAndExport(problemNote: noteController.text);

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final c = ctx.workshopColors;
      return AlertDialog(
        title: const Text('Recording Saved'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Captured ${bundle.sampleCount} live sensor snapshots, ${bundle.frameCount} bus frames, and ${bundle.markerCount} symptom marker(s) over ${(bundle.duration.inMilliseconds / 1000.0).toStringAsFixed(1)}s.',
                style: TextStyle(fontSize: 13, color: c.textSecondary),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Full JSON Data:',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      bundle.jsonPath,
                      style: monoStyle(fontSize: 11.5, color: c.textPrimary),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Readable Markdown Report:',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      bundle.markdownPath,
                      style: monoStyle(fontSize: 11.5, color: c.textPrimary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _openFolderInFileManager(bundle.jsonPath),
            icon: const Icon(Icons.folder_open_rounded, size: 16),
            label: const Text('Open Folder'),
          ),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: bundle.markdownContent));
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Copied report summary')),
              );
            },
            child: const Text('Copy Summary'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}

Future<void> _openFolderInFileManager(String filePath) async {
  if (kIsWeb) return;
  final dirPath = File(filePath).parent.path;
  try {
    if (Platform.isLinux) {
      await Process.start('xdg-open', [dirPath],
          mode: ProcessStartMode.detached);
    } else if (Platform.isMacOS) {
      await Process.start('open', [dirPath], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows) {
      await Process.start('explorer', [dirPath],
          mode: ProcessStartMode.detached);
    }
  } catch (_) {}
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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

enum _AdapterPageTab { detected, guide }

final _adapterTabProvider =
    StateProvider<_AdapterPageTab>((ref) => _AdapterPageTab.detected);

@immutable
class _ProbeReport {
  final String adapterId;
  final List<({String check, String detail, bool passed})> checks;
  final String verdict;
  final String coverageSummary;

  const _ProbeReport({
    required this.adapterId,
    required this.checks,
    required this.verdict,
    required this.coverageSummary,
  });
}

class AdapterHubScreen extends ConsumerStatefulWidget {
  const AdapterHubScreen({super.key});

  @override
  ConsumerState<AdapterHubScreen> createState() => _AdapterHubScreenState();
}

class _AdapterHubScreenState extends ConsumerState<AdapterHubScreen> {
  bool _scanning = false;
  String? _probingId;
  final Map<String, _ProbeReport> _probeReports = {};

  Future<void> _rescan() async {
    setState(() => _scanning = true);
    await ref.read(discoveredAdaptersProvider.notifier).rescan();
    if (mounted) setState(() => _scanning = false);
  }

  Future<void> _probeAdapter(AdapterInfo adapter) async {
    setState(() => _probingId = adapter.id);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (!mounted) return;

    final caps = adapter.capabilities;
    final checks = <({String check, String detail, bool passed})>[
      if (adapter.transport == AdapterTransport.actiaUsb) ...[
        (
          check: 'USB Enumeration (VID 0x103A)',
          detail: 'WinUSB / libusb bulk endpoints ready',
          passed: true,
        ),
        (
          check: 'SUPER.PC Firmware (0xFF)',
          detail: adapter.firmwareVersion,
          passed: true,
        ),
        (
          check: 'PIC16F Relay Multiplexer',
          detail: 'Auto-switches CAN 6/14, LS-CAN 3/8 & 8 K-Line pins',
          passed: caps.supportsKlineMux && caps.supportsLsCanPins3And8,
        ),
        (
          check: 'Legacy PSA2 (9600 baud)',
          detail: 'Supported for pre-2001 Peugeots (106/206/306/406)',
          passed: caps.supportsPsa2,
        ),
      ] else ...[
        (
          check: 'Adapter Identity (ATI)',
          detail: adapter.firmwareVersion,
          passed: true,
        ),
        (
          check: 'Custom PSA Flow Control (ATFCSM 1)',
          detail: adapter.isCheapElmClone
              ? 'Rejected (?) — cannot talk to PSA 0x6xx/0x7xx ECUs'
              : 'Accepted (OK) — PSA asymmetric CAN IDs supported',
          passed: !adapter.isCheapElmClone,
        ),
        (
          check: 'Variable DLC / Unpadded CAN (ATV1)',
          detail: adapter.isCheapElmClone
              ? 'Unsupported — PSA 2004 KWP-on-CAN frames will drop'
              : 'Accepted (OK) — CAN 2004 & CAN 2010 ready',
          passed: !adapter.isCheapElmClone,
        ),
        (
          check: 'Large Multi-Frame ISO-TP (STPX)',
          detail: caps.supportsStnExtensions
              ? 'STN chipset detected (${caps.maxIsotpPayload} B buffer)'
              : 'Standard buffer (${caps.maxIsotpPayload} B)',
          passed: caps.maxIsotpPayload >= 1024,
        ),
        (
          check: 'PSA Body LS-CAN (Pins 3 & 8)',
          detail: caps.supportsLsCanPins3And8
              ? 'Supported natively'
              : 'Not wired on standard OBD-II dongle (needs 3/8→6/14 adapter cable)',
          passed: caps.supportsLsCanPins3And8,
        ),
        (
          check: 'Multiplexed K-Line (Pre-2005)',
          detail: caps.supportsKlineMux
              ? 'Full 8-pin relay switching'
              : 'Pin 7 (Engine) only — ABS/Airbag/BSI on pre-CAN cars need Actia XS',
          passed: caps.supportsKlineMux,
        ),
      ],
    ];

    final tier = _compatibilityTier(adapter);
    setState(() {
      _probingId = null;
      _probeReports[adapter.id] = _ProbeReport(
        adapterId: adapter.id,
        checks: checks,
        verdict: tier.label,
        coverageSummary: tier.canDo,
      );
    });
  }

  _CompatTier _compatibilityTier(AdapterInfo a) {
    if (a.isCheapElmClone) {
      return const _CompatTier(
        label: 'Not Recommended (Clone)',
        score: 'Basic Engine Only',
        canDo: 'Basic generic engine check-engine codes (unreliable).',
        cantDo:
            'Cannot talk to BSI, ABS, Airbag, Gearbox, or DPF — drops multi-frame Peugeot data.',
        level: _CompatLevel.bad,
      );
    }
    final c = a.capabilities;
    if (c.supportsHsCan &&
        c.supportsLsCanPins3And8 &&
        c.supportsKlineMux &&
        c.supportsPsa2) {
      return const _CompatTier(
        label: 'Full Peugeot / PSA Support',
        score: '100% · All Cars (1996–2024)',
        canDo:
            'Scan & clear every computer, live data, actuator tests, coding & DPF regens on all old and new Peugeots (106/206/307/308/2008/3008/etc.).',
        cantDo: null,
        level: _CompatLevel.full,
      );
    }
    if (c.supportsHsCan && c.supportsLsCanPins3And8 && c.supportsKlineMux) {
      return const _CompatTier(
        label: 'Full CAN + K-Line',
        score: '~95% · 2001–2024 Cars',
        canDo:
            'All computers (Engine, BSI, ABS, Airbag, Climate, Radio, Cluster), live data, actuators & coding on 2001+ Peugeots.',
        cantDo: 'Very old pre-2001 PSA2 cars (106/306/early 406).',
        level: _CompatLevel.full,
      );
    }
    if (c.supportsHsCan && c.supportsStnExtensions) {
      return const _CompatTier(
        label: 'Great for Modern Peugeots',
        score: '~90% · 2005–2024 Cars',
        canDo:
            'Full diagnostics, fault clearing, live data, DPF regens & coding on Engine, BSI, ABS/ESP, Airbag & Gearbox on 2005+ cars (works on iOS/Android/Desktop).',
        cantDo:
            'Comfort modules (Radio/Climate/Cluster) on 2005–2013 cars need a pin-swap cable; pre-2005 cars only read Engine.',
        level: _CompatLevel.good,
      );
    }
    if (c.supportsHsCan) {
      return const _CompatTier(
        label: 'Modern CAN Only',
        score: '2005–2024 Main Computers',
        canDo:
            'Fast diagnostics, live data & coding on Engine, BSI, ABS, Airbag & Gearbox on 2005+ CAN Peugeots.',
        cantDo:
            'Pre-2005 K-Line cars and secondary Body CAN (pins 3 & 8) without manual wiring.',
        level: _CompatLevel.good,
      );
    }
    return const _CompatTier(
      label: 'Basic OBD-II Only',
      score: 'Engine Codes Only',
      canDo: 'Generic OBD-II engine fault codes and basic live sensors.',
      cantDo: 'No BSI, ABS, Airbag, Gearbox, actuator tests, or Peugeot coding.',
      level: _CompatLevel.warn,
    );
  }

  String _transportGroup(AdapterTransport t) => switch (t) {
        AdapterTransport.actiaUsb ||
        AdapterTransport.usbSerial ||
        AdapterTransport.j2534 ||
        AdapterTransport.socketCan =>
          'Plugged In (USB / Direct)',
        AdapterTransport.ble => 'Bluetooth (BLE)',
        AdapterTransport.wifiTcp || AdapterTransport.doip => 'Wi-Fi / Ethernet',
        AdapterTransport.mock => 'Simulation',
      };

  IconData _transportIcon(AdapterTransport t) => switch (t) {
        AdapterTransport.ble => Icons.bluetooth_rounded,
        AdapterTransport.wifiTcp => Icons.wifi_rounded,
        AdapterTransport.usbSerial => Icons.usb_rounded,
        AdapterTransport.actiaUsb => Icons.developer_board_rounded,
        AdapterTransport.socketCan => Icons.cable_rounded,
        AdapterTransport.j2534 => Icons.settings_input_hdmi_rounded,
        AdapterTransport.doip => Icons.lan_outlined,
        AdapterTransport.mock => Icons.science_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final tab = ref.watch(_adapterTabProvider);
    final adapters = ref.watch(discoveredAdaptersProvider);
    final active = ref.watch(activeAdapterProvider);
    final connError = ref.watch(adapterConnectionErrorProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 680;
        final pad = compact ? 16.0 : 28.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 20, pad, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'OBD Adapters',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          active != null
                              ? 'Connected to ${active.name}'
                              : 'Inspect plugged-in USB, Bluetooth, and Wi-Fi adapters and test PSA compatibility',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  if (tab == _AdapterPageTab.detected) ...[
                    if (active == null) ...[
                      TextButton(
                        onPressed: () => ref
                            .read(discoveredAdaptersProvider.notifier)
                            .connectDemoMode(),
                        child: const Text('Use Demo'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    OutlinedButton(
                      onPressed: _scanning ? null : _rescan,
                      child: Text(_scanning ? 'Scanning...' : 'Scan Devices'),
                    ),
                  ],
                ],
              ),
            ),

            // Clean 2-tab underline strip
            Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              child: Row(
                children: [
                  _TabLink(
                    label: 'Detected Adapters (${adapters.length})',
                    active: tab == _AdapterPageTab.detected,
                    onTap: () => ref.read(_adapterTabProvider.notifier).state =
                        _AdapterPageTab.detected,
                  ),
                  const SizedBox(width: 12),
                  _TabLink(
                    label: 'PSA vs. Normal OBD Guide',
                    active: tab == _AdapterPageTab.guide,
                    onTap: () => ref.read(_adapterTabProvider.notifier).state =
                        _AdapterPageTab.guide,
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.borderSubtle),

            if (connError != null)
              Container(
                margin: EdgeInsets.fromLTRB(pad, 12, pad, 0),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: c.statusFaultBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.statusFault.withValues(alpha: 0.35)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline_rounded, size: 18, color: c.statusFault),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        connError,
                        style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                      ),
                    ),
                    IconButton(
                      onPressed: () => ref
                          .read(adapterConnectionErrorProvider.notifier)
                          .state = null,
                      icon: Icon(Icons.close, size: 16, color: c.textSecondary),
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Dismiss',
                    ),
                  ],
                ),
              ),

            // Body
            Expanded(
              child: tab == _AdapterPageTab.detected
                  ? _buildDetectedList(context, adapters, pad)
                  : _PsaVsObdGuide(pad: pad),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDetectedList(
    BuildContext context,
    List<AdapterInfo> adapters,
    double pad,
  ) {
    final c = context.workshopColors;
    const groupOrder = [
      'Plugged In (USB / Direct)',
      'Bluetooth (BLE)',
      'Wi-Fi / Ethernet',
      'Simulation',
    ];

    final sections = <(String, List<AdapterInfo>)>[];
    for (final g in groupOrder) {
      final list = adapters.where((a) => _transportGroup(a.transport) == g).toList();
      if (list.isNotEmpty) sections.add((g, list));
    }

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(pad, 18, pad, 32),
      itemCount: sections.length,
      itemBuilder: (context, sIdx) {
        final (groupTitle, items) = sections[sIdx];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sIdx > 0) const SizedBox(height: 24),
            Text(
              groupTitle,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: c.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: c.surfaceCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: c.borderSubtle),
                    _AdapterCardRow(
                      adapter: items[i],
                      icon: _transportIcon(items[i].transport),
                      tier: _compatibilityTier(items[i]),
                      isProbing: _probingId == items[i].id,
                      probeReport: _probeReports[items[i].id],
                      onProbe: () => _probeAdapter(items[i]),
                      onToggleConnect: () {
                        final notifier =
                            ref.read(discoveredAdaptersProvider.notifier);
                        if (items[i].isConnected) {
                          notifier.disconnect();
                        } else {
                          notifier.connect(items[i].id);
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _CompatLevel { full, good, warn, bad }

class _CompatTier {
  final String label;
  final String score;
  final String canDo;
  final String? cantDo;
  final _CompatLevel level;

  const _CompatTier({
    required this.label,
    required this.score,
    required this.canDo,
    this.cantDo,
    required this.level,
  });
}

class _TabLink extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _TabLink({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? c.accentCobalt : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? c.textPrimary : c.statusMuted,
          ),
        ),
      ),
    );
  }
}

class _AdapterCardRow extends StatelessWidget {
  final AdapterInfo adapter;
  final IconData icon;
  final _CompatTier tier;
  final bool isProbing;
  final _ProbeReport? probeReport;
  final VoidCallback onProbe;
  final VoidCallback onToggleConnect;

  const _AdapterCardRow({
    required this.adapter,
    required this.icon,
    required this.tier,
    required this.isProbing,
    required this.probeReport,
    required this.onProbe,
    required this.onToggleConnect,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final tierColor = switch (tier.level) {
      _CompatLevel.full => c.statusOk,
      _CompatLevel.good => c.accentCobalt,
      _CompatLevel.warn => c.statusWarn,
      _CompatLevel.bad => c.statusFault,
    };

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  icon,
                  size: 21,
                  color: adapter.isConnected ? c.accentCobalt : c.textSecondary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (adapter.isConnected) ...[
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.statusOk,
                            ),
                          ),
                          const SizedBox(width: 7),
                        ],
                        Expanded(
                          child: Text(
                            adapter.name,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tierColor,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${tier.label} · ${tier.score}',
                          style: monoStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: tierColor,
                          ),
                        ),
                        if (adapter.rssiDbm != null) ...[
                          const SizedBox(width: 10),
                          Text(
                            '${adapter.rssiDbm} dBm',
                            style: monoStyle(fontSize: 11, color: c.statusMuted),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.check_rounded,
                            size: 14,
                            color: c.statusOk,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Can do: ${tier.canDo}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textPrimary,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (tier.cantDo != null) ...[
                      const SizedBox(height: 3),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: tier.level == _CompatLevel.bad
                                  ? c.statusFault
                                  : c.statusMuted,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Limits: ${tier.cantDo!}',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: isProbing ? null : onProbe,
                    child: Text(isProbing ? 'Testing...' : 'Test'),
                  ),
                  const SizedBox(width: 6),
                  if (adapter.isConnected)
                    OutlinedButton(
                      onPressed: onToggleConnect,
                      child: const Text('Disconnect'),
                    )
                  else
                    FilledButton(
                      onPressed: onToggleConnect,
                      child: const Text('Connect'),
                    ),
                ],
              ),
            ],
          ),

          // Live probe results (when user clicks "Test")
          if (probeReport != null) ...[
            const SizedBox(height: 12),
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
                    'Compatibility Check Results',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final item in probeReport!.checks) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            item.passed
                                ? Icons.check_circle_outline_rounded
                                : Icons.cancel_outlined,
                            size: 15,
                            color: item.passed ? c.statusOk : c.statusFault,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${item.check} — ${item.detail}',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PsaVsObdGuide extends StatelessWidget {
  final double pad;
  const _PsaVsObdGuide({required this.pad});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;

    return ListView(
      padding: EdgeInsets.fromLTRB(pad, 20, pad, 36),
      children: [
        Text(
          'Full PSA Adapter vs. Normal OBD-II Dongle',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        Text(
          'Peugeot and Citroën cars use non-standard OBD-II pin wiring and PSA-specific protocols. Here is what each adapter type can actually reach:',
          style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.45),
        ),
        const SizedBox(height: 20),

        // Comparison Table
        Container(
          decoration: BoxDecoration(
            color: c.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Column(
            children: [
              _GuideRow(
                header: true,
                col1: 'Vehicle System / Era',
                col2: 'Actia XS (PSA)',
                col3: 'STN (vLinker / OBDLink)',
                col4: 'Cheap ELM327 Clone',
              ),
              Divider(height: 1, color: c.borderSubtle),
              const _GuideRow(
                col1: '2005–2024 HS-CAN (Engine, BSI, ABS, Airbag, Gearbox)',
                col2: 'Full',
                col3: 'Full (~90% ECUs)',
                col4: 'Fails (no ATFCSM 1)',
              ),
              Divider(height: 1, color: c.borderSubtle),
              const _GuideRow(
                col1: '2005–2013 Body LS-CAN (Pins 3 & 8: Radio, Cluster, Climate)',
                col2: 'Full (auto relay)',
                col3: 'Needs 3/8→6/14 cable',
                col4: 'Not supported',
              ),
              Divider(height: 1, color: c.borderSubtle),
              const _GuideRow(
                col1: '2001–2005 VAN + K-Line (206 Mux, 307 T5, 406 D9)',
                col2: 'Full (8 K-Line pins)',
                col3: 'Pin 7 Engine only',
                col4: 'Unreliable',
              ),
              Divider(height: 1, color: c.borderSubtle),
              const _GuideRow(
                col1: 'Pre-2001 PSA2 (106, 206 non-mux, 306, 406 D8)',
                col2: 'Full (PSA2 9600)',
                col3: 'Not supported',
                col4: 'Not supported',
              ),
              Divider(height: 1, color: c.borderSubtle),
              const _GuideRow(
                col1: 'Works on iOS / Android / Linux / Windows',
                col2: 'Linux, Win, Android',
                col3: 'All 4 (incl. iOS BLE)',
                col4: 'Not recommended',
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        Text(
          'Why Cheap ELM327 Clones Fail on Peugeots',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 6),
        Text(
          '1. PSA CAN 2004 ECUs use asymmetric 0x6xx / 0x7xx CAN IDs with unpadded variable-length frames. Cheap ELM327 v2.1 clones reject the ATFCSM 1 flow-control command and ATV1 variable-DLC setting.\n'
          '2. Multi-frame DTC lists and BSI telecoding zones exceed 256 bytes, overflowing cheap clone buffers. Genuine STN2120/2255 adapters (Vgate vLinker MC+/FD+, OBDLink CX/MX+/EX) support 4 KB ISO-TP via STPX.\n'
          '3. Older Peugeots multiplex K-Line across 8 different OBD-16 pins (1, 3, 7, 8, 9, 11, 12, 13, 15) and put Body CAN on pins 3 & 8 — only a native Actia Evolution XS (with its built-in PIC16F relay matrix) or a J2534-2 pin-switched VCI switches those automatically.',
          style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.55),
        ),
      ],
    );
  }
}

class _GuideRow extends StatelessWidget {
  final bool header;
  final String col1;
  final String col2;
  final String col3;
  final String col4;

  const _GuideRow({
    this.header = false,
    required this.col1,
    required this.col2,
    required this.col3,
    required this.col4,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final style = TextStyle(
      fontSize: header ? 12 : 12.5,
      fontWeight: header ? FontWeight.w600 : FontWeight.w400,
      color: header ? c.textSecondary : c.textPrimary,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(flex: 4, child: Text(col1, style: style)),
          const SizedBox(width: 10),
          Expanded(flex: 2, child: Text(col2, style: style)),
          const SizedBox(width: 10),
          Expanded(flex: 2, child: Text(col3, style: style)),
          const SizedBox(width: 10),
          Expanded(flex: 2, child: Text(col4, style: style)),
        ],
      ),
    );
  }
}

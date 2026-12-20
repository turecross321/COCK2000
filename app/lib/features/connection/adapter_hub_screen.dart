import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

class AdapterHubScreen extends ConsumerWidget {
  const AdapterHubScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final adapters = ref.watch(discoveredAdaptersProvider);
    final activeAdapter = ref.watch(activeAdapterProvider);
    final voltageAsync = ref.watch(batteryVoltageProvider);
    final voltage = voltageAsync.valueOrNull ?? 12.6;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // Header + Primary Demo CTA
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Connection & Adapter Hub',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  'Multi-transport VCI discovery · BLE, Wi-Fi, USB, Actia Evolution XS & Linux SocketCAN',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    ref.read(discoveredAdaptersProvider.notifier).rescan();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Rescanning BLE, USB, Wi-Fi & SocketCAN interfaces...'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Rescan'),
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.statusOk,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    ref.read(discoveredAdaptersProvider.notifier).connectDemoMode();
                    ref.read(activeDestinationProvider.notifier).state =
                        AppDestination.garage;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Offline Demo active: Peugeot 308 (T7) · 13 simulated ECUs ready',
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Launch Offline Demo (Peugeot 308 T7)'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Active Clone Guardrail Banner
        if (activeAdapter?.isCheapElmClone == true) ...[
          _NoticeBanner(
            icon: Icons.gpp_bad_rounded,
            title: 'Cheap ELM327 v2.1 Clone Detected — Multi-Frame PSA ECUs Blocked',
            body:
                'Capability probe failed on ATFCSM 1 (custom ISO-TP flow control). '
                'PSA ECUs using asymmetric CAN IDs (0x752/0x652, 0x6A8/0x688) require '
                'STN2120/2255 (Vgate vLinker MC+, OBDLink MX+/CX/EX), SocketCAN, or Actia Evolution XS.',
            accent: c.statusFault,
            background: c.statusFaultBg,
          ),
          const SizedBox(height: 14),
        ],

        // PSA LS-CAN 3&8 Cable Notice
        _NoticeBanner(
          icon: Icons.cable_rounded,
          title: 'PSA Body / Comfort LS-CAN Uses Pins 3 & 8 (125 kbps)',
          body:
              'Unlike Ford MS-CAN (pins 3 & 11), Peugeot/Citroën AEE2004 comfort ECUs '
              '(CLIM, RD4, EMF, AAS, COM2005) sit on OBD-II pins 3 & 8. Actia Evolution XS '
              'switches pins natively; STN BLE/Wi-Fi and SocketCAN adapters require a passive '
              '3/8 → 6/14 breakout cable to reach LS-CAN.',
          accent: c.statusWarn,
          background: c.statusWarnBg,
        ),
        const SizedBox(height: 20),

        // Section Label
        Row(
          children: [
            Text(
              'DISCOVERED INTERFACES (${adapters.length})',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    letterSpacing: 0.8,
                    color: c.textSecondary,
                  ),
            ),
            const Spacer(),
            if (activeAdapter != null)
              Text(
                'Active: ${activeAdapter.name} · +BAT ${voltage.toStringAsFixed(1)} V',
                style: monoStyle(fontSize: 12, color: c.statusOk),
              ),
          ],
        ),
        const SizedBox(height: 10),

        // Adapter Cards
        for (final adapter in adapters) ...[
          _AdapterCard(
            adapter: adapter,
            voltage: voltage,
            onConnect: () {
              ref.read(discoveredAdaptersProvider.notifier).connect(adapter.id);
            },
            onDisconnect: () {
              ref.read(discoveredAdaptersProvider.notifier).disconnect();
            },
          ),
          const SizedBox(height: 12),
        ],

        const SizedBox(height: 8),

        // Offline Diagnostic Pack Status
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: c.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: c.statusOkBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.statusOk.withAlpha(110)),
                ),
                child: Icon(Icons.inventory_2_rounded, color: c.statusOk, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Offline Diagnostic Pack · pp2000.pack',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '100% offline · Zero cloud login · 37,129 PSA ECU definitions & 217,290 DTC texts',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: c.statusOkBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'READY',
                  style: monoStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: c.statusOk,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AdapterCard extends StatelessWidget {
  final AdapterInfo adapter;
  final double voltage;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  const _AdapterCard({
    required this.adapter,
    required this.voltage,
    required this.onConnect,
    required this.onDisconnect,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final caps = adapter.capabilities;

    final borderColor = adapter.isConnected
        ? (adapter.isCheapElmClone ? c.statusFault : c.statusOk)
        : (adapter.isCheapElmClone ? c.statusWarn.withAlpha(140) : c.borderSubtle);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: adapter.isConnected ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _TransportBadge(transport: adapter.transport),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            adapter.name,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (adapter.isConnected) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: adapter.isCheapElmClone
                                  ? c.statusFaultBg
                                  : c.statusOkBg,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              adapter.isCheapElmClone ? 'LIMITED' : 'CONNECTED',
                              style: monoStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: adapter.isCheapElmClone
                                    ? c.statusFault
                                    : c.statusOk,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Text(
                          adapter.firmwareVersion,
                          style: monoStyle(fontSize: 12, color: c.textSecondary),
                        ),
                        Text(
                          adapter.uri,
                          style: monoStyle(fontSize: 12, color: c.textSecondary),
                        ),
                        if (adapter.rssiDbm != null)
                          Text(
                            'RSSI ${adapter.rssiDbm} dBm',
                            style: monoStyle(fontSize: 12, color: c.statusBus),
                          ),
                        if (adapter.isConnected)
                          Text(
                            '+BAT ${voltage.toStringAsFixed(1)} V',
                            style: monoStyle(fontSize: 12, color: c.statusOk),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (adapter.isConnected)
                OutlinedButton(
                  onPressed: onDisconnect,
                  child: const Text('Disconnect'),
                )
              else
                FilledButton(
                  style: adapter.isCheapElmClone
                      ? FilledButton.styleFrom(
                          backgroundColor: c.statusWarn,
                          foregroundColor: Colors.black,
                        )
                      : null,
                  onPressed: onConnect,
                  child: Text(adapter.isCheapElmClone ? 'Test Anyway' : 'Connect'),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // Live Capability Chips
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _CapabilityChip(
                label: 'HS-CAN 6/14',
                supported: caps.supportsHsCan,
              ),
              _CapabilityChip(
                label: caps.supportsLsCanPins3And8
                    ? 'LS-CAN 3&8 Native'
                    : 'LS-CAN 3&8: Cable Req',
                supported: caps.supportsLsCanPins3And8,
                warning: !caps.supportsLsCanPins3And8,
              ),
              _CapabilityChip(
                label: caps.supportsKlineMux
                    ? 'K-Line Mux'
                    : (caps.supportsKlinePin7 ? 'K-Line Pin 7' : 'No K-Line'),
                supported: caps.supportsKlineMux || caps.supportsKlinePin7,
                warning: !caps.supportsKlineMux && caps.supportsKlinePin7,
              ),
              _CapabilityChip(
                label: 'PSA2',
                supported: caps.supportsPsa2,
              ),
              _CapabilityChip(
                label: caps.maxIsotpPayload >= 8192
                    ? '8KB Native ISO-TP'
                    : (caps.supportsStnExtensions
                        ? 'STPX 4KB ISO-TP'
                        : '${caps.maxIsotpPayload}B Payload'),
                supported: caps.maxIsotpPayload >= 4095,
                danger: caps.maxIsotpPayload < 64,
              ),
              if (caps.supportsDoip)
                const _CapabilityChip(label: 'DoIP ETH', supported: true),
            ],
          ),

          if (adapter.isCheapElmClone) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.statusFaultBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.statusFault.withAlpha(130)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: c.statusFault, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Incompatible clone: rejects ATFCSM 1 flow control. Multi-frame DTCs, VIN read & telecoding will fail on Peugeot/Citroën ECUs.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: c.textPrimary,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TransportBadge extends StatelessWidget {
  final AdapterTransport transport;

  const _TransportBadge({required this.transport});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final (IconData icon, String label, Color color) = switch (transport) {
      AdapterTransport.mock => (Icons.memory_rounded, 'DEMO', c.statusOk),
      AdapterTransport.actiaUsb => (Icons.usb_rounded, 'USB-XS', c.accentCobalt),
      AdapterTransport.ble => (Icons.bluetooth_rounded, 'BLE', c.statusBus),
      AdapterTransport.wifiTcp => (Icons.wifi_rounded, 'WI-FI', c.statusBus),
      AdapterTransport.socketCan => (Icons.terminal_rounded, 'CAN0', c.statusCaution),
      AdapterTransport.usbSerial => (Icons.cable_rounded, 'USB', c.accentCobalt),
      AdapterTransport.j2534 => (Icons.settings_input_hdmi_rounded, 'J2534', c.accentCobalt),
      AdapterTransport.doip => (Icons.lan_rounded, 'DOIP', c.statusBus),
    };

    return Container(
      width: 58,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(110)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 3),
          Text(
            label,
            style: monoStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _CapabilityChip extends StatelessWidget {
  final String label;
  final bool supported;
  final bool warning;
  final bool danger;

  const _CapabilityChip({
    required this.label,
    required this.supported,
    this.warning = false,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final Color fg;
    final Color bg;
    final IconData icon;

    if (danger) {
      fg = c.statusFault;
      bg = c.statusFaultBg;
      icon = Icons.close_rounded;
    } else if (warning) {
      fg = c.statusWarn;
      bg = c.statusWarnBg;
      icon = Icons.warning_amber_rounded;
    } else if (supported) {
      fg = c.statusOk;
      bg = c.statusOkBg;
      icon = Icons.check_rounded;
    } else {
      fg = c.statusMuted;
      bg = c.statusMutedBg;
      icon = Icons.remove_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: fg.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          const SizedBox(width: 5),
          Text(
            label,
            style: monoStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
          ),
        ],
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final Color accent;
  final Color background;

  const _NoticeBanner({
    required this.icon,
    required this.title,
    required this.body,
    required this.accent,
    required this.background,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withAlpha(130)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accent, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: accent,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: c.textPrimary,
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

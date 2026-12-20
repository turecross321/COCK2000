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

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 720;
        final horizontalPad = isWide ? 28.0 : 16.0;

        return ListView(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            isWide ? 24 : 16,
            horizontalPad,
            32,
          ),
          children: [
            // Simple header
            Row(
              children: [
                Text(
                  'Adapters',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const Spacer(),
                if (activeAdapter == null) ...[
                  TextButton(
                    onPressed: () {
                      ref
                          .read(discoveredAdaptersProvider.notifier)
                          .connectDemoMode();
                      ref.read(activeDestinationProvider.notifier).state =
                          AppDestination.garage;
                    },
                    child: const Text('Try Fake Data'),
                  ),
                  const SizedBox(width: 6),
                ],
                OutlinedButton(
                  onPressed: () {
                    ref.read(discoveredAdaptersProvider.notifier).rescan();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Scanning for adapters...'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                  child: const Text('Scan'),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Flat adapter list separated by 1px dividers
            Container(
              decoration: BoxDecoration(
                color: c.surfaceCard,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < adapters.length; i++) ...[
                    _AdapterRow(
                      adapter: adapters[i],
                      onConnect: () {
                        ref
                            .read(discoveredAdaptersProvider.notifier)
                            .connect(adapters[i].id);
                      },
                      onDisconnect: () {
                        ref
                            .read(discoveredAdaptersProvider.notifier)
                            .disconnect();
                      },
                    ),
                    if (i < adapters.length - 1)
                      Divider(height: 1, color: c.borderSubtle),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 16),
            Text(
              'Offline pack ready · 37,129 PSA ECU definitions · LS-CAN uses pins 3 & 8',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    color: c.statusMuted,
                  ),
            ),
          ],
        );
      },
    );
  }
}

class _AdapterRow extends StatelessWidget {
  final AdapterInfo adapter;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  const _AdapterRow({
    required this.adapter,
    required this.onConnect,
    required this.onDisconnect,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;

    final icon = switch (adapter.transport) {
      AdapterTransport.mock => Icons.memory_rounded,
      AdapterTransport.actiaUsb => Icons.usb_rounded,
      AdapterTransport.ble => Icons.bluetooth_rounded,
      AdapterTransport.wifiTcp => Icons.wifi_rounded,
      AdapterTransport.socketCan => Icons.terminal_rounded,
      AdapterTransport.usbSerial => Icons.cable_rounded,
      AdapterTransport.j2534 => Icons.settings_input_hdmi_rounded,
      AdapterTransport.doip => Icons.lan_rounded,
    };

    final subtitle = _buildSubtitle(adapter);
    final connectedDotColor =
        adapter.isCheapElmClone ? c.statusFault : c.statusOk;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: c.surfaceInset,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              icon,
              size: 18,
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
                          color: connectedDotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        adapter.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w400,
                    color: c.statusMuted,
                  ),
                ),
                if (adapter.isCheapElmClone) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Cheap ELM327 clone — rejects ATFCSM 1; multi-frame PSA ECUs unsupported',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: c.statusWarn,
                        ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (adapter.isConnected)
            OutlinedButton(
              onPressed: onDisconnect,
              child: const Text('Connected'),
            )
          else
            OutlinedButton(
              onPressed: onConnect,
              child: const Text('Connect'),
            ),
        ],
      ),
    );
  }

  String _buildSubtitle(AdapterInfo adapter) {
    final transportLabel = switch (adapter.transport) {
      AdapterTransport.mock => 'Simulated',
      AdapterTransport.actiaUsb => 'Actia USB',
      AdapterTransport.ble => 'BLE',
      AdapterTransport.wifiTcp => 'Wi-Fi',
      AdapterTransport.socketCan => 'SocketCAN',
      AdapterTransport.usbSerial => 'USB',
      AdapterTransport.j2534 => 'J2534',
      AdapterTransport.doip => 'DoIP',
    };

    final caps = adapter.capabilities;
    final buses = <String>[];
    if (caps.supportsHsCan) buses.add('HS-CAN');
    if (caps.supportsLsCanPins3And8) buses.add('LS-CAN');
    if (caps.supportsKlineMux || caps.supportsKlinePin7) buses.add('K-Line');
    if (caps.supportsDoip) buses.add('DoIP');

    final parts = <String>[
      transportLabel,
      adapter.firmwareVersion,
      if (buses.isNotEmpty) buses.join(' & '),
    ];
    return parts.join(' · ');
  }
}

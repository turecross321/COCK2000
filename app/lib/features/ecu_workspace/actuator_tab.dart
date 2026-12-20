import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

@immutable
class _ActuatorSpec {
  final String id;
  final String name;
  final String didHex;
  final String description;
  final String feedbackLabel;
  final String feedbackUnit;
  final double activeFeedbackValue;

  const _ActuatorSpec({
    required this.id,
    required this.name,
    required this.didHex,
    required this.description,
    required this.feedbackLabel,
    required this.feedbackUnit,
    required this.activeFeedbackValue,
  });
}

const List<_ActuatorSpec> _actuatorSpecs = [
  _ActuatorSpec(
    id: 'fan_low',
    name: 'Cooling Fan Low Speed (GMV1)',
    didHex: '0x2F 01 10',
    description: 'Activates radiator fan low-speed relay.',
    feedbackLabel: 'Duty',
    feedbackUnit: '%',
    activeFeedbackValue: 45.0,
  ),
  _ActuatorSpec(
    id: 'fan_high',
    name: 'Cooling Fan High Speed (GMV2)',
    didHex: '0x2F 01 11',
    description: 'Engages full-speed cooling fan relay (~25 A).',
    feedbackLabel: 'Duty',
    feedbackUnit: '%',
    activeFeedbackValue: 95.0,
  ),
  _ActuatorSpec(
    id: 'fuel_pump',
    name: 'Fuel Pump Prime Relay',
    didHex: '0x2F 01 24',
    description: 'Energizes low-pressure lift pump to prime rail.',
    feedbackLabel: 'Current',
    feedbackUnit: 'A',
    activeFeedbackValue: 6.4,
  ),
  _ActuatorSpec(
    id: 'egr_cycle',
    name: 'EGR Valve Cycle Sweep',
    didHex: '0x2F 01 38',
    description: 'Sweeps electric EGR valve 0% → 80%.',
    feedbackLabel: 'Position',
    feedbackUnit: '%',
    activeFeedbackValue: 78.5,
  ),
  _ActuatorSpec(
    id: 'injector_cutout',
    name: 'Injector Buzz / Cutout Test',
    didHex: '0x2F 01 40',
    description: 'Pulses injectors sequentially for acoustic check.',
    feedbackLabel: 'Pulse',
    feedbackUnit: 'ms',
    activeFeedbackValue: 1.85,
  ),
  _ActuatorSpec(
    id: 'bsi_door_locks',
    name: 'BSI Door Lock / Unlock Cycle',
    didHex: '0x2F 02 05',
    description: 'Cycles central locking actuators via BSI2004.',
    feedbackLabel: 'Draw',
    feedbackUnit: 'mA',
    activeFeedbackValue: 420.0,
  ),
];

@immutable
class _ActuatorRunState {
  final String? activeId;
  final int remainingSeconds;
  final double progress; // 0..1

  const _ActuatorRunState({
    this.activeId,
    this.remainingSeconds = 0,
    this.progress = 0.0,
  });

  bool get isActive => activeId != null;
}

class _ActuatorController extends StateNotifier<_ActuatorRunState> {
  final Ref _ref;
  Timer? _timer;

  _ActuatorController(this._ref) : super(const _ActuatorRunState());

  void startTest(_ActuatorSpec spec) {
    _timer?.cancel();
    _logFrame('TX', '${spec.didHex} 03 64', 'Timed 5s Activation (${spec.name})');
    var ticks = 50; // 50 * 100ms = 5s
    state = _ActuatorRunState(
      activeId: spec.id,
      remainingSeconds: 5,
      progress: 1.0,
    );

    _timer = Timer.periodic(const Duration(milliseconds: 100), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      ticks--;
      if (ticks <= 0) {
        t.cancel();
        _logFrame(
          'TX',
          '${spec.didHex} 00',
          'ReturnControlToECU (${spec.name} complete)',
        );
        state = const _ActuatorRunState();
      } else {
        state = _ActuatorRunState(
          activeId: spec.id,
          remainingSeconds: (ticks / 10).ceil(),
          progress: ticks / 50.0,
        );
      }
    });
  }

  void stopAll() {
    _timer?.cancel();
    if (state.isActive) {
      _logFrame('TX', '2F FF FF 00', 'ReturnControlToECU (ALL OUTPUTS)');
    }
    state = const _ActuatorRunState();
  }

  void _logFrame(String direction, String hex, String note) {
    final ecu = _ref.read(selectedEcuProvider);
    final channel = ecu != null
        ? '0x${ecu.txId.toRadixString(16).toUpperCase()}'
        : '0x6A8';
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: direction,
            layer: 'UDS',
            channel: channel,
            payloadHex: hex,
            decodedNote: note,
          ),
        );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final _actuatorControlProvider =
    StateNotifierProvider<_ActuatorController, _ActuatorRunState>(
  (ref) => _ActuatorController(ref),
);

class ActuatorTab extends ConsumerWidget {
  const ActuatorTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final runState = ref.watch(_actuatorControlProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final dpf = ref.watch(dpfStatusProvider);

    final engineOffOk = !dpf.regenActive;
    const ignitionOnOk = true;
    final voltageOk = voltage >= 12.2;
    final allPreconditionsMet = engineOffOk && ignitionOnOk && voltageOk;

    final preconditionText =
        'Ignition ON · ${engineOffOk ? 'Engine OFF' : 'Engine Running'} · ${voltage.toStringAsFixed(1)} V ${voltageOk ? 'OK' : 'LOW'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Single compact quiet preconditions line
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: allPreconditionsMet ? wc.statusOk : wc.statusFault,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                preconditionText,
                style: monoStyle(
                  fontSize: 12.5,
                  color: allPreconditionsMet ? wc.textSecondary : wc.statusFault,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (runState.isActive)
              TextButton(
                onPressed: () =>
                    ref.read(_actuatorControlProvider.notifier).stopAll(),
                style: TextButton.styleFrom(
                  foregroundColor: wc.statusFault,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Stop All'),
              ),
          ],
        ),
        const SizedBox(height: 12),

        // Clean 2-column (or 1-column on mobile) flat actuator table
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final twoCol = constraints.maxWidth >= 780;
              if (!twoCol) {
                return Container(
                  decoration: BoxDecoration(
                    color: wc.surfaceCard,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: wc.borderSubtle),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ListView.separated(
                      itemCount: _actuatorSpecs.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: wc.borderSubtle),
                      itemBuilder: (context, index) => _buildRow(
                        context,
                        ref,
                        _actuatorSpecs[index],
                        runState,
                        allPreconditionsMet,
                      ),
                    ),
                  ),
                );
              }

              // 2-column flat layout with 1px hairline grid dividers
              final rowCount = (_actuatorSpecs.length / 2).ceil();
              return Container(
                decoration: BoxDecoration(
                  color: wc.surfaceCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: wc.borderSubtle),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: ListView.separated(
                    itemCount: rowCount,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: wc.borderSubtle),
                    itemBuilder: (context, rowIdx) {
                      final left = _actuatorSpecs[rowIdx * 2];
                      final rightIdx = rowIdx * 2 + 1;
                      final right = rightIdx < _actuatorSpecs.length
                          ? _actuatorSpecs[rightIdx]
                          : null;

                      return IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _buildRow(
                                context,
                                ref,
                                left,
                                runState,
                                allPreconditionsMet,
                              ),
                            ),
                            VerticalDivider(width: 1, color: wc.borderSubtle),
                            Expanded(
                              child: right != null
                                  ? _buildRow(
                                      context,
                                      ref,
                                      right,
                                      runState,
                                      allPreconditionsMet,
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRow(
    BuildContext context,
    WidgetRef ref,
    _ActuatorSpec spec,
    _ActuatorRunState runState,
    bool allPreconditionsMet,
  ) {
    final wc = context.workshopColors;
    final isThisActive = runState.activeId == spec.id;
    final canStart = allPreconditionsMet && !runState.isActive;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: isThisActive ? wc.statusWarn : wc.statusMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            spec.name,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: wc.textPrimary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          spec.didHex,
                          style: monoStyle(
                            fontSize: 11,
                            color: wc.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isThisActive
                          ? '${spec.feedbackLabel}: ${spec.activeFeedbackValue.toStringAsFixed(1)} ${spec.feedbackUnit} · ${runState.remainingSeconds}s remaining'
                          : spec.description,
                      style: isThisActive
                          ? monoStyle(fontSize: 12, color: wc.statusWarn)
                          : TextStyle(fontSize: 12.5, color: wc.textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (isThisActive)
                OutlinedButton(
                  onPressed: () =>
                      ref.read(_actuatorControlProvider.notifier).stopAll(),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(68, 34),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    foregroundColor: wc.statusFault,
                    side: BorderSide(color: wc.statusFault),
                  ),
                  child: const Text('Stop', style: TextStyle(fontSize: 12.5)),
                )
              else
                OutlinedButton(
                  onPressed: canStart
                      ? () => ref
                          .read(_actuatorControlProvider.notifier)
                          .startTest(spec)
                      : null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(68, 34),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    side: BorderSide(color: wc.borderSubtle),
                  ),
                  child: const Text('Test', style: TextStyle(fontSize: 12.5)),
                ),
            ],
          ),
        ),
        if (isThisActive)
          LinearProgressIndicator(
            value: runState.progress,
            minHeight: 2,
            backgroundColor: wc.borderSubtle,
            valueColor: AlwaysStoppedAnimation<Color>(wc.statusWarn),
          ),
      ],
    );
  }
}

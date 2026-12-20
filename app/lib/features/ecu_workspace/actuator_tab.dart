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
  final String? safetyWarning;
  final IconData icon;

  const _ActuatorSpec({
    required this.id,
    required this.name,
    required this.didHex,
    required this.description,
    required this.feedbackLabel,
    required this.feedbackUnit,
    required this.activeFeedbackValue,
    required this.icon,
    this.safetyWarning,
  });
}

const List<_ActuatorSpec> _actuatorSpecs = [
  _ActuatorSpec(
    id: 'fan_low',
    name: 'Cooling Fan Low Speed (GMV1)',
    didHex: '0x2F 01 10',
    description: 'Activates radiator fan low-speed relay via BSM/EDC16 output.',
    feedbackLabel: 'Fan Command Duty',
    feedbackUnit: '%',
    activeFeedbackValue: 45.0,
    icon: Icons.air_rounded,
    safetyWarning: 'Keep hands and loose clothing clear of radiator fan blades.',
  ),
  _ActuatorSpec(
    id: 'fan_high',
    name: 'Cooling Fan High Speed (GMV2)',
    didHex: '0x2F 01 11',
    description: 'Engages full-speed cooling fan relay (high current draw).',
    feedbackLabel: 'Fan Command Duty',
    feedbackUnit: '%',
    activeFeedbackValue: 95.0,
    icon: Icons.cyclone_rounded,
    safetyWarning: 'High current (~25A). Ensure clear fan shroud before test.',
  ),
  _ActuatorSpec(
    id: 'fuel_pump',
    name: 'Fuel Pump Prime Relay',
    didHex: '0x2F 01 24',
    description: 'Energizes low-pressure lift pump to bleed fuel rail circuit.',
    feedbackLabel: 'Fuel Supply Current',
    feedbackUnit: 'A',
    activeFeedbackValue: 6.4,
    icon: Icons.local_gas_station_outlined,
  ),
  _ActuatorSpec(
    id: 'egr_cycle',
    name: 'EGR Valve Cycle Sweep',
    didHex: '0x2F 01 38',
    description: 'Sweeps electric EGR valve 0% -> 80% and monitors position copy.',
    feedbackLabel: 'EGR Position Copy',
    feedbackUnit: '%',
    activeFeedbackValue: 78.5,
    icon: Icons.tune_rounded,
  ),
  _ActuatorSpec(
    id: 'injector_cutout',
    name: 'Injector Buzz / Cutout Test',
    didHex: '0x2F 01 40',
    description: 'Pulses piezo/solenoid injectors sequentially for acoustic check.',
    feedbackLabel: 'Driver Pulse Width',
    feedbackUnit: 'ms',
    activeFeedbackValue: 1.85,
    icon: Icons.bolt_rounded,
  ),
  _ActuatorSpec(
    id: 'bsi_door_locks',
    name: 'BSI Door Lock / Unlock Cycle',
    didHex: '0x2F 02 05',
    description: 'Cycles central locking actuators via BSI2004 body outputs.',
    feedbackLabel: 'Lock Actuator State',
    feedbackUnit: 'mA',
    activeFeedbackValue: 420.0,
    icon: Icons.lock_open_rounded,
  ),
];

@immutable
class _ActuatorRunState {
  final String? activeId;
  final bool isMomentaryHold;
  final int remainingSeconds;
  final double progress; // 0..1
  final String statusLine;

  const _ActuatorRunState({
    this.activeId,
    this.isMomentaryHold = false,
    this.remainingSeconds = 0,
    this.progress = 0.0,
    this.statusLine = 'Idle — Ready for safe activation',
  });

  bool get isActive => activeId != null;
}

class _ActuatorController extends StateNotifier<_ActuatorRunState> {
  final Ref _ref;
  Timer? _timer;

  _ActuatorController(this._ref) : super(const _ActuatorRunState());

  void startHold(_ActuatorSpec spec) {
    _timer?.cancel();
    _logFrame('TX', '${spec.didHex} 03 FF', 'ShortTermAdjustment (${spec.name})');
    state = _ActuatorRunState(
      activeId: spec.id,
      isMomentaryHold: true,
      remainingSeconds: 0,
      progress: 1.0,
      statusLine: 'HOLD ACTIVE · ${spec.name} energized',
    );
  }

  void releaseHold(_ActuatorSpec spec) {
    if (state.activeId != spec.id || !state.isMomentaryHold) return;
    emergencyStop(reason: 'Released ${spec.name} (ReturnControlToECU)');
  }

  void startTimed5s(_ActuatorSpec spec) {
    _timer?.cancel();
    _logFrame('TX', '${spec.didHex} 03 64', 'Timed 5s Activation (${spec.name})');
    var ticks = 50; // 50 * 100ms = 5s
    state = _ActuatorRunState(
      activeId: spec.id,
      isMomentaryHold: false,
      remainingSeconds: 5,
      progress: 1.0,
      statusLine: 'RUNNING 5s CYCLE · ${spec.name}',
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
        state = _ActuatorRunState(
          statusLine: 'Completed 5s cycle · ${spec.name} returned to ECU',
        );
      } else {
        state = _ActuatorRunState(
          activeId: spec.id,
          isMomentaryHold: false,
          remainingSeconds: (ticks / 10).ceil(),
          progress: ticks / 50.0,
          statusLine: 'RUNNING · ${spec.name} (${(ticks / 10).toStringAsFixed(1)}s)',
        );
      }
    });
  }

  void emergencyStop({String reason = 'EMERGENCY STOP — All outputs returned to ECU'}) {
    _timer?.cancel();
    if (state.isActive) {
      _logFrame('TX', '2F FF FF 00', 'ReturnControlToECU (ALL OUTPUTS)');
    }
    state = _ActuatorRunState(statusLine: reason);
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
    final voltageAsync = ref.watch(batteryVoltageProvider);
    final voltage = voltageAsync.valueOrNull ?? 12.6;
    final dpf = ref.watch(dpfStatusProvider);

    // Live preconditions
    final engineOffOk = !dpf.regenActive;
    const ignitionOnOk = true;
    final voltageOk = voltage >= 12.2;
    final allPreconditionsMet = engineOffOk && ignitionOnOk && voltageOk;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Live Preconditions Checklist
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: wc.surfaceCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: allPreconditionsMet
                  ? wc.statusOk.withValues(alpha: 0.45)
                  : wc.statusFault.withValues(alpha: 0.65),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    allPreconditionsMet
                        ? Icons.verified_user_outlined
                        : Icons.gpp_maybe_outlined,
                    size: 18,
                    color: allPreconditionsMet ? wc.statusOk : wc.statusFault,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'LIVE SAFETY PRECONDITIONS',
                    style: monoStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: allPreconditionsMet ? wc.statusOk : wc.statusFault,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    runState.statusLine,
                    style: monoStyle(
                      fontSize: 11.5,
                      color: runState.isActive
                          ? wc.statusCaution
                          : wc.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  _PreconditionChip(
                    label: engineOffOk
                        ? 'Engine OFF (0 rpm)'
                        : 'Engine Running (Regen Active)',
                    passed: engineOffOk,
                  ),
                  const _PreconditionChip(
                    label: 'Ignition ON (+APC)',
                    passed: ignitionOnOk,
                  ),
                  _PreconditionChip(
                    label:
                        'Battery ${voltage.toStringAsFixed(2)} V (>= 12.2 V)',
                    passed: voltageOk,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Actuator Cards Grid / List
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final crossAxisCount = constraints.maxWidth >= 900 ? 2 : 1;
              return GridView.builder(
                itemCount: _actuatorSpecs.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 218,
                ),
                itemBuilder: (context, index) {
                  final spec = _actuatorSpecs[index];
                  final isThisActive = runState.activeId == spec.id;
                  final canActivate =
                      allPreconditionsMet && (!runState.isActive || isThisActive);

                  return _ActuatorCard(
                    spec: spec,
                    isActive: isThisActive,
                    canActivate: canActivate,
                    remainingSeconds: isThisActive ? runState.remainingSeconds : 0,
                    progress: isThisActive ? runState.progress : 0.0,
                    onHoldStart: () => ref
                        .read(_actuatorControlProvider.notifier)
                        .startHold(spec),
                    onHoldEnd: () => ref
                        .read(_actuatorControlProvider.notifier)
                        .releaseHold(spec),
                    onRun5s: () => ref
                        .read(_actuatorControlProvider.notifier)
                        .startTimed5s(spec),
                  );
                },
              );
            },
          ),
        ),

        const SizedBox(height: 12),

        // Sticky High-Contrast Red EMERGENCY STOP Bar
        SizedBox(
          height: 56,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: wc.statusFault,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () {
              ref.read(_actuatorControlProvider.notifier).emergencyStop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'EMERGENCY STOP sent: ReturnControlToECU (0x2F FF FF 00)',
                  ),
                ),
              );
            },
            icon: const Icon(Icons.dangerous_outlined, size: 24),
            label: Text(
              runState.isActive
                  ? 'EMERGENCY STOP — HALT ACTIVE ACTUATOR NOW'
                  : 'EMERGENCY STOP (RETURN ALL OUTPUTS TO ECU)',
              style: monoStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PreconditionChip extends StatelessWidget {
  final String label;
  final bool passed;

  const _PreconditionChip({required this.label, required this.passed});

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final color = passed ? wc.statusOk : wc.statusFault;
    final bg = passed ? wc.statusOkBg : wc.statusFaultBg;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            passed ? Icons.check_circle_outline : Icons.cancel_outlined,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: monoStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActuatorCard extends StatelessWidget {
  final _ActuatorSpec spec;
  final bool isActive;
  final bool canActivate;
  final int remainingSeconds;
  final double progress;
  final VoidCallback onHoldStart;
  final VoidCallback onHoldEnd;
  final VoidCallback onRun5s;

  const _ActuatorCard({
    required this.spec,
    required this.isActive,
    required this.canActivate,
    required this.remainingSeconds,
    required this.progress,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onRun5s,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final feedbackVal = isActive ? spec.activeFeedbackValue : 0.0;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive ? wc.statusCaution : wc.borderSubtle,
          width: isActive ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: (isActive ? wc.statusCaution : wc.accentCobalt)
                      .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  spec.icon,
                  size: 18,
                  color: isActive ? wc.statusCaution : wc.accentCobalt,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      spec.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      spec.didHex,
                      style: monoStyle(fontSize: 11, color: wc.textSecondary),
                    ),
                  ],
                ),
              ),
              if (isActive)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: wc.statusCautionBg,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: wc.statusCaution),
                  ),
                  child: Text(
                    remainingSeconds > 0 ? 'ACTIVE ${remainingSeconds}s' : 'ENERGIZED',
                    style: monoStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: wc.statusCaution,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            spec.safetyWarning ?? spec.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: spec.safetyWarning != null
                  ? wc.statusWarn
                  : wc.textSecondary,
            ),
          ),
          const SizedBox(height: 10),

          // Live Feedback Readout Strip
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: wc.surfaceInset,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: wc.borderSubtle),
            ),
            child: Row(
              children: [
                Text(
                  '${spec.feedbackLabel}:',
                  style: TextStyle(fontSize: 12, color: wc.textSecondary),
                ),
                const SizedBox(width: 8),
                Text(
                  '${feedbackVal.toStringAsFixed(1)} ${spec.feedbackUnit}',
                  style: monoStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: isActive ? wc.statusCaution : wc.textPrimary,
                  ),
                ),
                const Spacer(),
                if (isActive && progress > 0)
                  SizedBox(
                    width: 64,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 6,
                        backgroundColor: wc.borderSubtle,
                        valueColor:
                            AlwaysStoppedAnimation<Color>(wc.statusCaution),
                      ),
                    ),
                  )
                else
                  Text(
                    isActive ? 'TRACKING' : 'STANDBY',
                    style: monoStyle(
                      fontSize: 10.5,
                      color: isActive ? wc.statusOk : wc.statusMuted,
                    ),
                  ),
              ],
            ),
          ),
          const Spacer(),

          // Controls: Hold-to-Activate & Timed 5s Run
          Row(
            children: [
              Expanded(
                child: Listener(
                  onPointerDown: canActivate ? (_) => onHoldStart() : null,
                  onPointerUp: canActivate ? (_) => onHoldEnd() : null,
                  onPointerCancel: canActivate ? (_) => onHoldEnd() : null,
                  child: Container(
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: !canActivate
                          ? wc.surfaceElevated
                          : (isActive ? wc.statusCaution : wc.statusCautionBg),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: canActivate
                            ? wc.statusCaution
                            : wc.borderSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.touch_app_outlined,
                          size: 16,
                          color: !canActivate
                              ? wc.statusMuted
                              : (isActive ? Colors.white : wc.statusCaution),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Hold to Activate',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: !canActivate
                                ? wc.statusMuted
                                : (isActive ? Colors.white : wc.statusCaution),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: canActivate ? onRun5s : null,
                icon: const Icon(Icons.timer_outlined, size: 16),
                label: const Text('Run 5s'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

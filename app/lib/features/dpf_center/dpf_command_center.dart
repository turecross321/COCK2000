import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

/// Dedicated PSA DPF / FAP & Eolys Command Center.
class DpfCommandCenterScreen extends ConsumerWidget {
  const DpfCommandCenterScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final dpf = ref.watch(dpfStatusProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final pids = ref.watch(livePidsProvider);

    final coolantTempC =
        pids.where((p) => p.id == 'coolant_temp').firstOrNull?.value ?? 88.0;
    final vehicleSpeedKmh =
        pids.where((p) => p.id == 'vehicle_speed').firstOrNull?.value ?? 0.0;

    final battOk = voltage >= 12.2;
    final coolantOk = coolantTempC >= 65.0;
    final stationaryOk = vehicleSpeedKmh <= 1.0;

    final eolysFrac = dpf.eolysCapacityMl > 0
        ? (dpf.eolysRemainingMl / dpf.eolysCapacityMl).clamp(0.0, 1.0)
        : 0.0;
    final eolysPct = (eolysFrac * 100).round();
    final cyclePct = dpf.avgRegenDistanceKm > 0
        ? ((dpf.kmSinceLastRegen / dpf.avgRegenDistanceKm) * 100)
            .clamp(0, 100)
            .round()
        : 0;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Clean page header
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'DPF Command Center',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${vehicle.make} ${vehicle.model} · EDC16C34 + ADDGO3',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: dpf.regenActive ? c.statusCaution : c.statusOk,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    dpf.regenActive ? 'Regeneration active' : 'Regen idle',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: dpf.regenActive ? c.statusCaution : c.textSecondary,
                    ),
                  ),
                  if (dpf.regenActive) ...[
                    const SizedBox(width: 12),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        foregroundColor: c.statusFault,
                        side: BorderSide(color: c.borderSubtle),
                      ),
                      onPressed: () {
                        ref.read(dpfStatusProvider.notifier).stopRegen();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Forced regeneration aborted.'),
                          ),
                        );
                      },
                      child: const Text('Abort'),
                    ),
                  ],
                ],
              ),

              const SizedBox(height: 20),

              // 4-Metric Summary Strip
              Container(
                decoration: BoxDecoration(
                  color: c.surfaceCard,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final metrics = [
                      _MetricData(
                        label: 'Soot Load',
                        value: '${dpf.sootLoadPercent.toStringAsFixed(0)}%',
                        detail: '${dpf.sootMassGrams.toStringAsFixed(1)} g',
                        fraction: (dpf.sootLoadPercent / 100.0).clamp(0.0, 1.0),
                        barColor: dpf.sootLoadPercent >= 75
                            ? c.statusFault
                            : (dpf.sootLoadPercent >= 50
                                ? c.statusWarn
                                : c.accentCobalt),
                      ),
                      _MetricData(
                        label: 'Diff Pressure',
                        value: '${dpf.diffPressureMbar.toStringAsFixed(1)} mbar',
                        detail: '0–200 mbar',
                        fraction:
                            (dpf.diffPressureMbar / 200.0).clamp(0.0, 1.0),
                        barColor: dpf.diffPressureMbar >= 100
                            ? c.statusFault
                            : (dpf.diffPressureMbar >= 45
                                ? c.statusWarn
                                : c.accentCobalt),
                      ),
                      _MetricData(
                        label: 'Exhaust Temp',
                        value: '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
                        detail: dpf.regenActive ? 'Post-injection' : 'Upstream',
                        fraction: (dpf.exhaustTempC / 750.0).clamp(0.0, 1.0),
                        barColor: dpf.exhaustTempC >= 520
                            ? c.statusCaution
                            : c.accentCobalt,
                      ),
                      _MetricData(
                        label: 'Eolys Tank',
                        value: '${dpf.eolysRemainingMl.toStringAsFixed(0)} mL',
                        detail:
                            '$eolysPct% of ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL',
                        fraction: eolysFrac,
                        barColor: eolysFrac <= 0.15
                            ? c.statusFault
                            : (eolysFrac <= 0.30
                                ? c.statusWarn
                                : c.accentCobalt),
                      ),
                    ];

                    if (constraints.maxWidth >= 680) {
                      return IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (int i = 0; i < metrics.length; i++) ...[
                              if (i > 0)
                                VerticalDivider(width: 1, color: c.borderSubtle),
                              Expanded(child: _MetricCell(data: metrics[i])),
                            ],
                          ],
                        ),
                      );
                    }

                    return Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: _MetricCell(data: metrics[0])),
                            Container(width: 1, height: 84, color: c.borderSubtle),
                            Expanded(child: _MetricCell(data: metrics[1])),
                          ],
                        ),
                        Divider(height: 1, color: c.borderSubtle),
                        Row(
                          children: [
                            Expanded(child: _MetricCell(data: metrics[2])),
                            Container(width: 1, height: 84, color: c.borderSubtle),
                            Expanded(child: _MetricCell(data: metrics[3])),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),

              const SizedBox(height: 16),

              // Simple 2-line Regeneration Summary
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Last regen ${dpf.kmSinceLastRegen} km ago · Avg interval ${dpf.avgRegenDistanceKm} km',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      eolysFrac <= 0.15
                          ? '$cyclePct% of typical cycle · Low Eolys level — refill pouch soon.'
                          : '$cyclePct% of typical cycle · Eolys est. ~${(dpf.eolysRemainingMl * 75).round()} km remaining.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: eolysFrac <= 0.15
                            ? c.statusFault
                            : c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // Section label
              Text(
                'SERVICE ROUTINES',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 8),

              // Clean Action List
              Container(
                decoration: BoxDecoration(
                  color: c.surfaceCard,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: Column(
                  children: [
                    _ServiceActionRow(
                      title: 'Forced Regeneration',
                      subtitle:
                          'Stationary post-injection burn-off (~3,000 rpm, ~600 °C EGT). Park outdoors.',
                      buttonLabel: dpf.regenActive ? 'Abort' : 'Run',
                      isDestructive: dpf.regenActive,
                      onPressed: () {
                        if (dpf.regenActive) {
                          ref.read(dpfStatusProvider.notifier).stopRegen();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Forced regeneration aborted.'),
                            ),
                          );
                          return;
                        }
                        _showPreconditionDialog(
                          context,
                          title: 'Forced Regeneration',
                          description:
                              'Engine speed will rise to ~3,000 rpm and exhaust temperature will exceed 600 °C. Confirm the vehicle is outdoors with handbrake engaged.',
                          preconditions: [
                            _Precondition(
                              label:
                                  'Battery ≥ 12.2 V (${voltage.toStringAsFixed(1)} V)',
                              met: battOk,
                            ),
                            _Precondition(
                              label:
                                  'Coolant ≥ 65 °C (${coolantTempC.toStringAsFixed(0)} °C)',
                              met: coolantOk,
                            ),
                            _Precondition(
                              label: stationaryOk
                                  ? 'Vehicle stationary (0 km/h)'
                                  : 'Vehicle moving (${vehicleSpeedKmh.toStringAsFixed(0)} km/h)',
                              met: stationaryOk,
                            ),
                          ],
                          confirmLabel: 'Start Regeneration',
                          onConfirm: () {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .startForcedRegen();
                          },
                        );
                      },
                    ),
                    Divider(height: 1, color: c.borderSubtle),
                    _ServiceActionRow(
                      title: 'Reset Eolys Counter',
                      subtitle:
                          'Resets additive reservoir level to 100% in ADDGO3 and Engine ECU after pouch refill.',
                      buttonLabel: 'Run',
                      onPressed: () {
                        _showPreconditionDialog(
                          context,
                          title: 'Reset Eolys Counter',
                          description:
                              'Sets reservoir counter to ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL (100%). Only run after physically refilling or replacing the Eolys pouch.',
                          preconditions: [
                            _Precondition(
                              label:
                                  'Battery ≥ 12.2 V (${voltage.toStringAsFixed(1)} V)',
                              met: battOk,
                            ),
                            const _Precondition(
                              label: 'ADDGO3 additive pump online',
                              met: true,
                            ),
                            _Precondition(
                              label: dpf.regenActive
                                  ? 'Regeneration currently active'
                                  : 'Regeneration idle',
                              met: !dpf.regenActive,
                            ),
                          ],
                          confirmLabel: 'Reset Counter',
                          onConfirm: () {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .resetEolysCounter();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Eolys additive counter reset.'),
                              ),
                            );
                          },
                        );
                      },
                    ),
                    Divider(height: 1, color: c.borderSubtle),
                    _ServiceActionRow(
                      title: 'Reset DPF Replacement',
                      subtitle:
                          'Zeros ash/soot counters and re-learns differential pressure baseline for a new or cleaned FAP.',
                      buttonLabel: 'Run',
                      onPressed: () {
                        _showPreconditionDialog(
                          context,
                          title: 'Reset DPF Replacement',
                          description:
                              'Clears soot mass, ash/cerine counters, and distance since last regeneration. Only run after installing a new or cleaned filter.',
                          preconditions: [
                            _Precondition(
                              label:
                                  'Battery ≥ 12.2 V (${voltage.toStringAsFixed(1)} V)',
                              met: battOk,
                            ),
                            _Precondition(
                              label:
                                  'Exhaust temp < 400 °C (${dpf.exhaustTempC.toStringAsFixed(0)} °C)',
                              met: dpf.exhaustTempC < 400,
                            ),
                            _Precondition(
                              label: dpf.regenActive
                                  ? 'Regeneration currently active'
                                  : 'Regeneration idle',
                              met: !dpf.regenActive,
                            ),
                          ],
                          confirmLabel: 'Reset DPF',
                          onConfirm: () {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .resetDpfReplaced();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content:
                                    Text('DPF replacement counters reset.'),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showPreconditionDialog(
    BuildContext context, {
    required String title,
    required String description,
    required List<_Precondition> preconditions,
    required String confirmLabel,
    required VoidCallback onConfirm,
  }) async {
    final allMet = preconditions.every((p) => p.met);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.workshopColors;
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  description,
                  style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                        color: c.textSecondary,
                      ),
                ),
                const SizedBox(height: 16),
                Text(
                  'PRECONDITIONS',
                  style: Theme.of(ctx).textTheme.labelSmall,
                ),
                const SizedBox(height: 8),
                for (final p in preconditions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: p.met ? c.statusOk : c.statusFault,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            p.label,
                            style: TextStyle(
                              fontSize: 13,
                              color: p.met ? c.textPrimary : c.statusFault,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: allMet ? () => Navigator.of(ctx).pop(true) : null,
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      onConfirm();
    }
  }
}

class _MetricData {
  final String label;
  final String value;
  final String detail;
  final double fraction;
  final Color barColor;

  const _MetricData({
    required this.label,
    required this.value,
    required this.detail,
    required this.fraction,
    required this.barColor,
  });
}

class _MetricCell extends StatelessWidget {
  final _MetricData data;

  const _MetricCell({required this.data});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                data.label,
                style: TextStyle(
                  fontSize: 12,
                  color: c.textSecondary,
                ),
              ),
              const Spacer(),
              Text(
                data.detail,
                style: monoStyle(fontSize: 11, color: c.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            data.value,
            style: monoStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: c.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: data.fraction,
              minHeight: 3,
              backgroundColor: c.surfaceInset,
              valueColor: AlwaysStoppedAnimation<Color>(data.barColor),
            ),
          ),
        ],
      ),
    );
  }
}

class _ServiceActionRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final String buttonLabel;
  final bool isDestructive;
  final VoidCallback onPressed;

  const _ServiceActionRow({
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    this.isDestructive = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(64, 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              side: BorderSide(color: c.borderSubtle),
              foregroundColor: isDestructive ? c.statusFault : c.textPrimary,
            ),
            onPressed: onPressed,
            child: Text(buttonLabel),
          ),
        ],
      ),
    );
  }
}

class _Precondition {
  final String label;
  final bool met;

  const _Precondition({required this.label, required this.met});
}

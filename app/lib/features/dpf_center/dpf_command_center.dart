import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

/// Dedicated PSA DPF / FAP, Eolys & AdBlue Command Center.
class DpfCommandCenterScreen extends ConsumerWidget {
  const DpfCommandCenterScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.workshopColors;
    final dpf = ref.watch(dpfStatusProvider);
    final voltageAsync = ref.watch(batteryVoltageProvider);
    final voltage = voltageAsync.valueOrNull ?? 12.6;
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final pids = ref.watch(livePidsProvider);

    final coolantPid = pids.where((p) => p.id == 'coolant_temp').firstOrNull;
    final coolantTempC = coolantPid?.value ?? 88.0;
    final speedPid = pids.where((p) => p.id == 'vehicle_speed').firstOrNull;
    final vehicleSpeedKmh = speedPid?.value ?? 0.0;

    final battOk = voltage >= 12.2;
    final coolantOk = coolantTempC >= 65.0;
    final stationaryOk = vehicleSpeedKmh <= 1.0;

    final eolysPct = dpf.eolysCapacityMl > 0
        ? (dpf.eolysRemainingMl / dpf.eolysCapacityMl).clamp(0.0, 1.0)
        : 0.0;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header Banner
          _HeaderCard(
            vehicle: vehicle,
            dpf: dpf,
            onAbortRegen: () =>
                ref.read(dpfStatusProvider.notifier).stopRegen(),
          ),

          const SizedBox(height: 16),

          // Primary Visual Radial Gauges (Soot Load %, Soot Mass g, Diff Pressure mbar, EGT °C)
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 1000
                  ? 4
                  : (constraints.maxWidth >= 600 ? 2 : 1);
              const spacing = 12.0;
              final tileWidth =
                  (constraints.maxWidth - spacing * (cols - 1)) / cols;

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  SizedBox(
                    width: tileWidth,
                    child: _RadialGaugeCard(
                      title: 'Soot Load',
                      subtitle: 'FAP Clogging Index',
                      valueText: '${dpf.sootLoadPercent.toStringAsFixed(1)}%',
                      fraction: (dpf.sootLoadPercent / 100.0).clamp(0.0, 1.0),
                      color: dpf.sootLoadPercent >= 75
                          ? colors.statusFault
                          : (dpf.sootLoadPercent >= 50
                              ? colors.statusWarn
                              : colors.statusOk),
                      rangeLabel: '0% – 100%',
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _RadialGaugeCard(
                      title: 'Soot Mass',
                      subtitle: 'Estimated Particulate',
                      valueText: '${dpf.sootMassGrams.toStringAsFixed(1)} g',
                      fraction: (dpf.sootMassGrams / 45.0).clamp(0.0, 1.0),
                      color: dpf.sootMassGrams >= 32
                          ? colors.statusFault
                          : (dpf.sootMassGrams >= 20
                              ? colors.statusWarn
                              : colors.statusOk),
                      rangeLabel: '0 – 45 g',
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _RadialGaugeCard(
                      title: 'Diff. Pressure',
                      subtitle: 'Upstream vs. Downstream',
                      valueText:
                          '${dpf.diffPressureMbar.toStringAsFixed(1)} mbar',
                      fraction: (dpf.diffPressureMbar / 200.0).clamp(0.0, 1.0),
                      color: dpf.diffPressureMbar >= 100
                          ? colors.statusFault
                          : (dpf.diffPressureMbar >= 45
                              ? colors.statusWarn
                              : colors.statusBus),
                      rangeLabel: '0 – 200 mbar',
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _RadialGaugeCard(
                      title: 'Exhaust Gas Temp',
                      subtitle: dpf.regenActive
                          ? 'Post-Injection Active'
                          : 'Upstream Catalyst',
                      valueText: '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
                      fraction: (dpf.exhaustTempC / 750.0).clamp(0.0, 1.0),
                      color: dpf.exhaustTempC >= 520
                          ? colors.statusCaution
                          : colors.accentCobalt,
                      rangeLabel: '0 – 750 °C',
                    ),
                  ),
                ],
              );
            },
          ),

          const SizedBox(height: 16),

          // Eolys Additive Tank Level + Regeneration Telemetry Row
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 820;
              final eolysCard = _EolysTankCard(
                remainingMl: dpf.eolysRemainingMl,
                capacityMl: dpf.eolysCapacityMl,
                fraction: eolysPct,
              );
              final regenCard = _RegenTelemetryCard(dpf: dpf);

              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: eolysCard),
                    const SizedBox(width: 12),
                    Expanded(flex: 6, child: regenCard),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  eolysCard,
                  const SizedBox(height: 12),
                  regenCard,
                ],
              );
            },
          ),

          const SizedBox(height: 20),

          // Safe Maintenance Quick-Actions Section
          Row(
            children: [
              Icon(Icons.build_circle_rounded,
                  size: 18, color: colors.statusCaution),
              const SizedBox(width: 8),
              Text(
                'GUIDED MAINTENANCE & SERVICE ROUTINES',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                      color: colors.textSecondary,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 960 ? 3 : 1;
              const spacing = 12.0;
              final width =
                  (constraints.maxWidth - spacing * (cols - 1)) / cols;

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  // 1. Guided Forced Regeneration
                  SizedBox(
                    width: width,
                    child: _QuickActionCard(
                      icon: Icons.local_fire_department_rounded,
                      accentColor: colors.statusCaution,
                      title: 'Guided Forced Regeneration',
                      description:
                          'Runs stationary post-injection burn-off (~3,000 rpm, ~600 °C EGT) to clear accumulated FAP soot. Park outdoors away from flammable surfaces.',
                      badges: [
                        _PreconditionBadge(
                          label: 'Battery ${voltage.toStringAsFixed(1)}V',
                          met: battOk,
                        ),
                        _PreconditionBadge(
                          label: 'Coolant ${coolantTempC.toStringAsFixed(0)}°C',
                          met: coolantOk,
                        ),
                        _PreconditionBadge(
                          label: stationaryOk ? 'Stationary 0 km/h' : 'Moving',
                          met: stationaryOk,
                        ),
                      ],
                      actionLabel: dpf.regenActive
                          ? 'Abort Regeneration Safely'
                          : 'Start Forced Regeneration',
                      isDestructive: dpf.regenActive,
                      enabled: dpf.regenActive ||
                          (battOk && coolantOk && stationaryOk),
                      onPressed: () {
                        if (dpf.regenActive) {
                          ref.read(dpfStatusProvider.notifier).stopRegen();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Forced DPF regeneration safely aborted.',
                              ),
                            ),
                          );
                        } else {
                          _confirmAndRun(
                            context,
                            title: 'Start Forced Stationary Regeneration?',
                            body:
                                'Engine speed will rise automatically to ~3,000 RPM and exhaust temperature will exceed 600 °C.\n\n'
                                'Confirm the vehicle is parked outdoors, handbrake engaged, and area behind the exhaust is clear.',
                            confirmLabel: 'Start Regeneration',
                            onConfirm: () {
                              ref
                                  .read(dpfStatusProvider.notifier)
                                  .startForcedRegen();
                            },
                          );
                        }
                      },
                    ),
                  ),

                  // 2. Reset Eolys Additive Counter
                  SizedBox(
                    width: width,
                    child: _QuickActionCard(
                      icon: Icons.water_drop_rounded,
                      accentColor: colors.statusBus,
                      title: 'Reset Eolys Additive Counter After Pouch Refill',
                      description:
                          'Resets the cerine additive reservoir counter in both ADDGO3 Additive Pump (0x6B0) and Engine ECU after refilling or replacing the Eolys pouch.',
                      badges: [
                        _PreconditionBadge(
                          label: 'Battery ${voltage.toStringAsFixed(1)}V',
                          met: battOk,
                        ),
                        _PreconditionBadge(
                          label: 'ADDGO3 Online',
                          met: true,
                        ),
                        _PreconditionBadge(
                          label: dpf.regenActive ? 'Regen Active' : 'Regen Idle',
                          met: !dpf.regenActive,
                        ),
                      ],
                      actionLabel: 'Reset Eolys Counter',
                      enabled: battOk && !dpf.regenActive,
                      onPressed: () {
                        _confirmAndRun(
                          context,
                          title: 'Reset Eolys Additive Counter?',
                          body:
                              'This resets the Eolys reservoir level to ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL (100%). '
                              'Only execute this routine after physically refilling or replacing the Eolys pouch/tank.',
                          confirmLabel: 'Reset Counter',
                          onConfirm: () {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .resetEolysCounter();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Eolys additive counter reset to 100% in ADDGO3 & Engine ECU.',
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),

                  // 3. Reset DPF After Replacement
                  SizedBox(
                    width: width,
                    child: _QuickActionCard(
                      icon: Icons.autorenew_rounded,
                      accentColor: colors.statusOk,
                      title: 'Reset DPF After Replacement',
                      description:
                          'Clears ash/cerine accumulation counters, resets soot mass to 0 g, and re-learns differential pressure sensor baseline after fitting a new or cleaned FAP.',
                      badges: [
                        _PreconditionBadge(
                          label: 'Battery ${voltage.toStringAsFixed(1)}V',
                          met: battOk,
                        ),
                        _PreconditionBadge(
                          label: 'EGT ${dpf.exhaustTempC.toStringAsFixed(0)}°C',
                          met: dpf.exhaustTempC < 400,
                        ),
                        _PreconditionBadge(
                          label: dpf.regenActive ? 'Regen Active' : 'Regen Idle',
                          met: !dpf.regenActive,
                        ),
                      ],
                      actionLabel: 'Reset DPF Replacement',
                      enabled:
                          battOk && !dpf.regenActive && dpf.exhaustTempC < 400,
                      onPressed: () {
                        _confirmAndRun(
                          context,
                          title: 'Reset DPF / FAP Replacement Counters?',
                          body:
                              'This zeros the soot mass, ash/cerine counter, and distance since last regeneration in the Engine ECU.\n\n'
                              'Only run after installing a new or professionally cleaned particle filter.',
                          confirmLabel: 'Reset DPF Counters',
                          onConfirm: () {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .resetDpfReplaced();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'DPF replacement counters reset successfully.',
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndRun(
    BuildContext context, {
    required String title,
    required String body,
    required String confirmLabel,
    required VoidCallback onConfirm,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      onConfirm();
    }
  }
}

class _HeaderCard extends StatelessWidget {
  final GarageVehicle vehicle;
  final DpfStatus dpf;
  final VoidCallback onAbortRegen;

  const _HeaderCard({
    required this.vehicle,
    required this.dpf,
    required this.onAbortRegen,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: dpf.regenActive
              ? colors.statusCaution.withValues(alpha: 0.8)
              : colors.borderSubtle,
          width: dpf.regenActive ? 1.5 : 1.0,
        ),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: (dpf.regenActive
                          ? colors.statusCaution
                          : colors.accentCobalt)
                      .withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  dpf.regenActive
                      ? Icons.local_fire_department_rounded
                      : Icons.filter_alt_rounded,
                  color: dpf.regenActive
                      ? colors.statusCaution
                      : colors.accentCobalt,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'PSA DPF / FAP & Eolys Command Center',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontSize: 18,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${vehicle.make} ${vehicle.model} · EDC16C34 + ADDGO3',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: dpf.regenActive
                      ? colors.statusCautionBg
                      : colors.statusOkBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: dpf.regenActive
                        ? colors.statusCaution
                        : colors.statusOk,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      dpf.regenActive
                          ? Icons.whatshot_rounded
                          : Icons.check_circle_outline_rounded,
                      size: 16,
                      color: dpf.regenActive
                          ? colors.statusCaution
                          : colors.statusOk,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      dpf.regenActive ? 'ACTIVE REGEN IN PROGRESS' : 'REGEN IDLE',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: dpf.regenActive
                            ? colors.statusCaution
                            : colors.statusOk,
                      ),
                    ),
                  ],
                ),
              ),
              if (dpf.regenActive) ...[
                const SizedBox(width: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.statusFault,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: onAbortRegen,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('Abort'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _RadialGaugeCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String valueText;
  final double fraction;
  final Color color;
  final String rangeLabel;

  const _RadialGaugeCard({
    required this.title,
    required this.subtitle,
    required this.valueText,
    required this.fraction,
    required this.color,
    required this.rangeLabel,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontSize: 14,
                        ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
              Text(
                rangeLabel,
                style: monoStyle(fontSize: 10.5, color: colors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 108,
            width: 156,
            child: CustomPaint(
              painter: _ArcGaugePainter(
                fraction: fraction,
                activeColor: color,
                trackColor: colors.surfaceInset,
              ),
              child: Align(
                alignment: const Alignment(0, 0.45),
                child: Text(
                  valueText,
                  style: monoStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ArcGaugePainter extends CustomPainter {
  final double fraction;
  final Color activeColor;
  final Color trackColor;

  _ArcGaugePainter({
    required this.fraction,
    required this.activeColor,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.78);
    final radius = math.min(size.width * 0.44, size.height * 0.68);
    const startAngle = math.pi * 0.85;
    const sweepTotal = math.pi * 1.30;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;

    final activePaint = Paint()
      ..color = activeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;

    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawArc(rect, startAngle, sweepTotal, false, trackPaint);
    canvas.drawArc(
      rect,
      startAngle,
      sweepTotal * fraction.clamp(0.0, 1.0),
      false,
      activePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ArcGaugePainter oldDelegate) {
    return oldDelegate.fraction != fraction ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.trackColor != trackColor;
  }
}

class _EolysTankCard extends StatelessWidget {
  final double remainingMl;
  final double capacityMl;
  final double fraction;

  const _EolysTankCard({
    required this.remainingMl,
    required this.capacityMl,
    required this.fraction,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final pct = (fraction * 100).round();
    final levelColor = fraction <= 0.15
        ? colors.statusFault
        : (fraction <= 0.30 ? colors.statusWarn : colors.statusBus);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.opacity_rounded, size: 18, color: levelColor),
              const SizedBox(width: 8),
              Text(
                'Eolys Additive Tank / Pouch',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: levelColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: levelColor.withValues(alpha: 0.55)),
                ),
                child: Text(
                  '$pct%',
                  style: monoStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: levelColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                '${remainingMl.toStringAsFixed(0)} mL',
                style: monoStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '/ ${capacityMl.toStringAsFixed(0)} mL capacity',
                style: monoStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 14,
              backgroundColor: colors.surfaceInset,
              valueColor: AlwaysStoppedAnimation<Color>(levelColor),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            fraction <= 0.15
                ? 'LOW LEVEL: Refill Eolys cerine pouch soon to prevent FAP clogging.'
                : 'ADDGO3 dosing pump healthy · Estimated ~${(remainingMl * 75).round()} km remaining.',
            style: TextStyle(
              fontSize: 12,
              color: fraction <= 0.15 ? colors.statusFault : colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _RegenTelemetryCard extends StatelessWidget {
  final DpfStatus dpf;

  const _RegenTelemetryCard({required this.dpf});

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final cycleProgress = dpf.avgRegenDistanceKm > 0
        ? (dpf.kmSinceLastRegen / dpf.avgRegenDistanceKm).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.timeline_rounded,
                  size: 18, color: colors.accentCobalt),
              const SizedBox(width: 8),
              Text(
                'Regeneration Telemetry',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _MetricTile(
                  label: 'AVG REGEN DISTANCE',
                  value: '${dpf.avgRegenDistanceKm} km',
                  subtext: 'Last 5 completed cycles',
                  color: dpf.avgRegenDistanceKm < 250
                      ? colors.statusWarn
                      : colors.statusOk,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _MetricTile(
                  label: 'SINCE LAST REGEN',
                  value: '${dpf.kmSinceLastRegen} km',
                  subtext: '${(cycleProgress * 100).round()}% of typical cycle',
                  color: colors.accentCobalt,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: cycleProgress,
              minHeight: 8,
              backgroundColor: colors.surfaceInset,
              valueColor: AlwaysStoppedAnimation<Color>(
                dpf.regenActive ? colors.statusCaution : colors.accentCobalt,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;
  final String subtext;
  final Color color;

  const _MetricTile({
    required this.label,
    required this.value,
    required this.subtext,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceInset,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: monoStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtext,
            style: TextStyle(fontSize: 11, color: colors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _PreconditionBadge {
  final String label;
  final bool met;

  const _PreconditionBadge({required this.label, required this.met});
}

class _QuickActionCard extends StatelessWidget {
  final IconData icon;
  final Color accentColor;
  final String title;
  final String description;
  final List<_PreconditionBadge> badges;
  final String actionLabel;
  final bool enabled;
  final bool isDestructive;
  final VoidCallback onPressed;

  const _QuickActionCard({
    required this.icon,
    required this.accentColor,
    required this.title,
    required this.description,
    required this.badges,
    required this.actionLabel,
    required this.enabled,
    this.isDestructive = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 20, color: accentColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontSize: 14,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            description,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final b in badges)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: b.met ? colors.statusOkBg : colors.statusFaultBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: (b.met ? colors.statusOk : colors.statusFault)
                          .withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        b.met
                            ? Icons.check_circle_rounded
                            : Icons.error_outline_rounded,
                        size: 13,
                        color: b.met ? colors.statusOk : colors.statusFault,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        b.label,
                        style: monoStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: b.met ? colors.statusOk : colors.statusFault,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor:
                    isDestructive ? colors.statusFault : accentColor,
                foregroundColor: Colors.white,
              ),
              onPressed: enabled ? onPressed : null,
              child: Text(actionLabel),
            ),
          ),
        ],
      ),
    );
  }
}

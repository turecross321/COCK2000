import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/diagnostic_models.dart';
import '../../theme/workshop_theme.dart';

/// Interactive PSA Vehicle Bus Topology view backed by [BusTopologyPainter].
///
/// Renders the central OBD-II / VCI connector branching into:
/// - HS-CAN (500k, Pins 6/14)
/// - LS-CAN (125k, Pins 3/8)
/// - K-Line Mux (ISO 9141 / KWP2000)
/// - VAN via BSI Gateway
///
/// Each [EcuNode] displays live scan status with pulsing cyan feedback while
/// scanning, emerald OK, red/amber DTC badges, and muted styling when absent.
class BusTopologyView extends StatefulWidget {
  final List<EcuNode> ecus;
  final String? selectedEcuId;
  final bool isScanning;
  final AdapterCapabilities? adapterCapabilities;
  final ValueChanged<EcuNode> onSelectEcu;

  const BusTopologyView({
    super.key,
    required this.ecus,
    required this.onSelectEcu,
    this.selectedEcuId,
    this.isScanning = false,
    this.adapterCapabilities,
  });

  @override
  State<BusTopologyView> createState() => _BusTopologyViewState();
}

class _BusTopologyViewState extends State<BusTopologyView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  List<_BusBranchData> _buildBranches() {
    final hs = widget.ecus
        .where((e) => e.bus == EcuBus.hsCan || e.bus == EcuBus.doip)
        .toList();
    final ls = widget.ecus.where((e) => e.bus == EcuBus.lsCan).toList();
    final kline = widget.ecus.where((e) => e.bus == EcuBus.kLine).toList();
    final van = widget.ecus.where((e) => e.bus == EcuBus.vanViaBsi).toList();

    final caps = widget.adapterCapabilities;

    return [
      _BusBranchData(
        bus: EcuBus.hsCan,
        title: 'HS-CAN',
        subtitle: '500 kbps · Pins 6 / 14',
        accentColor: const Color(0xFF06B6D4),
        ecus: hs,
        warningBadge: (caps != null && !caps.supportsHsCan)
            ? 'Unsupported'
            : null,
      ),
      _BusBranchData(
        bus: EcuBus.lsCan,
        title: 'LS-CAN',
        subtitle: '125 kbps · Pins 3 / 8',
        accentColor: const Color(0xFF3B82F6),
        ecus: ls,
        warningBadge: (caps != null && !caps.supportsLsCanPins3And8)
            ? 'Pins 3/8 Cable'
            : null,
      ),
      _BusBranchData(
        bus: EcuBus.kLine,
        title: 'K-Line Mux',
        subtitle: '10.4k · Pin 7 / Mux',
        accentColor: const Color(0xFF10B981),
        ecus: kline,
        warningBadge: (caps != null && !caps.supportsKlineMux)
            ? 'Pin 7 Only'
            : null,
      ),
      _BusBranchData(
        bus: EcuBus.vanViaBsi,
        title: 'VAN via BSI',
        subtitle: '62.5k · BSI Gateway',
        accentColor: const Color(0xFFA855F7),
        ecus: van,
        isGatewayRouted: true,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final branches = _buildBranches();
    final anyScanning = widget.isScanning ||
        widget.ecus.any((e) => e.status == EcuScanStatus.scanning);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 760;
        final canvasWidth = math.max(constraints.maxWidth, isCompact ? 680.0 : 960.0);

        return Container(
          decoration: BoxDecoration(
            color: wc.surfaceInset,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: wc.borderSubtle),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: SizedBox(
                  width: canvasWidth - 40,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Central OBD-II / VCI Node + Branch Wiring Painter
                      Center(
                        child: _ObdDlcNode(
                          isScanning: anyScanning,
                          ecuCount: widget.ecus.length,
                          presentCount: widget.ecus
                              .where((e) => e.status == EcuScanStatus.present)
                              .length,
                          pulse: _pulseController,
                        ),
                      ),
                      SizedBox(
                        height: 76,
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, _) {
                              return CustomPaint(
                                painter: BusTopologyPainter(
                                  branches: branches,
                                  isDark: isDark,
                                  pulsePhase: anyScanning
                                      ? _pulseController.value
                                      : -1.0,
                                ),
                                size: Size.infinite,
                              );
                            },
                          ),
                        ),
                      ),
                      // 4 Bus Columns
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (int i = 0; i < branches.length; i++) ...[
                            if (i > 0) const SizedBox(width: 12),
                            Expanded(
                              child: _BusBranchColumn(
                                branch: branches[i],
                                selectedEcuId: widget.selectedEcuId,
                                pulse: _pulseController,
                                onSelectEcu: widget.onSelectEcu,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 16),
                      _TopologyLegend(isDark: isDark),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BusBranchData {
  final EcuBus bus;
  final String title;
  final String subtitle;
  final Color accentColor;
  final List<EcuNode> ecus;
  final String? warningBadge;
  final bool isGatewayRouted;

  const _BusBranchData({
    required this.bus,
    required this.title,
    required this.subtitle,
    required this.accentColor,
    required this.ecus,
    this.warningBadge,
    this.isGatewayRouted = false,
  });

  bool get hasScanning =>
      ecus.any((e) => e.status == EcuScanStatus.scanning);

  bool get hasFaults => ecus.any((e) => e.dtcCount > 0);

  bool get hasPresent =>
      ecus.any((e) => e.status == EcuScanStatus.present);
}

/// Crisp schematic [CustomPainter] rendering orthogonal PSA bus wiring from
/// the central OBD-II / VCI node to each bus branch, including BSI gateway
/// routing for VAN and animated signal pulses during active scans.
class BusTopologyPainter extends CustomPainter {
  final List<_BusBranchData> branches;
  final bool isDark;
  final double pulsePhase; // 0..1 when scanning, < 0 when idle

  BusTopologyPainter({
    required this.branches,
    required this.isDark,
    required this.pulsePhase,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (branches.isEmpty) return;

    final centerX = size.width / 2;
    final spineY = size.height * 0.44;
    final count = branches.length;
    const gap = 12.0;
    final colWidth = (size.width - gap * (count - 1)) / count;

    // Subtle schematic grid dots in background
    final gridPaint = Paint()
      ..color = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.05)
      ..strokeWidth = 1;
    for (double x = 12; x < size.width; x += 24) {
      for (double y = 8; y < size.height; y += 24) {
        canvas.drawCircle(Offset(x, y), 0.9, gridPaint);
      }
    }

    // Main trunk from OBD-II DLC down to horizontal spine
    final trunkColor = isDark ? const Color(0xFF334155) : const Color(0xFF94A3B8);
    final trunkPaint = Paint()
      ..color = trunkColor
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(Offset(centerX, 0), Offset(centerX, spineY), trunkPaint);

    // Draw each branch from spine to column header
    final leftMostX = colWidth / 2;
    final rightMostX = (count - 1) * (colWidth + gap) + colWidth / 2;

    // Horizontal distribution bus spine
    canvas.drawLine(
      Offset(leftMostX, spineY),
      Offset(rightMostX, spineY),
      trunkPaint,
    );

    // Junction hub circle
    canvas.drawCircle(
      Offset(centerX, spineY),
      4.5,
      Paint()..color = isDark ? const Color(0xFF06B6D4) : const Color(0xFF1D4ED8),
    );

    for (int i = 0; i < count; i++) {
      final branch = branches[i];
      final targetX = i * (colWidth + gap) + colWidth / 2;

      final Color lineColor;
      if (branch.hasFaults) {
        lineColor = const Color(0xFFEF4444);
      } else if (branch.hasScanning) {
        lineColor = const Color(0xFF06B6D4);
      } else if (branch.hasPresent) {
        lineColor = branch.accentColor;
      } else {
        lineColor = trunkColor;
      }

      final branchPaint = Paint()
        ..color = lineColor.withValues(alpha: branch.hasPresent || branch.hasScanning ? 0.9 : 0.45)
        ..strokeWidth = branch.hasScanning ? 2.6 : 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;

      if (branch.isGatewayRouted) {
        // Dashed line indicating gateway-routed VAN bus via BSI
        _drawDashedLine(
          canvas,
          Offset(targetX, spineY),
          Offset(targetX, size.height),
          branchPaint,
        );
      } else {
        canvas.drawLine(
          Offset(targetX, spineY),
          Offset(targetX, size.height),
          branchPaint,
        );
      }

      // Highlight horizontal segment from centerX to targetX when active
      if (branch.hasScanning || branch.hasFaults) {
        final activeSegPaint = Paint()
          ..color = lineColor.withValues(alpha: 0.7)
          ..strokeWidth = 2.4
          ..style = PaintingStyle.stroke;
        canvas.drawLine(
          Offset(centerX, spineY),
          Offset(targetX, spineY),
          activeSegPaint,
        );
      }

      // Terminal connector dot
      canvas.drawCircle(
        Offset(targetX, size.height - 2),
        3.5,
        Paint()..color = lineColor,
      );

      // Animated data packet pulse along branch during scan
      if (pulsePhase >= 0 && (branch.hasScanning || branch.ecus.isNotEmpty)) {
        final t = (pulsePhase + i * 0.17) % 1.0;
        final pos = _sampleBranchPath(
          Offset(centerX, 0),
          Offset(centerX, spineY),
          Offset(targetX, spineY),
          Offset(targetX, size.height),
          t,
        );
        canvas.drawCircle(
          pos,
          6.0,
          Paint()..color = lineColor.withValues(alpha: 0.25),
        );
        canvas.drawCircle(
          pos,
          3.0,
          Paint()..color = lineColor,
        );
      }
    }
  }

  Offset _sampleBranchPath(
    Offset p0,
    Offset p1,
    Offset p2,
    Offset p3,
    double t,
  ) {
    final l1 = (p1 - p0).distance;
    final l2 = (p2 - p1).distance;
    final l3 = (p3 - p2).distance;
    final total = l1 + l2 + l3;
    if (total <= 0) return p0;
    final d = t * total;
    if (d <= l1) {
      return Offset.lerp(p0, p1, l1 == 0 ? 0 : d / l1)!;
    } else if (d <= l1 + l2) {
      return Offset.lerp(p1, p2, l2 == 0 ? 0 : (d - l1) / l2)!;
    } else {
      return Offset.lerp(p2, p3, l3 == 0 ? 0 : (d - l1 - l2) / l3)!;
    }
  }

  void _drawDashedLine(Canvas canvas, Offset start, Offset end, Paint paint) {
    const dashLen = 6.0;
    const gapLen = 4.0;
    final delta = end - start;
    final dist = delta.distance;
    if (dist <= 0) return;
    final dir = delta / dist;
    double drawn = 0;
    while (drawn < dist) {
      final segEnd = math.min(drawn + dashLen, dist);
      canvas.drawLine(start + dir * drawn, start + dir * segEnd, paint);
      drawn += dashLen + gapLen;
    }
  }

  @override
  bool shouldRepaint(covariant BusTopologyPainter oldDelegate) {
    return oldDelegate.pulsePhase != pulsePhase ||
        oldDelegate.isDark != isDark ||
        oldDelegate.branches != branches;
  }
}

class _ObdDlcNode extends StatelessWidget {
  final bool isScanning;
  final int ecuCount;
  final int presentCount;
  final Animation<double> pulse;

  const _ObdDlcNode({
    required this.isScanning,
    required this.ecuCount,
    required this.presentCount,
    required this.pulse,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderColor = isScanning
        ? const Color(0xFF06B6D4)
        : (isDark ? const Color(0xFF334155) : const Color(0xFF94A3B8));

    return AnimatedBuilder(
      animation: pulse,
      builder: (context, child) {
        final glowAlpha = isScanning
            ? (0.15 + 0.25 * math.sin(pulse.value * math.pi * 2).abs())
            : 0.0;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF131922) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor, width: isScanning ? 1.8 : 1.2),
            boxShadow: isScanning
                ? [
                    BoxShadow(
                      color: const Color(0xFF06B6D4).withValues(alpha: glowAlpha),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: child,
        );
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: const Color(0xFF06B6D4).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isScanning ? Icons.radar : Icons.settings_input_hdmi,
              size: 18,
              color: const Color(0xFF06B6D4),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'OBD-II DLC (J1962 16-Pin) · VCI Gateway',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(height: 2),
              Text(
                isScanning
                    ? 'Probing PSA vehicle buses...'
                    : '$presentCount / $ecuCount ECUs responding across 4 bus domains',
                style: monoStyle(
                  fontSize: 12,
                  color: context.workshopColors.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BusBranchColumn extends StatelessWidget {
  final _BusBranchData branch;
  final String? selectedEcuId;
  final Animation<double> pulse;
  final ValueChanged<EcuNode> onSelectEcu;

  const _BusBranchColumn({
    required this.branch,
    required this.selectedEcuId,
    required this.pulse,
    required this.onSelectEcu,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF131922) : Colors.white;
    final border = isDark ? const Color(0xFF232D3B) : const Color(0xFFCBD5E1);

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cardBg.withValues(alpha: isDark ? 0.55 : 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: branch.hasScanning
              ? const Color(0xFF06B6D4)
              : border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Bus header
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: branch.accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  branch.title,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (branch.warningBadge != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    branch.warningBadge!,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFF59E0B),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            branch.subtitle,
            style: monoStyle(
              fontSize: 11,
              color: context.workshopColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          if (branch.ecus.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border.withValues(alpha: 0.6)),
              ),
              child: Text(
                'No ECUs mapped on this bus',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: isDark
                          ? const Color(0xFF64748B)
                          : const Color(0xFF94A3B8),
                    ),
              ),
            )
          else
            for (final ecu in branch.ecus) ...[
              _TopologyEcuCard(
                ecu: ecu,
                isSelected: ecu.id == selectedEcuId,
                pulse: pulse,
                onTap: () => onSelectEcu(ecu),
              ),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class _TopologyEcuCard extends StatelessWidget {
  final EcuNode ecu;
  final bool isSelected;
  final Animation<double> pulse;
  final VoidCallback onTap;

  const _TopologyEcuCard({
    required this.ecu,
    required this.isSelected,
    required this.pulse,
    required this.onTap,
  });

  bool get _isGateway =>
      ecu.id.toUpperCase().contains('BSI') ||
      ecu.name.toUpperCase().contains('BSI');

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasActiveOrConfirmed =
        ecu.dtcs.any((d) => d.active || d.confirmed);
    final isAbsent = ecu.status == EcuScanStatus.absent;
    final isScanning = ecu.status == EcuScanStatus.scanning;
    final isInteractive = ecu.status == EcuScanStatus.present ||
        ecu.status == EcuScanStatus.error;

    final Color statusColor;
    final String statusLabel;
    final IconData statusIcon;

    switch (ecu.status) {
      case EcuScanStatus.pending:
        statusColor = const Color(0xFF64748B);
        statusLabel = 'PENDING';
        statusIcon = Icons.schedule;
        break;
      case EcuScanStatus.scanning:
        statusColor = const Color(0xFF06B6D4);
        statusLabel = 'SCANNING';
        statusIcon = Icons.sync;
        break;
      case EcuScanStatus.present:
        if (ecu.dtcCount > 0) {
          statusColor = hasActiveOrConfirmed
              ? const Color(0xFFEF4444)
              : const Color(0xFFF59E0B);
          statusLabel = '${ecu.dtcCount} DTC${ecu.dtcCount == 1 ? '' : 's'}';
          statusIcon = hasActiveOrConfirmed
              ? Icons.error_outline
              : Icons.warning_amber_rounded;
        } else {
          statusColor = const Color(0xFF22C55E);
          statusLabel = 'OK';
          statusIcon = Icons.check_circle_outline;
        }
        break;
      case EcuScanStatus.absent:
        statusColor = const Color(0xFF64748B);
        statusLabel = 'ABSENT';
        statusIcon = Icons.remove_circle_outline;
        break;
      case EcuScanStatus.error:
        statusColor = const Color(0xFFEF4444);
        statusLabel = 'COMM ERR';
        statusIcon = Icons.link_off;
        break;
    }

    final txHex = '0x${ecu.txId.toRadixString(16).toUpperCase()}';
    final rxHex = '0x${ecu.rxId.toRadixString(16).toUpperCase()}';

    Widget cardBody = AnimatedOpacity(
      duration: const Duration(milliseconds: 220),
      opacity: isAbsent ? 0.52 : 1.0,
      child: Material(
        color: isDark ? const Color(0xFF131922) : Colors.white,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: isInteractive ? onTap : null,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected
                    ? const Color(0xFF3B82F6)
                    : (isScanning || ecu.dtcCount > 0
                        ? statusColor.withValues(alpha: 0.75)
                        : (isDark
                            ? const Color(0xFF232D3B)
                            : const Color(0xFFCBD5E1))),
                width: isSelected || isScanning ? 1.6 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(statusIcon, size: 15, color: statusColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        ecu.name,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_isGateway) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF3B82F6).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'GW',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF3B82F6),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  ecu.family,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                      ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$txHex/$rxHex',
                        style: monoStyle(
                          fontSize: 11,
                          color: context.workshopColors.textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        statusLabel,
                        style: monoStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (isScanning) {
      return AnimatedBuilder(
        animation: pulse,
        builder: (context, child) {
          final alpha = 0.15 + 0.3 * math.sin(pulse.value * math.pi * 2).abs();
          return Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF06B6D4).withValues(alpha: alpha),
                  blurRadius: 10,
                  spreadRadius: 0.5,
                ),
              ],
            ),
            child: child,
          );
        },
        child: cardBody,
      );
    }

    return cardBody;
  }
}

class _TopologyLegend extends StatelessWidget {
  final bool isDark;

  const _TopologyLegend({required this.isDark});

  @override
  Widget build(BuildContext context) {
    Widget dot(Color color, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11.5),
          ),
        ],
      );
    }

    return Wrap(
      spacing: 16,
      runSpacing: 8,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: [
            dot(const Color(0xFF64748B), 'Pending / Absent'),
            dot(const Color(0xFF06B6D4), 'Scanning'),
            dot(const Color(0xFF22C55E), 'OK (0 DTCs)'),
            dot(const Color(0xFFF59E0B), 'Pending Faults'),
            dot(const Color(0xFFEF4444), 'Active Faults'),
          ],
        ),
        Text(
          'Tap any responding ECU node to open ECU Deep-Dive',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 11.5,
                fontStyle: FontStyle.italic,
              ),
        ),
      ],
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/diagnostic_models.dart';
import '../../theme/workshop_theme.dart';

/// Minimal, monochrome PSA vehicle bus topology view backed by
/// [BusTopologyPainter].
class BusTopologyView extends StatelessWidget {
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

  List<BusBranchData> _buildBranches() {
    final hs = ecus
        .where((e) => e.bus == EcuBus.hsCan || e.bus == EcuBus.doip)
        .toList();
    final ls = ecus.where((e) => e.bus == EcuBus.lsCan).toList();
    final kline = ecus.where((e) => e.bus == EcuBus.kLine).toList();
    final van = ecus.where((e) => e.bus == EcuBus.vanViaBsi).toList();

    final caps = adapterCapabilities;

    return [
      BusBranchData(
        title: 'HS-CAN',
        subtitle: '500 kbps · Pins 6/14',
        ecus: hs,
        note: (caps != null && !caps.supportsHsCan) ? 'Unsupported' : null,
      ),
      BusBranchData(
        title: 'LS-CAN',
        subtitle: '125 kbps · Pins 3/8',
        ecus: ls,
        note: (caps != null && !caps.supportsLsCanPins3And8)
            ? 'Pins 3/8 cable required'
            : null,
      ),
      BusBranchData(
        title: 'K-Line',
        subtitle: '10.4 kbps · Pin 7 / Mux',
        ecus: kline,
        note: (caps != null && !caps.supportsKlineMux) ? 'Pin 7 only' : null,
      ),
      BusBranchData(
        title: 'VAN',
        subtitle: '62.5 kbps · via BSI',
        ecus: van,
        isGatewayRouted: true,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final branches = _buildBranches();
    final presentCount =
        ecus.where((e) => e.status == EcuScanStatus.present).length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final canvasWidth = math.max(constraints.maxWidth, 820.0);

        return Container(
          decoration: BoxDecoration(
            color: wc.surfaceInset,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: wc.borderSubtle),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: SizedBox(
                  width: canvasWidth - 48,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Minimal OBD-II DLC root node
                      Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: wc.surfaceCard,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: wc.borderSubtle),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: isScanning
                                      ? wc.accentCobalt
                                      : wc.statusOk,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'OBD-II DLC',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                isScanning
                                    ? 'Scanning buses…'
                                    : '$presentCount / ${ecus.length} responding',
                                style: monoStyle(
                                  fontSize: 12,
                                  color: wc.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Monochrome orthogonal bus wiring
                      SizedBox(
                        height: 52,
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: BusTopologyPainter(
                              branches: branches,
                              lineColor: wc.borderActive,
                              mutedLineColor: wc.borderSubtle,
                            ),
                            size: Size.infinite,
                          ),
                        ),
                      ),
                      // 4 Bus Columns
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (int i = 0; i < branches.length; i++) ...[
                            if (i > 0) const SizedBox(width: 16),
                            Expanded(
                              child: _BusBranchColumn(
                                branch: branches[i],
                                selectedEcuId: selectedEcuId,
                                onSelectEcu: onSelectEcu,
                              ),
                            ),
                          ],
                        ],
                      ),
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

class BusBranchData {
  final String title;
  final String subtitle;
  final List<EcuNode> ecus;
  final String? note;
  final bool isGatewayRouted;

  const BusBranchData({
    required this.title,
    required this.subtitle,
    required this.ecus,
    this.note,
    this.isGatewayRouted = false,
  });

  bool get hasPresent => ecus.any((e) => e.status == EcuScanStatus.present);
}

/// Minimal monochrome [CustomPainter] for orthogonal bus distribution lines.
class BusTopologyPainter extends CustomPainter {
  final List<BusBranchData> branches;
  final Color lineColor;
  final Color mutedLineColor;

  BusTopologyPainter({
    required this.branches,
    required this.lineColor,
    required this.mutedLineColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (branches.isEmpty) return;

    final centerX = size.width / 2;
    final spineY = size.height * 0.48;
    final count = branches.length;
    const gap = 16.0;
    final colWidth = (size.width - gap * (count - 1)) / count;

    final trunkPaint = Paint()
      ..color = lineColor
      ..strokeWidth = 1.25
      ..style = PaintingStyle.stroke;

    // Trunk from OBD-II node down to spine
    canvas.drawLine(Offset(centerX, 0), Offset(centerX, spineY), trunkPaint);

    final leftMostX = colWidth / 2;
    final rightMostX = (count - 1) * (colWidth + gap) + colWidth / 2;

    // Horizontal distribution spine
    canvas.drawLine(
      Offset(leftMostX, spineY),
      Offset(rightMostX, spineY),
      trunkPaint,
    );

    // Center hub dot
    canvas.drawCircle(
      Offset(centerX, spineY),
      2.5,
      Paint()..color = lineColor,
    );

    for (int i = 0; i < count; i++) {
      final branch = branches[i];
      final targetX = i * (colWidth + gap) + colWidth / 2;
      final branchColor = branch.hasPresent ? lineColor : mutedLineColor;

      final branchPaint = Paint()
        ..color = branchColor
        ..strokeWidth = 1.25
        ..style = PaintingStyle.stroke;

      if (branch.isGatewayRouted) {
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

      canvas.drawCircle(
        Offset(targetX, size.height - 1.5),
        2.5,
        Paint()..color = branchColor,
      );
    }
  }

  void _drawDashedLine(Canvas canvas, Offset start, Offset end, Paint paint) {
    const dashLen = 4.0;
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
    return oldDelegate.branches != branches ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.mutedLineColor != mutedLineColor;
  }
}

class _BusBranchColumn extends StatelessWidget {
  final BusBranchData branch;
  final String? selectedEcuId;
  final ValueChanged<EcuNode> onSelectEcu;

  const _BusBranchColumn({
    required this.branch,
    required this.selectedEcuId,
    required this.onSelectEcu,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;

    return Container(
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: wc.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  branch.title,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  branch.note != null
                      ? '${branch.subtitle} · ${branch.note}'
                      : branch.subtitle,
                  style: monoStyle(
                    fontSize: 11,
                    color: wc.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: wc.borderSubtle),
          if (branch.ecus.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
              child: Text(
                'No ECUs on this bus',
                style: TextStyle(fontSize: 12, color: wc.textSecondary),
              ),
            )
          else
            for (int i = 0; i < branch.ecus.length; i++) ...[
              if (i > 0) Divider(height: 1, color: wc.borderSubtle),
              _TopologyEcuNode(
                ecu: branch.ecus[i],
                isSelected: branch.ecus[i].id == selectedEcuId,
                onTap: () => onSelectEcu(branch.ecus[i]),
              ),
            ],
        ],
      ),
    );
  }
}

class _TopologyEcuNode extends StatelessWidget {
  final EcuNode ecu;
  final bool isSelected;
  final VoidCallback onTap;

  const _TopologyEcuNode({
    required this.ecu,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final hasActiveOrConfirmed = ecu.dtcs.any((d) => d.active || d.confirmed);
    final isAbsent = ecu.status == EcuScanStatus.absent;
    final isInteractive =
        ecu.status == EcuScanStatus.present || ecu.status == EcuScanStatus.error;

    final Color dotColor;
    final String statusText;
    final Color statusTextColor;

    switch (ecu.status) {
      case EcuScanStatus.pending:
        dotColor = wc.statusMuted;
        statusText = 'Pending';
        statusTextColor = wc.textSecondary;
        break;
      case EcuScanStatus.scanning:
        dotColor = wc.accentCobalt;
        statusText = 'Scanning…';
        statusTextColor = wc.textSecondary;
        break;
      case EcuScanStatus.present:
        if (ecu.dtcCount > 0) {
          dotColor = hasActiveOrConfirmed ? wc.statusFault : wc.statusWarn;
          statusText = '${ecu.dtcCount} ${ecu.dtcCount == 1 ? 'fault' : 'faults'}';
          statusTextColor = dotColor;
        } else {
          dotColor = wc.statusOk;
          statusText = 'OK';
          statusTextColor = wc.textSecondary;
        }
        break;
      case EcuScanStatus.absent:
        dotColor = wc.statusMuted;
        statusText = 'Absent';
        statusTextColor = wc.textSecondary;
        break;
      case EcuScanStatus.error:
        dotColor = wc.statusFault;
        statusText = 'Error';
        statusTextColor = wc.statusFault;
        break;
    }

    final txHex = ecu.txId.toRadixString(16).toUpperCase();
    final rxHex = ecu.rxId.toRadixString(16).toUpperCase();

    return Opacity(
      opacity: isAbsent ? 0.5 : 1.0,
      child: InkWell(
        onTap: isInteractive ? onTap : null,
        child: Container(
          color: isSelected
              ? wc.accentCobalt.withValues(alpha: 0.08)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ecu.name,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: wc.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$txHex/$rxHex',
                      style: monoStyle(
                        fontSize: 11,
                        color: wc.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                statusText,
                style: monoStyle(
                  fontSize: 11.5,
                  fontWeight: ecu.dtcCount > 0 ? FontWeight.w600 : FontWeight.w500,
                  color: statusTextColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

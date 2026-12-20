import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

/// Power-User Bus Monitor bottom drawer / modal sheet with 3 specialized tabs:
/// 1. CAN / K-Line Sniffer
/// 2. Raw UDS / KWP Console
/// 3. Adapter Log (AT / STPX / SUPER.PC / ACTIA)
class BusMonitorDrawer extends ConsumerWidget {
  final VoidCallback? onClose;

  const BusMonitorDrawer({super.key, this.onClose});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _BusMonitorDrawerBody(onClose: onClose);
  }
}

class _BusMonitorDrawerBody extends ConsumerStatefulWidget {
  final VoidCallback? onClose;

  const _BusMonitorDrawerBody({this.onClose});

  @override
  ConsumerState<_BusMonitorDrawerBody> createState() =>
      _BusMonitorDrawerBodyState();
}

class _BusMonitorDrawerBodyState extends ConsumerState<_BusMonitorDrawerBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Sniffer state
  bool _snifferPaused = false;
  List<BusLogFrame> _pausedSnapshot = const [];
  String _dirFilter = 'ALL'; // ALL, TX, RX
  String _layerFilter = 'ALL'; // ALL, CAN, KLINE, UDS, KWP, AT, ACTIA

  // Console state
  final TextEditingController _hexController =
      TextEditingController(text: '22 F1 90');
  String _selectedTargetId = 'BSI2004';
  bool _sending = false;

  static const List<({String label, String hex, String hint})> _presetCommands =
      [
    (label: 'Read VIN (UDS)', hex: '22 F1 90', hint: 'ReadDataByIdentifier VIN'),
    (label: 'ECU ID (KWP)', hex: '21 80', hint: 'KWP2000 ReadEcuIdentification'),
    (label: 'Read DTCs', hex: '19 02 FF', hint: 'UDS ReportDTCByStatusMask'),
    (label: 'Extended Sess.', hex: '10 03', hint: 'DiagnosticSessionControl'),
    (label: 'TesterPresent', hex: '3E 00', hint: 'Keepalive Heartbeat'),
    (label: 'Clear DTCs', hex: '14 FF FF', hint: 'ClearDiagnosticInformation'),
  ];

  static const List<({String id, String label, String txHex})> _fallbackTargets =
      [
    (id: 'BSI2004', label: 'BSI2004', txHex: '0x752'),
    (id: 'EDC16C34', label: 'Engine (OBD)', txHex: '0x7E0'),
    (id: 'RD4_AUDIO', label: 'RD4 Audio', txHex: '0x760'),
    (id: 'ESP_MK60', label: 'ESP / ABS', txHex: '0x6AD'),
    (id: 'ADDGO_FAP', label: 'ADDGO3 FAP', txHex: '0x6B0'),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _hexController.dispose();
    super.dispose();
  }

  void _closeDrawer() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      ref.read(busMonitorOpenProvider.notifier).state = false;
    }
  }

  Future<void> _sendConsoleHex() async {
    final raw = _hexController.text.trim();
    if (raw.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await ref.read(busLogsProvider.notifier).sendRawUds(_selectedTargetId, raw);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final liveLogs = ref.watch(busLogsProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final ecus = ref.watch(ecuNodesProvider);

    final snifferLogs = _snifferPaused ? _pausedSnapshot : liveLogs;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        border: Border(
          top: BorderSide(color: colors.borderActive, width: 1.5),
        ),
      ),
      child: Column(
        children: [
          // Drawer Header + TabBar
          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              border: Border(bottom: BorderSide(color: colors.borderSubtle)),
            ),
            child: Row(
              children: [
                Icon(Icons.terminal_rounded, size: 17, color: colors.statusBus),
                const SizedBox(width: 8),
                Text(
                  'BUS MONITOR',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: TabBar(
                    controller: _tabController,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    dividerColor: Colors.transparent,
                    indicatorSize: TabBarIndicatorSize.tab,
                    labelStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    tabs: [
                      Tab(text: 'CAN / K-Line Sniffer (${liveLogs.length})'),
                      const Tab(text: 'Raw UDS / KWP Console'),
                      const Tab(text: 'Adapter Log'),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close Bus Monitor',
                  icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 22),
                  onPressed: _closeDrawer,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),

          // Tab Views
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildSnifferTab(context, colors, snifferLogs, liveLogs),
                _buildConsoleTab(context, colors, ecus, liveLogs),
                _buildAdapterLogTab(context, colors, adapter, liveLogs),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 1: CAN / K-Line Sniffer
  // ---------------------------------------------------------------------------
  Widget _buildSnifferTab(
    BuildContext context,
    WorkshopColors colors,
    List<BusLogFrame> sourceLogs,
    List<BusLogFrame> liveLogs,
  ) {
    final filtered = sourceLogs.where((f) {
      if (_dirFilter != 'ALL' && f.direction != _dirFilter) return false;
      if (_layerFilter != 'ALL' && f.layer != _layerFilter) return false;
      return true;
    }).toList(growable: false);

    return Column(
      children: [
        // Filter toolbar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: colors.surfaceCard,
            border: Border(bottom: BorderSide(color: colors.borderSubtle)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final dir in const ['ALL', 'TX', 'RX']) ...[
                  ChoiceChip(
                    label: Text(dir == 'ALL' ? 'All Dir' : dir),
                    selected: _dirFilter == dir,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _dirFilter = dir),
                  ),
                  const SizedBox(width: 6),
                ],
                Container(
                  height: 18,
                  width: 1,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: colors.borderSubtle,
                ),
                for (final layer in const [
                  'ALL',
                  'CAN',
                  'KLINE',
                  'UDS',
                  'KWP',
                  'AT',
                  'ACTIA',
                ]) ...[
                  ChoiceChip(
                    label: Text(layer == 'ALL' ? 'All Layers' : layer),
                    selected: _layerFilter == layer,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _layerFilter = layer),
                  ),
                  const SizedBox(width: 6),
                ],
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(40, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () {
                    setState(() {
                      if (!_snifferPaused) {
                        _pausedSnapshot = List<BusLogFrame>.from(liveLogs);
                      }
                      _snifferPaused = !_snifferPaused;
                    });
                  },
                  icon: Icon(
                    _snifferPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    size: 16,
                  ),
                  label: Text(_snifferPaused ? 'Resume' : 'Pause'),
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(40, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () {
                    ref.read(busLogsProvider.notifier).clear();
                    setState(() => _pausedSnapshot = const []);
                  },
                  icon: const Icon(Icons.delete_sweep_rounded, size: 16),
                  label: const Text('Clear'),
                ),
              ],
            ),
          ),
        ),

        // Column headers
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          color: colors.surfaceInset,
          child: Row(
            children: [
              SizedBox(
                width: 92,
                child: Text('TIME', style: _headerStyle(colors)),
              ),
              SizedBox(
                width: 48,
                child: Text('DIR', style: _headerStyle(colors)),
              ),
              SizedBox(
                width: 58,
                child: Text('LAYER', style: _headerStyle(colors)),
              ),
              SizedBox(
                width: 82,
                child: Text('CHANNEL', style: _headerStyle(colors)),
              ),
              Expanded(
                flex: 3,
                child: Text('HEX PAYLOAD', style: _headerStyle(colors)),
              ),
              Expanded(
                flex: 4,
                child: Text('DECODED NOTE', style: _headerStyle(colors)),
              ),
            ],
          ),
        ),

        // Scrolling monospace frame table (newest first for immediate visibility)
        Expanded(
          child: Container(
            color: colors.surfaceInset,
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      'No bus frames captured yet.',
                      style: monoStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemExtent: 28,
                    itemBuilder: (context, idx) {
                      final frame = filtered[filtered.length - 1 - idx];
                      final isTx = frame.direction == 'TX';
                      final dirColor =
                          isTx ? colors.accentCobalt : colors.statusBus;
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: idx.isEven
                              ? Colors.transparent
                              : colors.surfaceCard.withValues(alpha: 0.35),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 92,
                              child: Text(
                                _formatTime(frame.timestamp),
                                style: monoStyle(
                                  fontSize: 11,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 48,
                              child: Text(
                                isTx ? 'TX →' : '← RX',
                                style: monoStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: dirColor,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 58,
                              child: Text(
                                frame.layer,
                                style: monoStyle(
                                  fontSize: 11,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 82,
                              child: Text(
                                frame.channel,
                                overflow: TextOverflow.ellipsis,
                                style: monoStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                frame.payloadHex,
                                overflow: TextOverflow.ellipsis,
                                style: monoStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 4,
                              child: Text(
                                frame.decodedNote ?? '',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 2: Raw UDS / KWP Console
  // ---------------------------------------------------------------------------
  Widget _buildConsoleTab(
    BuildContext context,
    WorkshopColors colors,
    List<EcuNode> ecus,
    List<BusLogFrame> liveLogs,
  ) {
    final targets = <({String id, String label, String txHex})>[
      if (ecus.isNotEmpty)
        for (final e in ecus)
          (
            id: e.id,
            label: e.id,
            txHex: '0x${e.txId.toRadixString(16).toUpperCase()}',
          )
      else
        ..._fallbackTargets,
      // Ensure standard 0x7E0 OBD functional/engine target is always selectable.
      if (!ecus.any((e) => e.txId == 0x7E0))
        (id: 'EDC16C34', label: 'OBD Engine', txHex: '0x7E0'),
    ];

    if (!targets.any((t) => t.id == _selectedTargetId) && targets.isNotEmpty) {
      _selectedTargetId = targets.first.id;
    }

    final consoleLogs = liveLogs
        .where((f) => f.layer == 'UDS' || f.layer == 'KWP')
        .toList(growable: false);

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Target ECU + Hex Input + Send button
          Row(
            children: [
              SizedBox(
                width: 195,
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedTargetId,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'Target ECU',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  items: [
                    for (final t in targets.take(14))
                      DropdownMenuItem(
                        value: t.id,
                        child: Text(
                          '${t.txHex} · ${t.label}',
                          overflow: TextOverflow.ellipsis,
                          style: monoStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedTargetId = v);
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _hexController,
                  style: monoStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                  onSubmitted: (_) => _sendConsoleHex(),
                  decoration: const InputDecoration(
                    labelText: 'Raw UDS / KWP Hex Payload',
                    hintText: 'e.g. 22 F1 90 or 21 80 or 19 02 FF',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: _sending ? null : _sendConsoleHex,
                icon: _sending
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_rounded, size: 16),
                label: const Text('Send'),
              ),
            ],
          ),

          const SizedBox(height: 8),

          // Preset quick-command chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Text(
                  'Presets: ',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
                for (final preset in _presetCommands) ...[
                  const SizedBox(width: 6),
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    tooltip: preset.hint,
                    label: Text(
                      '${preset.label} (${preset.hex})',
                      style: monoStyle(fontSize: 11, color: colors.textPrimary),
                    ),
                    onPressed: () {
                      _hexController.text = preset.hex;
                      _sendConsoleHex();
                    },
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Decoded response console output
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.surfaceInset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.borderSubtle),
              ),
              child: consoleLogs.isEmpty
                  ? Center(
                      child: Text(
                        'Send a UDS/KWP request above (e.g. 22 F1 90) to inspect raw hex + ASCII + decoded response.',
                        style: monoStyle(
                          fontSize: 12,
                          color: colors.textSecondary,
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: consoleLogs.length,
                      separatorBuilder: (_, __) => Divider(
                        height: 10,
                        color: colors.borderSubtle.withValues(alpha: 0.5),
                      ),
                      itemBuilder: (context, idx) {
                        final frame = consoleLogs[consoleLogs.length - 1 - idx];
                        final isTx = frame.direction == 'TX';
                        final ascii = _hexToAscii(frame.payloadHex);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  _formatTime(frame.timestamp),
                                  style: monoStyle(
                                    fontSize: 11,
                                    color: colors.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (isTx
                                            ? colors.accentCobalt
                                            : colors.statusBus)
                                        .withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '${frame.direction} ${frame.channel}',
                                    style: monoStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: isTx
                                          ? colors.accentCobalt
                                          : colors.statusBus,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    frame.payloadHex,
                                    style: monoStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if ((frame.decodedNote?.isNotEmpty ?? false) ||
                                ascii.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 3, left: 4),
                                child: Text(
                                  [
                                    if (frame.decodedNote != null)
                                      frame.decodedNote!,
                                    if (ascii.isNotEmpty) 'ASCII: "$ascii"',
                                  ].join('  ·  '),
                                  style: monoStyle(
                                    fontSize: 11,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 3: Adapter Log (AT / STPX / SUPER.PC / ACTIA)
  // ---------------------------------------------------------------------------
  Widget _buildAdapterLogTab(
    BuildContext context,
    WorkshopColors colors,
    AdapterInfo? adapter,
    List<BusLogFrame> liveLogs,
  ) {
    final adapterLogs = liveLogs
        .where(
          (f) =>
              f.layer == 'AT' ||
              f.layer == 'ACTIA' ||
              (f.decodedNote?.contains('STPX') ?? false) ||
              (f.decodedNote?.contains('SUPER.PC') ?? false),
        )
        .toList(growable: false);

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.surfaceCard,
            border: Border(bottom: BorderSide(color: colors.borderSubtle)),
          ),
          child: Row(
            children: [
              Icon(
                Icons.usb_rounded,
                size: 16,
                color: adapter != null ? colors.statusOk : colors.statusMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  adapter != null
                      ? '${adapter.name} · ${adapter.firmwareVersion} · ${adapter.uri}'
                      : 'No adapter connected',
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(fontSize: 11.5, color: colors.textPrimary),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(40, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: adapterLogs.isEmpty
                    ? null
                    : () {
                        final text = adapterLogs
                            .map(
                              (f) =>
                                  '${_formatTime(f.timestamp)} [${f.layer}] ${f.direction} ${f.channel}: ${f.payloadHex} // ${f.decodedNote ?? ''}',
                            )
                            .join('\n');
                        Clipboard.setData(ClipboardData(text: text));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Copied adapter AT/STPX/ACTIA log to clipboard.'),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('Copy Log'),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: colors.surfaceInset,
            child: adapterLogs.isEmpty
                ? Center(
                    child: Text(
                      'No AT / STPX / SUPER.PC adapter frames logged yet.',
                      style: monoStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: adapterLogs.length,
                    itemBuilder: (context, idx) {
                      final frame = adapterLogs[adapterLogs.length - 1 - idx];
                      final prevIdx = adapterLogs.length - 2 - idx;
                      final deltaMs = prevIdx >= 0
                          ? frame.timestamp
                              .difference(adapterLogs[prevIdx].timestamp)
                              .inMilliseconds
                          : 0;
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 88,
                              child: Text(
                                _formatTime(frame.timestamp),
                                style: monoStyle(
                                  fontSize: 11,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 60,
                              child: Text(
                                '+${deltaMs}ms',
                                style: monoStyle(
                                  fontSize: 11,
                                  color: colors.statusOk,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 56,
                              child: Text(
                                frame.layer,
                                style: monoStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: colors.statusCaution,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '${frame.direction} ${frame.payloadHex}   ${frame.decodedNote ?? ''}',
                                style: monoStyle(
                                  fontSize: 11.5,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  static TextStyle _headerStyle(WorkshopColors colors) => monoStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        color: colors.textSecondary,
        letterSpacing: 0.4,
      );

  static String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    final ms = dt.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  static String _hexToAscii(String hex) {
    final parts = hex.trim().split(RegExp(r'\s+'));
    final sb = StringBuffer();
    for (final p in parts) {
      final b = int.tryParse(p, radix: 16);
      if (b != null && b >= 0x20 && b <= 0x7E) {
        sb.writeCharCode(b);
      }
    }
    return sb.toString();
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

/// Minimal IDE-style Bus Monitor drawer with 3 tabs:
/// 1. Sniffer
/// 2. Console (Raw UDS / KWP)
/// 3. Adapter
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
  String _dirFilter = 'ALL';
  String _layerFilter = 'ALL';

  // Console state
  final TextEditingController _hexController =
      TextEditingController(text: '22 F1 90');
  String _selectedTargetId = 'BSI2004';
  bool _sending = false;

  static const List<({String label, String hex})> _presetCommands = [
    (label: 'VIN', hex: '22 F1 90'),
    (label: 'ECU ID', hex: '21 80'),
    (label: 'DTCs', hex: '19 02 FF'),
    (label: 'Ext Sess', hex: '10 03'),
    (label: 'Ping', hex: '3E 00'),
    (label: 'Clear', hex: '14 FF FF'),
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
    final c = context.workshopColors;
    final liveLogs = ref.watch(busLogsProvider);
    final adapter = ref.watch(activeAdapterProvider);
    final ecus = ref.watch(ecuNodesProvider);

    final snifferLogs = _snifferPaused ? _pausedSnapshot : liveLogs;

    return Container(
      decoration: BoxDecoration(
        color: c.surfaceInset,
        border: Border(top: BorderSide(color: c.borderSubtle)),
      ),
      child: Column(
        children: [
          // Single 36px IDE-style header strip
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.surfaceCard,
              border: Border(bottom: BorderSide(color: c.borderSubtle)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TabBar(
                    controller: _tabController,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    dividerColor: Colors.transparent,
                    indicatorWeight: 1.5,
                    indicatorSize: TabBarIndicatorSize.label,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 10),
                    labelColor: c.textPrimary,
                    unselectedLabelColor: c.textSecondary,
                    labelStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    unselectedLabelStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                    ),
                    tabs: [
                      Tab(text: 'Sniffer (${liveLogs.length})'),
                      const Tab(text: 'Console'),
                      const Tab(text: 'Adapter'),
                    ],
                  ),
                ),
                _HeaderIconButton(
                  tooltip: _snifferPaused ? 'Resume capture' : 'Pause capture',
                  icon: _snifferPaused
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  color: _snifferPaused ? c.statusWarn : c.textSecondary,
                  onPressed: () {
                    setState(() {
                      if (!_snifferPaused) {
                        _pausedSnapshot = List<BusLogFrame>.from(liveLogs);
                      }
                      _snifferPaused = !_snifferPaused;
                    });
                  },
                ),
                _HeaderIconButton(
                  tooltip: 'Clear log',
                  icon: Icons.delete_outline_rounded,
                  color: c.textSecondary,
                  onPressed: () {
                    ref.read(busLogsProvider.notifier).clear();
                    setState(() => _pausedSnapshot = const []);
                  },
                ),
                _HeaderIconButton(
                  tooltip: 'Close panel',
                  icon: Icons.close_rounded,
                  color: c.textSecondary,
                  onPressed: _closeDrawer,
                ),
              ],
            ),
          ),

          // Tab views
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildSnifferTab(c, snifferLogs),
                _buildConsoleTab(c, ecus, liveLogs),
                _buildAdapterLogTab(context, c, adapter, liveLogs),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 1: Sniffer
  // ---------------------------------------------------------------------------
  Widget _buildSnifferTab(WorkshopColors c, List<BusLogFrame> sourceLogs) {
    final filtered = sourceLogs.where((f) {
      if (_dirFilter != 'ALL' && f.direction != _dirFilter) return false;
      if (_layerFilter != 'ALL' && f.layer != _layerFilter) return false;
      return true;
    }).toList(growable: false);

    return Column(
      children: [
        // Quiet text filter strip
        Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: c.surfaceBase,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final dir in const ['ALL', 'TX', 'RX'])
                  _QuietFilter(
                    label: dir == 'ALL' ? 'All' : dir,
                    selected: _dirFilter == dir,
                    onTap: () => setState(() => _dirFilter = dir),
                  ),
                Container(
                  width: 1,
                  height: 12,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  color: c.borderSubtle,
                ),
                for (final layer in const [
                  'ALL',
                  'CAN',
                  'KLINE',
                  'UDS',
                  'KWP',
                  'AT',
                  'ACTIA',
                ])
                  _QuietFilter(
                    label: layer == 'ALL' ? 'Any' : layer,
                    selected: _layerFilter == layer,
                    onTap: () => setState(() => _layerFilter = layer),
                  ),
              ],
            ),
          ),
        ),

        // Dense monospace log stream
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                    'No frames captured.',
                    style: monoStyle(fontSize: 11.5, color: c.textSecondary),
                  ),
                )
              : ListView.builder(
                  itemCount: filtered.length,
                  itemExtent: 22,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemBuilder: (context, idx) {
                    final frame = filtered[filtered.length - 1 - idx];
                    final isTx = frame.direction == 'TX';
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 84,
                            child: Text(
                              _formatTime(frame.timestamp),
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 28,
                            child: Text(
                              isTx ? 'TX' : 'RX',
                              style: monoStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isTx ? c.accentCobalt : c.statusBus,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 48,
                            child: Text(
                              frame.layer,
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 68,
                            child: Text(
                              frame.channel,
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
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
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: Text(
                              frame.decodedNote ?? '',
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 2: Console (Raw UDS / KWP)
  // ---------------------------------------------------------------------------
  Widget _buildConsoleTab(
    WorkshopColors c,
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
      if (!ecus.any((e) => e.txId == 0x7E0))
        (id: 'EDC16C34', label: 'OBD Engine', txHex: '0x7E0'),
    ];

    if (!targets.any((t) => t.id == _selectedTargetId) && targets.isNotEmpty) {
      _selectedTargetId = targets.first.id;
    }

    final consoleLogs = liveLogs
        .where((f) => f.layer == 'UDS' || f.layer == 'KWP')
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Single compact input row
        Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          decoration: BoxDecoration(
            color: c.surfaceBase,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 168,
                    height: 32,
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedTargetId,
                      isDense: true,
                      style: monoStyle(fontSize: 11.5, color: c.textPrimary),
                      dropdownColor: c.surfaceCard,
                      decoration: const InputDecoration(
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      ),
                      items: [
                        for (final t in targets.take(14))
                          DropdownMenuItem(
                            value: t.id,
                            child: Text(
                              '${t.txHex} ${t.label}',
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                fontSize: 11.5,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _selectedTargetId = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _hexController,
                        style: monoStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: c.textPrimary,
                        ),
                        onSubmitted: (_) => _sendConsoleHex(),
                        decoration: const InputDecoration(
                          hintText: 'Hex payload (e.g. 22 F1 90)',
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(56, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: _sending ? null : _sendConsoleHex,
                    child: const Text('Send'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Quiet preset links
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (int i = 0; i < _presetCommands.length; i++) ...[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            '·',
                            style: TextStyle(
                              fontSize: 11,
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                      InkWell(
                        onTap: () {
                          _hexController.text = _presetCommands[i].hex;
                          _sendConsoleHex();
                        },
                        borderRadius: BorderRadius.circular(3),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 1,
                          ),
                          child: Text(
                            '${_presetCommands[i].label} (${_presetCommands[i].hex})',
                            style: monoStyle(
                              fontSize: 11,
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),

        // Clean response lines
        Expanded(
          child: consoleLogs.isEmpty
              ? Center(
                  child: Text(
                    'Send a UDS/KWP frame above to inspect responses.',
                    style: monoStyle(fontSize: 11.5, color: c.textSecondary),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: consoleLogs.length,
                  itemBuilder: (context, idx) {
                    final frame = consoleLogs[consoleLogs.length - 1 - idx];
                    final isTx = frame.direction == 'TX';
                    final ascii = _hexToAscii(frame.payloadHex);
                    final noteParts = [
                      if (frame.decodedNote != null &&
                          frame.decodedNote!.isNotEmpty)
                        frame.decodedNote!,
                      if (ascii.isNotEmpty) '"$ascii"',
                    ];
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 84,
                            child: Text(
                              _formatTime(frame.timestamp),
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 28,
                            child: Text(
                              frame.direction,
                              style: monoStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isTx ? c.accentCobalt : c.statusBus,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 58,
                            child: Text(
                              frame.channel,
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          Expanded(
                            child: SelectableText.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: frame.payloadHex,
                                    style: monoStyle(
                                      fontSize: 11.5,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                  if (noteParts.isNotEmpty)
                                    TextSpan(
                                      text: '   // ${noteParts.join(' · ')}',
                                      style: monoStyle(
                                        fontSize: 11,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 3: Adapter
  // ---------------------------------------------------------------------------
  Widget _buildAdapterLogTab(
    BuildContext context,
    WorkshopColors c,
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
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: c.surfaceBase,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: adapter != null ? c.statusOk : c.statusMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  adapter != null
                      ? '${adapter.name} · ${adapter.firmwareVersion} · ${adapter.uri}'
                      : 'No adapter connected',
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(fontSize: 11, color: c.textSecondary),
                ),
              ),
              if (adapterLogs.isNotEmpty)
                InkWell(
                  onTap: () {
                    final text = adapterLogs
                        .map(
                          (f) =>
                              '${_formatTime(f.timestamp)} [${f.layer}] ${f.direction} ${f.channel}: ${f.payloadHex} // ${f.decodedNote ?? ''}',
                        )
                        .join('\n');
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Copied adapter log to clipboard.'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      'Copy',
                      style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: adapterLogs.isEmpty
              ? Center(
                  child: Text(
                    'No adapter frames logged.',
                    style: monoStyle(fontSize: 11.5, color: c.textSecondary),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: adapterLogs.length,
                  itemExtent: 22,
                  itemBuilder: (context, idx) {
                    final frame = adapterLogs[adapterLogs.length - 1 - idx];
                    final prevIdx = adapterLogs.length - 2 - idx;
                    final deltaMs = prevIdx >= 0
                        ? frame.timestamp
                            .difference(adapterLogs[prevIdx].timestamp)
                            .inMilliseconds
                        : 0;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 84,
                            child: Text(
                              _formatTime(frame.timestamp),
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 54,
                            child: Text(
                              '+${deltaMs}ms',
                              style: monoStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 48,
                            child: Text(
                              frame.layer,
                              style: monoStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              '${frame.direction} ${frame.payloadHex}   ${frame.decodedNote ?? ''}',
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                fontSize: 11.5,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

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

class _HeaderIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;

  const _HeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

class _QuietFilter extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _QuietFilter({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(3),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Text(
          label,
          style: monoStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? c.textPrimary : c.textSecondary,
          ),
        ),
      ),
    );
  }
}

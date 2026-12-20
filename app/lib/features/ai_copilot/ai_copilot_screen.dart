import 'dart:async';
import 'dart:io'
    show HttpServer, InternetAddress, Platform, Process, ProcessStartMode;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

// ---------------------------------------------------------------------------
// Local State for AI Co-Pilot & Tier-2 Safety Approvals
// ---------------------------------------------------------------------------

enum _SafetyMode { readOnlyStrict, standardWithApproval, workshopExpert }

@immutable
class _PendingProposal {
  final String id;
  final String title;
  final String ecuId;
  final String summary;
  final String beforeLabel;
  final String afterLabel;
  final String rawDiff;
  final double minVoltage;

  const _PendingProposal({
    required this.id,
    required this.title,
    required this.ecuId,
    required this.summary,
    required this.beforeLabel,
    required this.afterLabel,
    required this.rawDiff,
    this.minVoltage = 12.0,
  });
}

@immutable
class _ChatEntry {
  final bool isUser;
  final String text;
  final List<String> toolsUsed;

  const _ChatEntry({
    required this.isUser,
    required this.text,
    this.toolsUsed = const [],
  });
}

final _mcpEnabledProvider = StateProvider<bool>((ref) => false);
final _mcpTokenProvider = StateProvider<String>((ref) => '482917');
final _safetyModeProvider =
    StateProvider<_SafetyMode>((ref) => _SafetyMode.standardWithApproval);

final _pendingProposalsProvider = StateProvider<List<_PendingProposal>>(
  (ref) => const [
    _PendingProposal(
      id: 'prop-drl-01',
      title: 'Enable Dedicated Daytime Running Lights',
      ecuId: 'BSI2004',
      summary: 'Telecoding change proposed by AI Co-Pilot',
      beforeLabel: 'Disabled',
      afterLabel: 'Dedicated DRL Bulbs',
      rawDiff: 'Zone 2104: 21 04 02 -> 21 04 01',
    ),
  ],
);

final _chatEntriesProvider = StateProvider<List<_ChatEntry>>((ref) => const []);

class AiCopilotScreen extends ConsumerStatefulWidget {
  const AiCopilotScreen({super.key});

  @override
  ConsumerState<AiCopilotScreen> createState() => _AiCopilotScreenState();
}

class _AiCopilotScreenState extends ConsumerState<AiCopilotScreen> {
  final TextEditingController _promptController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _promptController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _openSignInDialog(AiProviderKind provider) async {
    final linked = await showDialog<LinkedAiAccount>(
      context: context,
      builder: (_) => _ProviderSignInDialog(
        provider: provider,
        allowDemoShortcut: ref.read(fakeDataModeProvider),
      ),
    );
    if (linked != null) {
      ref.read(linkedAiAccountProvider.notifier).state = linked;
    }
  }

  void _openAccountChooser() {
    showDialog<void>(
      context: context,
      builder: (ctx) {
        final c = ctx.workshopColors;
        return AlertDialog(
          title: const Text('Link an AI Account'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Choose the assistant account you want to use with COCK2000.',
                  style: TextStyle(fontSize: 13, color: c.textSecondary),
                ),
                const SizedBox(height: 16),
                _ProviderButton(
                  provider: AiProviderKind.claude,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openSignInDialog(AiProviderKind.claude);
                  },
                ),
                const SizedBox(height: 10),
                _ProviderButton(
                  provider: AiProviderKind.google,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openSignInDialog(AiProviderKind.google);
                  },
                ),
                const SizedBox(height: 10),
                _ProviderButton(
                  provider: AiProviderKind.chatgpt,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openSignInDialog(AiProviderKind.chatgpt);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
  }

  void _openAdvancedMcpDialog() {
    showDialog<void>(
      context: context,
      builder: (_) => const _AdvancedMcpDialog(),
    );
  }

  void _sendPrompt(String rawPrompt) {
    final prompt = rawPrompt.trim();
    if (prompt.isEmpty) return;
    _promptController.clear();

    final ecus = ref.read(ecuNodesProvider);
    final dpf = ref.read(dpfStatusProvider);
    final vehicle = ref.read(activeGarageVehicleProvider);
    final voltage = ref.read(batteryVoltageProvider).valueOrNull ?? 12.6;
    final lower = prompt.toLowerCase();

    final List<String> tools;
    final String reply;

    if (lower.contains('dpf') || lower.contains('fap') || lower.contains('eolys')) {
      tools = const ['read_dpf_status', 'read_live_pids'];
      reply =
          'DPF / FAP status for ${vehicle.make} ${vehicle.model}:\n'
          '• Soot load: ${dpf.sootLoadPercent.toStringAsFixed(0)}% (${dpf.sootMassGrams.toStringAsFixed(1)} g)\n'
          '• Differential pressure: ${dpf.diffPressureMbar.toStringAsFixed(0)} mbar at ${dpf.exhaustTempC.toStringAsFixed(0)} °C\n'
          '• Eolys additive remaining: ${dpf.eolysRemainingMl.toStringAsFixed(0)} / ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL\n'
          '• Last regeneration: ${dpf.kmSinceLastRegen} km ago (average interval ${dpf.avgRegenDistanceKm} km).';
    } else if (lower.contains('pre-purchase') || lower.contains('ppi')) {
      final totalDtcs = ecus.fold<int>(0, (s, e) => s + e.dtcCount);
      tools = const ['read_vin', 'global_test', 'read_dpf_status'];
      reply =
          'Pre-purchase summary for ${vehicle.make} ${vehicle.model} (${vehicle.vin}):\n'
          '• Battery voltage: ${voltage.toStringAsFixed(1)} V (${voltage >= 12.2 ? 'Healthy' : 'Low'})\n'
          '• Active faults: $totalDtcs across ${ecus.where((e) => e.dtcCount > 0).length} computer(s)\n'
          '• DPF soot load: ${dpf.sootLoadPercent.toStringAsFixed(0)}% · Eolys ${dpf.eolysRemainingMl.toStringAsFixed(0)} mL remaining.';
    } else {
      final faultEcus = ecus.where((e) => e.dtcCount > 0).toList();
      tools = const ['read_dtcs', 'correlate_dtcs'];
      if (faultEcus.isEmpty) {
        final scanned =
            ecus.any((e) => e.status != EcuScanStatus.pending);
        reply = scanned
            ? 'All scanned computers on ${vehicle.make} ${vehicle.model} report zero stored faults. Battery voltage is ${voltage.toStringAsFixed(1)} V.'
            : 'No computers have been scanned yet. Run a Full Scan from the Computers screen first, then ask me to analyze the results.';
      } else {
        final buf = StringBuffer(
          'Found faults on ${faultEcus.length} computer(s) for ${vehicle.make} ${vehicle.model}:\n',
        );
        for (final ecu in faultEcus) {
          for (final d in ecu.dtcs) {
            buf.writeln('• ${ecu.id} — ${d.code}: ${d.description}');
          }
        }
        reply = buf.toString().trimRight();
      }
    }

    final current = ref.read(_chatEntriesProvider);
    ref.read(_chatEntriesProvider.notifier).state = [
      ...current,
      _ChatEntry(isUser: true, text: prompt),
      _ChatEntry(isUser: false, text: reply, toolsUsed: tools),
    ];

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _approveProposal(_PendingProposal p) {
    ref.read(_pendingProposalsProvider.notifier).state = ref
        .read(_pendingProposalsProvider)
        .where((item) => item.id != p.id)
        .toList();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Approved & applied: ${p.title}')),
    );
  }

  void _rejectProposal(_PendingProposal p) {
    ref.read(_pendingProposalsProvider.notifier).state = ref
        .read(_pendingProposalsProvider)
        .where((item) => item.id != p.id)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final linkedAccount = ref.watch(linkedAiAccountProvider);
    final proposals = ref.watch(_pendingProposalsProvider);
    final messages = ref.watch(_chatEntriesProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Clean top header — friendly account button in top-right (no server jargon!)
          Row(
            children: [
              Text(
                'AI Assistant',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const Spacer(),
              if (linkedAccount == null)
                FilledButton(
                  onPressed: _openAccountChooser,
                  child: const Text('Link Account'),
                )
              else
                PopupMenuButton<String>(
                  tooltip: 'AI Account',
                  onSelected: (value) {
                    switch (value) {
                      case 'switch':
                        _openAccountChooser();
                      case 'mcp':
                        _openAdvancedMcpDialog();
                      case 'signout':
                        ref.read(linkedAiAccountProvider.notifier).state = null;
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'switch',
                      child: Text('Switch AI account'),
                    ),
                    PopupMenuItem(
                      value: 'mcp',
                      child: Text('Advanced: External MCP'),
                    ),
                    PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'signout',
                      child: Text('Sign out'),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: c.surfaceCard,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: c.statusOk,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${linkedAccount.displayName} · ${linkedAccount.emailOrLabel}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: c.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: c.borderSubtle),

          // Body: Unlinked onboarding vs Linked diagnostic chat
          Expanded(
            child: linkedAccount == null
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Icon(
                            Icons.auto_awesome_outlined,
                            size: 36,
                            color: c.accentCobalt,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Link your AI account to use the assistant',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Sign in with Claude, Google, or ChatGPT so your assistant can scan faults, read live data, and guide repairs.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: c.textSecondary,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 22),
                          _ProviderButton(
                            provider: AiProviderKind.claude,
                            onTap: () =>
                                _openSignInDialog(AiProviderKind.claude),
                          ),
                          const SizedBox(height: 10),
                          _ProviderButton(
                            provider: AiProviderKind.google,
                            onTap: () =>
                                _openSignInDialog(AiProviderKind.google),
                          ),
                          const SizedBox(height: 10),
                          _ProviderButton(
                            provider: AiProviderKind.chatgpt,
                            onTap: () =>
                                _openSignInDialog(AiProviderKind.chatgpt),
                          ),
                          const SizedBox(height: 18),
                          Center(
                            child: TextButton(
                              onPressed: _openAdvancedMcpDialog,
                              child: Text(
                                'Advanced: Connect external MCP client',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.statusMuted,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Tier-2 Approval Card (only shown when something needs confirmation)
                      if (proposals.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        _ApprovalCard(
                          proposal: proposals.first,
                          voltage: voltage,
                          onApprove: () => _approveProposal(proposals.first),
                          onReject: () => _rejectProposal(proposals.first),
                        ),
                      ],

                      // Chat stream
                      Expanded(
                        child: messages.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Ask ${linkedAccount.displayName} about your car',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                    ),
                                    const SizedBox(height: 14),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        OutlinedButton(
                                          onPressed: () =>
                                              _sendPrompt('Diagnose faults'),
                                          child: const Text('Diagnose faults'),
                                        ),
                                        OutlinedButton(
                                          onPressed: () =>
                                              _sendPrompt('DPF health'),
                                          child: const Text('DPF health'),
                                        ),
                                        OutlinedButton(
                                          onPressed: () => _sendPrompt(
                                              'Pre-purchase check'),
                                          child:
                                              const Text('Pre-purchase check'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              )
                            : ListView.separated(
                                controller: _scrollController,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                itemCount: messages.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 12),
                                itemBuilder: (_, i) {
                                  final m = messages[i];
                                  return Align(
                                    alignment: m.isUser
                                        ? Alignment.centerRight
                                        : Alignment.centerLeft,
                                    child: ConstrainedBox(
                                      constraints:
                                          const BoxConstraints(maxWidth: 680),
                                      child: Container(
                                        padding: const EdgeInsets.all(14),
                                        decoration: BoxDecoration(
                                          color: m.isUser
                                              ? c.surfaceInset
                                              : c.surfaceCard,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border:
                                              Border.all(color: c.borderSubtle),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            if (m.toolsUsed.isNotEmpty) ...[
                                              Text(
                                                'Used ${m.toolsUsed.join(', ')}',
                                                style: monoStyle(
                                                  fontSize: 11,
                                                  color: c.statusMuted,
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                            ],
                                            Text(
                                              m.text,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                color: c.textPrimary,
                                                height: 1.45,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),

                      // Clean bottom input bar
                      Divider(height: 1, color: c.borderSubtle),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _promptController,
                              onSubmitted: _sendPrompt,
                              decoration: InputDecoration(
                                hintText:
                                    'Ask ${linkedAccount.displayName} to inspect your car...',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton(
                            onPressed: () =>
                                _sendPrompt(_promptController.text),
                            child: const Text('Send'),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _ProviderButton extends StatelessWidget {
  final AiProviderKind provider;
  final VoidCallback onTap;

  const _ProviderButton({
    required this.provider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final (label, subtitle, icon) = switch (provider) {
      AiProviderKind.claude => (
          'Continue with Claude',
          'Anthropic account',
          Icons.auto_awesome_rounded,
        ),
      AiProviderKind.google => (
          'Continue with Google',
          'Google Gemini account',
          Icons.g_mobiledata_rounded,
        ),
      AiProviderKind.chatgpt => (
          'Continue with ChatGPT',
          'OpenAI account',
          Icons.chat_bubble_outline_rounded,
        ),
    };

    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        alignment: Alignment.centerLeft,
        backgroundColor: c.surfaceCard,
        side: BorderSide(color: c.borderSubtle),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: c.textPrimary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, size: 18, color: c.statusMuted),
        ],
      ),
    );
  }
}

class _ProviderSignInDialog extends StatefulWidget {
  final AiProviderKind provider;
  final bool allowDemoShortcut;

  const _ProviderSignInDialog({
    required this.provider,
    required this.allowDemoShortcut,
  });

  @override
  State<_ProviderSignInDialog> createState() => _ProviderSignInDialogState();
}

class _ProviderSignInDialogState extends State<_ProviderSignInDialog> {
  static const _googleClientId =
      String.fromEnvironment('GOOGLE_OAUTH_CLIENT_ID', defaultValue: '');

  HttpServer? _callbackServer;
  int? _callbackPort;
  String? _openedUrl;
  String? _statusNote;
  final TextEditingController _tokenController = TextEditingController();

  bool get _hasOAuthClient =>
      widget.provider == AiProviderKind.google && _googleClientId.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _startBrowserLogin();
  }

  @override
  void dispose() {
    _callbackServer?.close(force: true);
    _tokenController.dispose();
    super.dispose();
  }

  String get _providerTitle => switch (widget.provider) {
        AiProviderKind.claude => 'Claude',
        AiProviderKind.google => 'Google Gemini',
        AiProviderKind.chatgpt => 'ChatGPT',
      };

  String get _consoleUrl => switch (widget.provider) {
        AiProviderKind.claude => 'https://console.anthropic.com/settings/keys',
        AiProviderKind.google => 'https://aistudio.google.com/app/apikey',
        AiProviderKind.chatgpt => 'https://platform.openai.com/api-keys',
      };

  String _oauthUrl(int port) {
    final redirect =
        Uri.encodeComponent('http://127.0.0.1:$port/auth/callback');
    return 'https://accounts.google.com/o/oauth2/v2/auth'
        '?client_id=${Uri.encodeComponent(_googleClientId)}'
        '&redirect_uri=$redirect'
        '&response_type=code'
        '&scope=${Uri.encodeComponent('openid email profile')}';
  }

  Future<void> _openSystemBrowser(String url) async {
    if (kIsWeb) return;
    try {
      if (Platform.isLinux) {
        await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url], mode: ProcessStartMode.detached);
      } else if (Platform.isWindows) {
        await Process.start(
          'cmd',
          ['/c', 'start', '', url],
          mode: ProcessStartMode.detached,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _statusNote =
              'Could not launch browser automatically. Copy the link below.';
        });
      }
    }
  }

  Future<void> _startBrowserLogin() async {
    if (kIsWeb) return;

    if (_hasOAuthClient) {
      try {
        final server =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        _callbackServer = server;
        _callbackPort = server.port;

        unawaited(() async {
          await for (final req in server) {
            final code = req.uri.queryParameters['code'];
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'text/html; charset=utf-8')
              ..write(
                '<!doctype html><html><body style="font-family:sans-serif;background:#0e1013;color:#f3f4f6;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">'
                '<div style="text-align:center"><h2>Signed in to COCK2000</h2><p>You can close this browser tab and return to the app.</p></div>'
                '</body></html>',
              );
            await req.response.close();

            if (mounted) {
              Navigator.of(context).pop(
                LinkedAiAccount(
                  provider: widget.provider,
                  displayName: _providerTitle,
                  emailOrLabel: 'Google OAuth',
                  apiKeyOrToken: code,
                ),
              );
            }
            break;
          }
        }());

        final url = _oauthUrl(server.port);
        if (mounted) {
          setState(() {
            _openedUrl = url;
            _statusNote =
                'Browser opened. Complete sign-in with $_providerTitle to return automatically.';
          });
        }
        await _openSystemBrowser(url);
        return;
      } catch (_) {
        // Fall through to clean console page
      }
    }

    // Open the provider's official sign-in / key page cleanly (never triggers OAuth 400)
    final url = _consoleUrl;
    if (mounted) {
      setState(() {
        _openedUrl = url;
        _statusNote =
            'Opened $_providerTitle in your browser. Sign in there, copy your key, and paste it below.';
      });
    }
    await _openSystemBrowser(url);
  }

  void _complete({bool demo = false}) {
    final key = _tokenController.text.trim();
    Navigator.of(context).pop(
      LinkedAiAccount(
        provider: widget.provider,
        displayName: _providerTitle,
        emailOrLabel: demo ? 'Demo account' : 'Connected',
        apiKeyOrToken: key.isEmpty ? null : key,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final hasKey = _tokenController.text.trim().isNotEmpty;

    return AlertDialog(
      title: Text('Sign in with $_providerTitle'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _statusNote ?? 'Opening $_providerTitle in your browser...',
              style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 10),
            if (_openedUrl != null)
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => _openSystemBrowser(_openedUrl!),
                    icon: const Icon(Icons.open_in_new_rounded, size: 15),
                    label: const Text('Re-open in browser'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _openedUrl!));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Copied link')),
                      );
                    },
                    child: const Text('Copy link'),
                  ),
                ],
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _tokenController,
              obscureText: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (hasKey) _complete();
              },
              decoration: InputDecoration(
                labelText: '$_providerTitle API key',
                hintText: 'Paste key from browser...',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (widget.allowDemoShortcut)
          OutlinedButton(
            onPressed: () => _complete(demo: true),
            child: const Text('Use Demo Account'),
          ),
        FilledButton(
          onPressed: hasKey ? () => _complete() : null,
          child: const Text('Link Account'),
        ),
      ],
    );
  }
}

class _ApprovalCard extends StatelessWidget {
  final _PendingProposal proposal;
  final double voltage;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const _ApprovalCard({
    required this.proposal,
    required this.voltage,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final voltageOk = voltage >= proposal.minVoltage;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                proposal.title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '${voltage.toStringAsFixed(1)} V ${voltageOk ? 'OK' : 'LOW'}',
                style: monoStyle(
                  fontSize: 11.5,
                  color: voltageOk ? c.statusOk : c.statusFault,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${proposal.ecuId}: ${proposal.beforeLabel} → ${proposal.afterLabel}  (${proposal.rawDiff})',
            style: monoStyle(fontSize: 11.5, color: c.textSecondary),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: onReject, child: const Text('Reject')),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: voltageOk ? onApprove : null,
                child: const Text('Approve'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AdvancedMcpDialog extends ConsumerWidget {
  const _AdvancedMcpDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final enabled = ref.watch(_mcpEnabledProvider);
    final token = ref.watch(_mcpTokenProvider);
    final mode = ref.watch(_safetyModeProvider);

    final configJson = '''{
  "mcpServers": {
    "cock2000": {
      "url": "http://127.0.0.1:7337/mcp",
      "headers": { "Authorization": "Bearer $token" }
    }
  }
}''';

    return AlertDialog(
      title: const Text('External MCP Server (Advanced)'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Enable local MCP server'),
              subtitle: Text(
                'http://127.0.0.1:7337/mcp',
                style: monoStyle(fontSize: 11.5, color: c.textSecondary),
              ),
              value: enabled,
              onChanged: (v) =>
                  ref.read(_mcpEnabledProvider.notifier).state = v,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'Pairing token: ',
                  style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                ),
                Text(
                  token,
                  style: monoStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    final next =
                        (100000 + math.Random().nextInt(900000)).toString();
                    ref.read(_mcpTokenProvider.notifier).state = next;
                  },
                  child: const Text('Regenerate'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<_SafetyMode>(
              initialValue: mode,
              decoration: const InputDecoration(labelText: 'Safety policy'),
              items: const [
                DropdownMenuItem(
                  value: _SafetyMode.readOnlyStrict,
                  child: Text('Read-only (safest)'),
                ),
                DropdownMenuItem(
                  value: _SafetyMode.standardWithApproval,
                  child: Text('Standard (human approval for writes)'),
                ),
                DropdownMenuItem(
                  value: _SafetyMode.workshopExpert,
                  child: Text('Workshop expert'),
                ),
              ],
              onChanged: (v) {
                if (v != null) {
                  ref.read(_safetyModeProvider.notifier).state = v;
                }
              },
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Text(
                configJson,
                style: monoStyle(fontSize: 11, color: c.textSecondary),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: configJson));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied MCP JSON config')),
            );
          },
          child: const Text('Copy JSON'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

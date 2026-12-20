import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show immutable, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/diagnostic_models.dart';
import '../state/diagnostic_state.dart';

@immutable
class RecordedMarker {
  final DateTime timestamp;
  final String label;
  final Map<String, double> snapshotValues;

  const RecordedMarker({
    required this.timestamp,
    required this.label,
    required this.snapshotValues,
  });
}

enum RecordingSensorScope {
  driveEssentials,
  currentComputer,
  custom,
}

@immutable
class RecordingConfig {
  final RecordingSensorScope scope;
  final Set<String> selectedPidIds;
  final bool includeFaults;
  final bool includeBusTraffic;
  final bool includeDpf;

  const RecordingConfig({
    this.scope = RecordingSensorScope.driveEssentials,
    this.selectedPidIds = const {},
    this.includeFaults = true,
    this.includeBusTraffic = true,
    this.includeDpf = true,
  });

  String get scopeLabel => switch (scope) {
        RecordingSensorScope.driveEssentials => 'Drive Essentials (Engine + ABS + BSI + DPF)',
        RecordingSensorScope.currentComputer => 'Current Computer Only (fastest rate)',
        RecordingSensorScope.custom => 'Custom (${selectedPidIds.length} sensors)',
      };
}

@immutable
class SessionRecordingState {
  final bool isRecording;
  final RecordingConfig config;
  final DateTime? startedAt;
  final Duration elapsed;
  final List<LiveSample> samples;
  final List<BusLogFrame> busFrames;
  final List<RecordedMarker> markers;
  final List<double> voltageSamples;

  const SessionRecordingState({
    this.isRecording = false,
    this.config = const RecordingConfig(),
    this.startedAt,
    this.elapsed = Duration.zero,
    this.samples = const [],
    this.busFrames = const [],
    this.markers = const [],
    this.voltageSamples = const [],
  });

  SessionRecordingState copyWith({
    bool? isRecording,
    RecordingConfig? config,
    DateTime? startedAt,
    Duration? elapsed,
    List<LiveSample>? samples,
    List<BusLogFrame>? busFrames,
    List<RecordedMarker>? markers,
    List<double>? voltageSamples,
  }) {
    return SessionRecordingState(
      isRecording: isRecording ?? this.isRecording,
      config: config ?? this.config,
      startedAt: startedAt ?? this.startedAt,
      elapsed: elapsed ?? this.elapsed,
      samples: samples ?? this.samples,
      busFrames: busFrames ?? this.busFrames,
      markers: markers ?? this.markers,
      voltageSamples: voltageSamples ?? this.voltageSamples,
    );
  }
}

@immutable
class ExportedSessionBundle {
  final String jsonPath;
  final String markdownPath;
  final String markdownContent;
  final int sampleCount;
  final int frameCount;
  final int markerCount;
  final Duration duration;

  const ExportedSessionBundle({
    required this.jsonPath,
    required this.markdownPath,
    required this.markdownContent,
    required this.sampleCount,
    required this.frameCount,
    required this.markerCount,
    required this.duration,
  });
}

class SessionRecorderNotifier extends StateNotifier<SessionRecordingState> {
  final Ref _ref;
  Timer? _tickTimer;
  int _lastBusLogCount = 0;

  SessionRecorderNotifier(this._ref) : super(const SessionRecordingState());

  List<LivePid> _filterPidsForConfig(RecordingConfig cfg, List<LivePid> allPids) {
    switch (cfg.scope) {
      case RecordingSensorScope.driveEssentials:
        return allPids;
      case RecordingSensorScope.currentComputer:
        final ecuId = _ref.read(selectedEcuIdProvider);
        if (ecuId == null) return allPids;
        final matching = allPids.where((p) => p.ecuId == ecuId).toList();
        return matching.isNotEmpty ? matching : allPids;
      case RecordingSensorScope.custom:
        if (cfg.selectedPidIds.isEmpty) return const [];
        return allPids.where((p) => cfg.selectedPidIds.contains(p.id)).toList();
    }
  }

  void startRecording([RecordingConfig config = const RecordingConfig()]) {
    if (state.isRecording) return;
    final now = DateTime.now();
    _lastBusLogCount = _ref.read(busLogsProvider).length;

    state = SessionRecordingState(
      isRecording: true,
      config: config,
      startedAt: now,
      elapsed: Duration.zero,
      samples: const [],
      busFrames: config.includeBusTraffic
          ? List<BusLogFrame>.from(_ref.read(busLogsProvider).take(30))
          : const [],
      markers: const [],
      voltageSamples: const [],
    );

    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted || !state.isRecording) return;
      final started = state.startedAt ?? DateTime.now();
      final cfg = state.config;
      final pids = _filterPidsForConfig(cfg, _ref.read(livePidsProvider));
      final voltage = _ref.read(batteryVoltageProvider).valueOrNull ?? 12.6;
      final logs = _ref.read(busLogsProvider);

      final sample = LiveSample(
        timestamp: DateTime.now(),
        values: {for (final p in pids) p.id: p.value},
      );

      final newBusFrames = List<BusLogFrame>.from(state.busFrames);
      if (cfg.includeBusTraffic && logs.length > _lastBusLogCount) {
        final delta = logs.length - _lastBusLogCount;
        newBusFrames.addAll(logs.take(delta).toList().reversed);
        _lastBusLogCount = logs.length;
      }

      state = state.copyWith(
        elapsed: DateTime.now().difference(started),
        samples: pids.isEmpty ? state.samples : [...state.samples, sample],
        busFrames: newBusFrames,
        voltageSamples: [...state.voltageSamples, voltage],
      );
    });
  }

  void addMarker([String label = 'Symptom occurred']) {
    if (!state.isRecording) return;
    final pids = _ref.read(livePidsProvider);
    final marker = RecordedMarker(
      timestamp: DateTime.now(),
      label: label,
      snapshotValues: {for (final p in pids) p.id: p.value},
    );
    state = state.copyWith(markers: [...state.markers, marker]);
  }

  void discardRecording() {
    _tickTimer?.cancel();
    _tickTimer = null;
    state = const SessionRecordingState();
  }

  Future<ExportedSessionBundle> stopAndExport({String problemNote = ''}) async {
    _tickTimer?.cancel();
    _tickTimer = null;

    final snapshot = state;
    final cfg = snapshot.config;
    state = state.copyWith(isRecording: false);

    final vehicle = _ref.read(activeGarageVehicleProvider);
    final adapter = _ref.read(activeAdapterProvider);
    final ecus = cfg.includeFaults ? _ref.read(ecuNodesProvider) : const <EcuNode>[];
    final dpf = _ref.read(dpfStatusProvider);
    final pidDefs = _filterPidsForConfig(cfg, _ref.read(livePidsProvider));
    final pidMap = {for (final p in pidDefs) p.id: p};

    // Compute per-PID min / avg / max summary
    final pidSummary = <String, Map<String, dynamic>>{};
    for (final p in pidDefs) {
      final vals = [
        for (final s in snapshot.samples)
          if (s.values.containsKey(p.id)) s.values[p.id]!,
      ];
      if (vals.isEmpty) continue;
      vals.sort();
      final avg = vals.reduce((a, b) => a + b) / vals.length;
      pidSummary[p.id] = {
        'name': p.name,
        'ecu_id': p.ecuId,
        'did': p.didHex,
        'unit': p.unit,
        'min': double.parse(vals.first.toStringAsFixed(2)),
        'avg': double.parse(avg.toStringAsFixed(2)),
        'max': double.parse(vals.last.toStringAsFixed(2)),
      };
    }

    final exportedAt = DateTime.now();
    final jsonPayload = {
      'format': 'cock2000-ai-diagnostic-bundle/v1',
      'exported_at': exportedAt.toIso8601String(),
      'duration_seconds': snapshot.elapsed.inMilliseconds / 1000.0,
      'problem_description': problemNote.trim(),
      'vehicle': {
        'make': vehicle.make,
        'model': vehicle.model,
        'vin': vehicle.vin,
        'project_code': vehicle.projectCode,
        'architecture': vehicle.architecture,
        'dam_code': vehicle.damCode,
        'mileage_km': vehicle.mileageKm,
      },
      'adapter': adapter == null
          ? null
          : {
              'name': adapter.name,
              'uri': adapter.uri,
              'firmware': adapter.firmwareVersion,
              'transport': adapter.transport.name,
            },
      'battery_voltage_v': {
        'min': snapshot.voltageSamples.isEmpty
            ? null
            : (snapshot.voltageSamples.reduce((a, b) => a < b ? a : b)),
        'max': snapshot.voltageSamples.isEmpty
            ? null
            : (snapshot.voltageSamples.reduce((a, b) => a > b ? a : b)),
      },
      'recording_scope': cfg.scopeLabel,
      'dpf_fap_status': !cfg.includeDpf
          ? null
          : {
        'soot_load_percent': dpf.sootLoadPercent,
        'soot_mass_grams': dpf.sootMassGrams,
        'diff_pressure_mbar': dpf.diffPressureMbar,
        'exhaust_temp_c': dpf.exhaustTempC,
        'eolys_remaining_ml': dpf.eolysRemainingMl,
        'eolys_capacity_ml': dpf.eolysCapacityMl,
        'km_since_last_regen': dpf.kmSinceLastRegen,
        'avg_regen_distance_km': dpf.avgRegenDistanceKm,
      },
      'computers': [
        for (final e in ecus)
          {
            'id': e.id,
            'name': e.name,
            'bus': e.bus.name,
            'protocol': e.protocol,
            'tx_id': '0x${e.txId.toRadixString(16).toUpperCase().padLeft(3, '0')}',
            'rx_id': '0x${e.rxId.toRadixString(16).toUpperCase().padLeft(3, '0')}',
            'status': e.status.name,
            'identification': e.identification,
            'dtcs': [
              for (final d in e.dtcs)
                {
                  'code': d.code,
                  'description': d.description,
                  'confirmed': d.confirmed,
                  'pending': d.pending,
                  'active': d.active,
                  'mil_on': d.milOn,
                  'freeze_frame': d.freezeFrame,
                },
            ],
          },
      ],
      'event_markers': [
        for (final m in snapshot.markers)
          {
            'timestamp': m.timestamp.toIso8601String(),
            'label': m.label,
            'sensor_snapshot': m.snapshotValues,
          },
      ],
      'live_data_summary': pidSummary,
      'live_data_samples': [
        for (final s in snapshot.samples)
          {
            't': s.timestamp.toIso8601String(),
            'v': s.values,
          },
      ],
      'bus_frames': [
        for (final f in snapshot.busFrames)
          {
            't': f.timestamp.toIso8601String(),
            'dir': f.direction,
            'layer': f.layer,
            'ch': f.channel,
            'hex': f.payloadHex,
            'note': f.decodedNote,
          },
      ],
    };

    // Build a super clean AI-ready Markdown summary alongside the full JSON
    final md = StringBuffer();
    md.writeln('# COCK2000 Diagnostic Session Report');
    md.writeln();
    md.writeln(
      '- **Vehicle**: ${vehicle.make} ${vehicle.model} (`${vehicle.vin}`, ${vehicle.architecture})',
    );
    md.writeln(
      '- **Recorded**: ${DateFormat('yyyy-MM-dd HH:mm:ss').format(exportedAt)} (${(snapshot.elapsed.inMilliseconds / 1000.0).toStringAsFixed(1)}s, ${snapshot.samples.length} sensor samples, ${snapshot.busFrames.length} bus frames)',
    );
    if (problemNote.trim().isNotEmpty) {
      md.writeln('- **Reported Problem**: ${problemNote.trim()}');
    }
    md.writeln();

    md.writeln('## Fault Codes (DTCs)');
    final faultEcus = ecus.where((e) => e.dtcCount > 0).toList();
    if (faultEcus.isEmpty) {
      md.writeln('No faults recorded during this session (run Full Scan before or during recording to capture all computers).');
    } else {
      for (final e in faultEcus) {
        md.writeln('### ${e.name} (`${e.id}`)');
        for (final d in e.dtcs) {
          md.writeln('- **`${d.code}`**: ${d.description}');
          if (d.freezeFrame.isNotEmpty) {
            final ff = d.freezeFrame.entries
                .map((kv) => '${kv.key}=${kv.value}')
                .join(', ');
            md.writeln('  - Freeze-frame: $ff');
          }
        }
      }
    }
    md.writeln();

    if (snapshot.markers.isNotEmpty) {
      md.writeln('## Marked Symptom Events');
      for (final m in snapshot.markers) {
        final tStr = DateFormat('HH:mm:ss.S').format(m.timestamp);
        final vals = m.snapshotValues.entries
            .take(5)
            .map((e) {
              final def = pidMap[e.key];
              final unit = def?.unit ?? '';
              return '${def?.name ?? e.key}: ${e.value.toStringAsFixed(1)}$unit';
            })
            .join(', ');
        md.writeln('- **[$tStr] ${m.label}** — $vals');
      }
      md.writeln();
    }

    md.writeln('## Live Sensor Summary');
    md.writeln('| Parameter | Min | Avg | Max | Unit |');
    md.writeln('|---|---:|---:|---:|---|');
    for (final entry in pidSummary.values) {
      md.writeln(
        '| ${entry['name']} | ${entry['min']} | ${entry['avg']} | ${entry['max']} | ${entry['unit']} |',
      );
    }
    md.writeln();
    md.writeln('## DPF / FAP Health');
    md.writeln(
      '- Soot load: ${dpf.sootLoadPercent.toStringAsFixed(0)}% (${dpf.sootMassGrams.toStringAsFixed(1)} g), Diff pressure: ${dpf.diffPressureMbar.toStringAsFixed(0)} mbar, EGT: ${dpf.exhaustTempC.toStringAsFixed(0)} °C, Eolys: ${dpf.eolysRemainingMl.toStringAsFixed(0)}/${dpf.eolysCapacityMl.toStringAsFixed(0)} mL.',
    );

    final mdText = md.toString();
    final stamp = DateFormat('yyyyMMdd-HHmmss').format(exportedAt);
    final dir = _resolveExportDirectory();
    final jsonPath = '${dir.path}/cock2000-session-$stamp.json';
    final mdPath = '${dir.path}/cock2000-session-$stamp.md';

    if (!kIsWeb) {
      await dir.create(recursive: true);
      await File(jsonPath).writeAsString(
        const JsonEncoder.withIndent('  ').convert(jsonPayload),
      );
      await File(mdPath).writeAsString(mdText);
    }

    return ExportedSessionBundle(
      jsonPath: jsonPath,
      markdownPath: mdPath,
      markdownContent: mdText,
      sampleCount: snapshot.samples.length,
      frameCount: snapshot.busFrames.length,
      markerCount: snapshot.markers.length,
      duration: snapshot.elapsed,
    );
  }

  Directory _resolveExportDirectory() {
    if (kIsWeb) return Directory('/tmp');
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      final downloads = Directory('$home/Downloads');
      if (downloads.existsSync()) return downloads;
      return Directory(home);
    }
    return Directory.systemTemp;
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }
}

final sessionRecorderProvider =
    StateNotifierProvider<SessionRecorderNotifier, SessionRecordingState>(
  (ref) => SessionRecorderNotifier(ref),
);

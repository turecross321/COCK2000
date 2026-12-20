import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ecu_workspace/ecu_workspace_screen.dart';
import '../models/diagnostic_models.dart';
import '../state/diagnostic_state.dart';

/// Embedded loopback-only HTTP JSON server started when COCK2000 is launched
/// with `--cli-control` (or `--control-port <port>`).
///
/// Allows `pp2000-cli --ui ...` (or Claude Code / Codex / shell scripts) to
/// drive the live UI while the user watches every navigation, scan, fault read,
/// live oscilloscope view, and raw bus frame happen in real time.
class CliControlServer {
  final ProviderContainer container;
  final int port;
  HttpServer? _server;

  CliControlServer({
    required this.container,
    this.port = 7338,
  });

  Future<int?> start() async {
    if (kIsWeb) return null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    unawaited(_serve(server));
    return server.port;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve(HttpServer server) async {
    await for (final req in server) {
      try {
        final bodyStr = await utf8.decoder.bind(req).join();
        final Map<String, dynamic> body = bodyStr.trim().isEmpty
            ? const {}
            : (jsonDecode(bodyStr) as Map<String, dynamic>);

        final result = await _dispatch(req.method, req.uri.path, body);
        req.response
          ..statusCode = 200
          ..headers.set('content-type', 'application/json; charset=utf-8')
          ..write(jsonEncode(result));
        await req.response.close();
      } catch (e) {
        req.response
          ..statusCode = 400
          ..headers.set('content-type', 'application/json; charset=utf-8')
          ..write(jsonEncode({'ok': false, 'error': e.toString()}));
        await req.response.close();
      }
    }
  }

  Future<Map<String, dynamic>> _dispatch(
    String method,
    String path,
    Map<String, dynamic> body,
  ) async {
    container.read(busActivityProvider.notifier).pulseTxRx();

    switch (path) {
      case '/health':
      case '/status':
        return _statusPayload();

      case '/vin':
        final v = container.read(activeGarageVehicleProvider);
        return {
          'ok': true,
          'vin': v.vin,
          'make': v.make,
          'model': v.model,
          'project_code': v.projectCode,
          'architecture': v.architecture,
          'dam_code': v.damCode,
        };

      case '/navigate':
        return _handleNavigate(body);

      case '/select-car':
        return _handleSelectCar(body);

      case '/scan':
        return _handleScan();

      case '/dtc/read':
        return _handleDtcRead(body);

      case '/dtc/clear':
        return _handleDtcClear(body);

      case '/live':
        return _handleLive(body);

      case '/raw':
        return _handleRaw(body);

      case '/bus-monitor':
        final open = body['open'] as bool? ?? true;
        container.read(busMonitorOpenProvider.notifier).state = open;
        return {'ok': true, 'bus_monitor_open': open};

      default:
        throw StateError('Unknown endpoint: $method $path');
    }
  }

  Map<String, dynamic> _statusPayload() {
    final dest = container.read(activeDestinationProvider);
    final adapter = container.read(activeAdapterProvider);
    final vehicle = container.read(activeGarageVehicleProvider);
    final ecus = container.read(ecuNodesProvider);
    final voltage = container.read(batteryVoltageProvider).valueOrNull ?? 12.6;
    final totalDtcs = ecus.fold<int>(0, (s, e) => s + e.dtcCount);

    return {
      'ok': true,
      'screen': dest.name,
      'fake_data': container.read(fakeDataModeProvider),
      'battery_voltage': voltage,
      'adapter': adapter == null
          ? null
          : {
              'id': adapter.id,
              'name': adapter.name,
              'uri': adapter.uri,
              'firmware': adapter.firmwareVersion,
              'connected': adapter.isConnected,
            },
      'vehicle': {
        'vin': vehicle.vin,
        'make': vehicle.make,
        'model': vehicle.model,
        'architecture': vehicle.architecture,
      },
      'ecus_total': ecus.length,
      'ecus_present':
          ecus.where((e) => e.status == EcuScanStatus.present).length,
      'total_dtcs': totalDtcs,
    };
  }

  Map<String, dynamic> _handleNavigate(Map<String, dynamic> body) {
    final screen = (body['screen'] as String? ?? '').toLowerCase();
    final dest = switch (screen) {
      'garage' => AppDestination.garage,
      'computers' || 'global_test' || 'scan' => AppDestination.globalTest,
      'ecu' => AppDestination.ecuWorkspace,
      'dpf' => AppDestination.dpfCenter,
      'adapters' => AppDestination.adapterHub,
      _ => container.read(activeDestinationProvider),
    };

    if (body['ecu'] is String) {
      final ecu = _findEcu(body['ecu'] as String);
      if (ecu != null) {
        container.read(selectedEcuIdProvider.notifier).state = ecu.id;
      }
    }

    if (body['section'] is String) {
      final sec = (body['section'] as String).toLowerCase();
      container.read(ecuMenuSectionProvider.notifier).state = switch (sec) {
        'identification' => EcuMenuSection.identification,
        'faults' || 'dtc' => EcuMenuSection.faults,
        'live' || 'livedata' => EcuMenuSection.liveData,
        'actuators' => EcuMenuSection.actuators,
        'telecoding' || 'config' => EcuMenuSection.telecoding,
        'guided' => EcuMenuSection.guided,
        _ => null,
      };
    }

    container.read(activeDestinationProvider.notifier).state = dest;
    return {'ok': true, 'screen': dest.name};
  }

  Future<Map<String, dynamic>> _handleSelectCar(
    Map<String, dynamic> body,
  ) async {
    final query = (body['query'] as String? ?? '').trim().toLowerCase();
    if (query.isEmpty) {
      throw ArgumentError('Missing "query" field');
    }

    final garage = container.read(garageVehiclesProvider);
    final existing = garage.where(
      (v) =>
          v.model.toLowerCase().contains(query) ||
          v.make.toLowerCase().contains(query) ||
          v.vin.toLowerCase().contains(query),
    );
    if (existing.isNotEmpty) {
      final chosen = existing.first;
      container.read(activeGarageVehicleProvider.notifier).state = chosen;
      container.read(activeDestinationProvider.notifier).state =
          AppDestination.globalTest;
      return {
        'ok': true,
        'selected': '${chosen.make} ${chosen.model}',
        'vin': chosen.vin,
      };
    }

    final assets = await container.read(vehicleAssetsProvider.future);
    final match = assets.cast<VehicleAsset?>().firstWhere(
          (a) =>
              a != null &&
              (a.modelName.toLowerCase().contains(query) ||
                  a.id.toLowerCase().contains(query)),
          orElse: () => null,
        );
    if (match == null) {
      throw StateError('No vehicle found matching "$query"');
    }

    final created = container
        .read(garageVehiclesProvider.notifier)
        .selectOrCreateFromAsset(match);
    container.read(activeGarageVehicleProvider.notifier).state = created;
    container.read(selectedVehicleAssetProvider.notifier).state = match;
    container.read(activeDestinationProvider.notifier).state =
        AppDestination.globalTest;

    return {
      'ok': true,
      'added_and_selected': '${created.make} ${created.model}',
      'vin': created.vin,
    };
  }

  Future<Map<String, dynamic>> _handleScan() async {
    container.read(activeDestinationProvider.notifier).state =
        AppDestination.globalTest;
    await container.read(ecuNodesProvider.notifier).startGlobalTest();
    final ecus = container.read(ecuNodesProvider);
    return {
      'ok': true,
      'ecus': [
        for (final e in ecus)
          {
            'id': e.id,
            'name': e.name,
            'family': e.family,
            'protocol': e.protocol,
            'tx_id': '0x${e.txId.toRadixString(16).toUpperCase().padLeft(3, '0')}',
            'rx_id': '0x${e.rxId.toRadixString(16).toUpperCase().padLeft(3, '0')}',
            'status': e.status.name,
            'identification': e.identification,
            'dtc_count': e.dtcCount,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _handleDtcRead(Map<String, dynamic> body) async {
    final ecuQuery = body['ecu'] as String? ?? 'EDC16C34';
    final ecu = _findEcu(ecuQuery);
    if (ecu == null) {
      throw StateError('Unknown ECU: $ecuQuery');
    }

    container.read(selectedEcuIdProvider.notifier).state = ecu.id;
    container.read(ecuMenuSectionProvider.notifier).state =
        EcuMenuSection.faults;
    container.read(activeDestinationProvider.notifier).state =
        AppDestination.ecuWorkspace;

    await container.read(ecuNodesProvider.notifier).scanSingleEcu(ecu.id);
    final updated = _findEcu(ecu.id) ?? ecu;

    return {
      'ok': true,
      'ecu': updated.id,
      'name': updated.name,
      'dtcs': [
        for (final d in updated.dtcs)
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
    };
  }

  Future<Map<String, dynamic>> _handleDtcClear(
    Map<String, dynamic> body,
  ) async {
    final ecuQuery = body['ecu'] as String?;
    if (ecuQuery == null || ecuQuery.toLowerCase() == 'all') {
      container.read(activeDestinationProvider.notifier).state =
          AppDestination.globalTest;
      await container.read(ecuNodesProvider.notifier).clearAllDtcs();
      return {'ok': true, 'cleared': 'all'};
    }

    final ecu = _findEcu(ecuQuery);
    if (ecu == null) {
      throw StateError('Unknown ECU: $ecuQuery');
    }
    container.read(selectedEcuIdProvider.notifier).state = ecu.id;
    container.read(ecuMenuSectionProvider.notifier).state =
        EcuMenuSection.faults;
    container.read(activeDestinationProvider.notifier).state =
        AppDestination.ecuWorkspace;
    await container.read(ecuNodesProvider.notifier).clearEcuDtcs(ecu.id);
    return {'ok': true, 'cleared': ecu.id};
  }

  Future<Map<String, dynamic>> _handleLive(Map<String, dynamic> body) async {
    final ecuQuery = body['ecu'] as String?;
    if (ecuQuery != null) {
      final ecu = _findEcu(ecuQuery);
      if (ecu != null) {
        container.read(selectedEcuIdProvider.notifier).state = ecu.id;
      }
    }
    container.read(ecuMenuSectionProvider.notifier).state =
        EcuMenuSection.liveData;
    container.read(activeDestinationProvider.notifier).state =
        AppDestination.ecuWorkspace;

    final pids = container.read(livePidsProvider);
    return {
      'ok': true,
      'pids': [
        for (final p in pids)
          {
            'id': p.id,
            'ecu_id': p.ecuId,
            'name': p.name,
            'did': p.didHex,
            'value': p.value,
            'unit': p.unit,
            'raw_hex': p.rawHex,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _handleRaw(Map<String, dynamic> body) async {
    final ecuQuery = body['ecu'] as String? ?? 'EDC16C34';
    final hex = (body['hex'] as String? ?? '').trim();
    if (hex.isEmpty) {
      throw ArgumentError('Missing "hex" field');
    }
    final ecu = _findEcu(ecuQuery);
    final targetId = ecu?.id ?? ecuQuery;

    container.read(busMonitorOpenProvider.notifier).state = true;
    await container.read(busLogsProvider.notifier).sendRawUds(targetId, hex);
    final logs = container.read(busLogsProvider);
    final lastRx = logs.cast<BusLogFrame?>().firstWhere(
          (l) => l != null && l.direction == 'RX',
          orElse: () => null,
        );

    return {
      'ok': true,
      'ecu': targetId,
      'request_hex': hex.toUpperCase(),
      'response_hex': lastRx?.payloadHex ?? '',
      'decoded_note': lastRx?.decodedNote,
    };
  }

  EcuNode? _findEcu(String query) {
    final q = query.trim().toLowerCase();
    final ecus = container.read(ecuNodesProvider);
    for (final e in ecus) {
      if (e.id.toLowerCase() == q || e.name.toLowerCase().contains(q)) {
        return e;
      }
    }
    // Common CLI alias mapping (ECM_UDS -> EDC16C34, BSI -> BSI2004, etc.)
    if (q.contains('ecm') || q.contains('engine')) {
      return ecus.cast<EcuNode?>().firstWhere(
            (e) => e != null && e.id.toLowerCase().contains('edc'),
            orElse: () => null,
          );
    }
    if (q.contains('bsi')) {
      return ecus.cast<EcuNode?>().firstWhere(
            (e) => e != null && e.id.toLowerCase().contains('bsi'),
            orElse: () => null,
          );
    }
    if (q.contains('abs') || q.contains('esp')) {
      return ecus.cast<EcuNode?>().firstWhere(
            (e) => e != null && e.id.toLowerCase().contains('esp'),
            orElse: () => null,
          );
    }
    return null;
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

/// Connection state for the scanner -> server Socket.IO link.
enum ScannerSocketStatus { disconnected, connecting, connected, error }

/// Singleton that owns the Socket.IO connection and emits scan events.
///
/// - No persistence / no database.
/// - Call `configure(...)` then `connect()`.
/// - Call `sendScan(barcode)` whenever you detect a barcode.
final class ScannerSocketService {
  ScannerSocketService._();

  static final ScannerSocketService _instance = ScannerSocketService._();

  factory ScannerSocketService() => _instance;

  io.Socket? _socket;
  WebSocket? _webSocket;

  String? _serverUrl;
  String? _directWebSocketUrl;
  String? _scannerId;
  String? _scannerName;

  int _connectAttempt = 0;
  Completer<void>? _connectInFlight;
  bool _manualDisconnect = false;
  Timer? _wsReconnectTimer;
  int _wsReconnectCount = 0;

  DateTime? _lastSentAt;
  String? _lastSentBarcode;

  final ValueNotifier<ScannerSocketStatus> status =
      ValueNotifier<ScannerSocketStatus>(ScannerSocketStatus.disconnected);

  final ValueNotifier<String?> lastErrorMessage = ValueNotifier<String?>(null);

  /// Configure connection parameters. You can call this multiple times.
  void configure({
    required String serverUrl,
    String? directWebSocketUrl,
    required String scannerId,
    required String scannerName,
  }) {
    _serverUrl = _normalizeServerUrl(serverUrl);
    _directWebSocketUrl = _normalizeOptionalWebSocketUrl(directWebSocketUrl);
    _scannerId = scannerId;
    _scannerName = scannerName;
  }

  bool get isConnected => _socket?.connected == true;
  bool get isDirectWebSocketMode =>
      _directWebSocketUrl != null && _directWebSocketUrl!.isNotEmpty;
  io.Socket? get socket => _socket;

  String get scannerId {
    final id = _scannerId;
    if (id == null || id.isEmpty) {
      throw StateError('ScannerSocketService not configured: scannerId missing');
    }
    return id;
  }

  String get scannerName {
    final name = _scannerName;
    if (name == null || name.isEmpty) {
      throw StateError(
        'ScannerSocketService not configured: scannerName missing',
      );
    }
    return name;
  }

  String get serverUrl {
    final url = _serverUrl;
    if (url == null || url.isEmpty) {
      throw StateError('ScannerSocketService not configured: serverUrl missing');
    }
    return url;
  }

  /// Establish (or re-establish) the socket connection.
  ///
  /// Uses websocket transport and automatic reconnection.
  Future<void> connect() async {
    if ((_serverUrl == null && _directWebSocketUrl == null) ||
        _scannerId == null ||
        _scannerName == null) {
      throw StateError(
        'Call configure(serverUrl/directWebSocketUrl, scannerId, scannerName) before connect()',
      );
    }

    // Coalesce concurrent connect() calls.
    final inFlight = _connectInFlight;
    if (inFlight != null) return inFlight.future;

    final completer = Completer<void>();
    _connectInFlight = completer;
    _manualDisconnect = false;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;

    final attempt = ++_connectAttempt;
    final url = serverUrl; // capture once (avoid races with reconfigure)
    final directWsUrl = _directWebSocketUrl;
    final id = scannerId;
    final name = scannerName;

    status.value = ScannerSocketStatus.connecting;
    _toast('Connecting…');
    _log('connect() to ${_safeUrlForLog(directWsUrl ?? url)}');

    // Sanity check: verify the device can reach the Engine.IO polling endpoint
    // using the same Dart networking stack. This helps distinguish
    // "Socket.IO config" issues from "network reachability" issues.
    if (directWsUrl != null && directWsUrl.isNotEmpty) {
      await _connectDirectWebSocket(
        attempt: attempt,
        directWsUrl: directWsUrl,
        scannerId: id,
        scannerName: name,
      );
      _connectInFlight = null;
      completer.complete();
      return;
    }

    await _probeEngineIoPolling(url);
    if (attempt != _connectAttempt) {
      _log('connect() aborted (stale attempt)');
      _connectInFlight = null;
      completer.complete();
      return;
    }

    final existing = _socket;
    if (existing != null && (existing.connected || existing.active)) {
      _connectInFlight = null;
      completer.complete();
      return;
    }

    final socket = io.io(url, <String, dynamic>{
      'path': '/socket.io',
      // Prefer websocket on Flutter devices. Polling can be flaky/limited on
      // some Android networking stacks, while websocket is the primary path
      // for Socket.IO v4 in native clients.
      'transports': <String>['websocket'],
      'autoConnect': false,
      'reconnection': true,
      'reconnectionAttempts': 999999,
      'reconnectionDelay': 800,
      'reconnectionDelayMax': 4000,
      'timeout': 15000,
      // Avoid stale connections when toggling connect/disconnect rapidly.
      'forceNew': true,
    });

    _socket = socket;

    // Extra diagnostics (helpful when connectivity is weird).
    socket.on('connect_timeout', (data) => _log('connect_timeout: $data'));
    socket.on('connect_error', (data) => _log('connect_error(event): $data'));

    socket.onConnect((_) {
      status.value = ScannerSocketStatus.connected;
      lastErrorMessage.value = null;

      // MUST MATCH SERVER CONTRACT EXACTLY.
      socket.emit('register_scanner', {
        'scannerId': id,
        'name': name,
        'online_at': DateTime.now().toUtc().toIso8601String(),
      });

      _log('connected → register_scanner(scannerId=$id, name=$name)');
      _toast('Connected');
    });

    socket.onDisconnect((_) {
      status.value = ScannerSocketStatus.disconnected;
      _log('disconnected');
      _toast('Disconnected');
    });

    socket.onConnectError((err) {
      status.value = ScannerSocketStatus.error;
      lastErrorMessage.value = 'Connect error: $err';
      _log('connect_error: $err');
      _toast('Connection error');
    });

    socket.onError((err) {
      status.value = ScannerSocketStatus.error;
      lastErrorMessage.value = 'Socket error: $err';
      _log('error: $err');
      _toast('Socket error');
    });

    // Additional Socket.IO lifecycle events (best-effort; depends on server/client versions).
    socket.on('reconnect_attempt', (data) => _log('reconnect_attempt: $data'));
    socket.on('reconnect', (data) => _log('reconnect: $data'));
    socket.on('reconnect_error', (data) => _log('reconnect_error: $data'));
    socket.on('reconnect_failed', (data) => _log('reconnect_failed: $data'));

    socket.connect();

    _connectInFlight = null;
    completer.complete();
  }

  /// Disconnect the socket (intended when leaving the scanner screen).
  Future<void> disconnect() async {
    _connectAttempt++; // invalidate any in-flight connect()
    _connectInFlight = null;
    _manualDisconnect = true;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;
    _log('disconnect()');
    final socket = _socket;
    if (socket != null) {
      socket.clearListeners();
      socket.disconnect();
      socket.close();
    }
    final ws = _webSocket;
    if (ws != null) {
      await ws.close();
    }

    _socket = null;
    _webSocket = null;
    status.value = ScannerSocketStatus.disconnected;
  }

  /// Emit scan event immediately when you detect a barcode.
  ///
  /// Includes:
  /// - scannerId
  /// - barcode
  /// - timestamp (UTC ISO 8601)
  ///
  /// Small duplicate guard to avoid spamming same value rapidly.
  void sendScan(String barcode) {
    final b = barcode.trim();
    if (b.isEmpty) return;
    final now = DateTime.now();
    final lastAt = _lastSentAt;
    final lastBarcode = _lastSentBarcode;

    if (lastAt != null &&
        lastBarcode == b &&
        now.difference(lastAt) < const Duration(milliseconds: 900)) {
      return;
    }

    _lastSentAt = now;
    _lastSentBarcode = b;

    final socket = _socket;
    if (isDirectWebSocketMode) {
      final ws = _webSocket;
      if (ws == null || ws.readyState != WebSocket.open) {
        _toast('Not connected');
        _log('sendScan("$b") skipped: not connected');
        return;
      }
      final payload = <String, dynamic>{
        'event': 'scan',
        'data': {
          'scannerId': scannerId,
          'barcode': b,
          'timestamp': now.toUtc().toIso8601String(),
        },
      };
      ws.add(jsonEncode(payload));
      _log('emit ws scan: $payload');
      _toast('Sent: $b');
      return;
    }

    if (socket == null || socket.connected != true) {
      _toast('Not connected');
      _log('sendScan("$b") skipped: not connected');
      return;
    }

    // MUST MATCH SERVER CONTRACT EXACTLY.
    final payload = <String, dynamic>{
      'scannerId': scannerId,
      'barcode': b,
      'timestamp': now.toUtc().toIso8601String(),
    };

    socket.emit('scan', payload);
    _log('emit scan: $payload');

    _toast('Sent: $b');
  }

  void _toast(String message) {
    unawaited(
      Fluttertoast.showToast(
        msg: message,
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
      ),
    );
  }

  void _log(String message) {
    debugPrint('[ScannerSocketService] $message');
  }

  Future<void> _connectDirectWebSocket({
    required int attempt,
    required String directWsUrl,
    required String scannerId,
    required String scannerName,
  }) async {
    try {
      _webSocket?.close();
      _webSocket = null;

      final uri = Uri.parse(directWsUrl);
      final token = uri.queryParameters['access_token'];
      final headers = <String, dynamic>{};
      if (token != null && token.isNotEmpty) {
        // Some backends require token in headers even if it exists in query.
        headers['Authorization'] = 'Bearer $token';
        headers['access_token'] = token;
      }

      final ws = await WebSocket.connect(
        directWsUrl,
        headers: headers.isEmpty ? null : headers,
      ).timeout(
        const Duration(seconds: 15),
      );
      if (attempt != _connectAttempt) {
        _log('ws connect aborted (stale attempt)');
        await ws.close();
        return;
      }
      _webSocket = ws;
      _wsReconnectCount = 0;
      status.value = ScannerSocketStatus.connected;
      lastErrorMessage.value = null;
      _toast('Connected');

      final registerPayload = <String, dynamic>{
        'event': 'register_scanner',
        'data': {
          'scannerId': scannerId,
          'name': scannerName,
          'online_at': DateTime.now().toUtc().toIso8601String(),
        },
      };
      ws.add(jsonEncode(registerPayload));
      _log('connected(ws) → register_scanner(scannerId=$scannerId, name=$scannerName)');

      ws.listen(
        (data) => _log('ws message: $data'),
        onDone: () {
          _log('ws disconnected');
          _webSocket = null;
          if (_manualDisconnect) {
            status.value = ScannerSocketStatus.disconnected;
            return;
          }
          status.value = ScannerSocketStatus.error;
          lastErrorMessage.value = 'WebSocket disconnected';
          _scheduleWsReconnect();
        },
        onError: (error) {
          _log('ws error: $error');
          _webSocket = null;
          if (_isAuthFailure(error)) {
            status.value = ScannerSocketStatus.error;
            lastErrorMessage.value = 'Auth error: unauthorized for WebSocket.';
            _toast('Auth error');
            return;
          }
          status.value = ScannerSocketStatus.error;
          lastErrorMessage.value = 'WebSocket error: $error';
          _toast('Connection error');
          if (!_manualDisconnect) _scheduleWsReconnect();
        },
        cancelOnError: true,
      );
    } catch (e) {
      if (_isAuthFailure(e)) {
        status.value = ScannerSocketStatus.error;
        lastErrorMessage.value = 'Auth error: unauthorized for WebSocket.';
        _log('ws connect_error(auth): $e');
        _toast('Auth error');
        return;
      }
      status.value = ScannerSocketStatus.error;
      lastErrorMessage.value = 'Connect error: $e';
      _log('ws connect_error: $e');
      _toast('Connection error');
      if (!_manualDisconnect) _scheduleWsReconnect();
    }
  }

  void _scheduleWsReconnect() {
    _wsReconnectTimer?.cancel();
    _wsReconnectCount++;
    final seconds = (_wsReconnectCount <= 1)
        ? 2
        : (_wsReconnectCount <= 3 ? 4 : 8);
    _wsReconnectTimer = Timer(Duration(seconds: seconds), () {
      if (_manualDisconnect) return;
      unawaited(connect());
    });
  }

  Future<void> _probeEngineIoPolling(String url) async {
    try {
      final uri = Uri.parse(
        '$url/socket.io/?EIO=4&transport=polling&t=${DateTime.now().microsecondsSinceEpoch}',
      );
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(uri);
      final res = await req.close();
      final body = await res.transform(const Utf8Decoder()).join();
      client.close(force: true);

      _log(
        'probe: ${res.statusCode} ${uri.host}:${uri.port} → '
        '${body.length > 80 ? body.substring(0, 80) : body}',
      );
    } catch (e) {
      _log('probe failed: $e');
    }
  }

  static String _normalizeServerUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return trimmed;

    Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      // If user entered "10.0.0.1:3000" without scheme, assume http.
      uri = Uri.tryParse('http://$trimmed');
    }
    if (uri == null) return trimmed;

    // Strip any accidental path/query (e.g. user pastes /socket.io/?EIO=4...).
    final normalized = uri.replace(
      // Keep a simple root path to avoid any client-side URL join edge-cases.
      path: '/',
      query: null,
      fragment: null,
    );
    return normalized.toString();
  }

  /// One-shot network test used by Settings screen.
  ///
  /// Returns true when the phone can reach the Socket.IO Engine.IO endpoint.
  static Future<bool> testServerReachability(String inputUrl) async {
    final baseUrl = _normalizeServerUrl(inputUrl);
    if (baseUrl.isEmpty) return false;

    try {
      final uri = Uri.parse(
        '$baseUrl/socket.io/?EIO=4&transport=polling&t=${DateTime.now().microsecondsSinceEpoch}',
      );
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(uri);
      final res = await req.close();
      final body = await res.transform(const Utf8Decoder()).join();
      client.close(force: true);

      return res.statusCode == 200 && body.startsWith('0{');
    } catch (_) {
      return false;
    }
  }

  static Future<bool> testDirectWebSocketReachability(String inputUrl) async {
    final wsUrl = _normalizeOptionalWebSocketUrl(inputUrl);
    if (wsUrl == null || wsUrl.isEmpty) return false;
    try {
      final ws = await WebSocket.connect(wsUrl).timeout(
        const Duration(seconds: 8),
      );
      await ws.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Attempts to discover a local Socket.IO server on the same LAN.
  ///
  /// Returns a normalized base URL (for example `http://192.168.1.10:3000/`)
  /// when found, otherwise returns null.
  static Future<String?> discoverLocalServerUrl({
    List<int> ports = const <int>[3000, 3001, 8080],
  }) async {
    if (kIsWeb) return null;

    final subnets = await _localIpv4Subnets();
    if (subnets.isEmpty) return null;

    // Keep discovery bounded for responsiveness.
    final limitedSubnets = subnets.take(2).toList();
    for (final subnet in limitedSubnets) {
      for (final port in ports) {
        final foundHost = await _scanSubnetForSocketIo(
          subnetPrefix: subnet,
          port: port,
        );
        if (foundHost != null) {
          return _normalizeServerUrl('http://$foundHost:$port');
        }
      }
    }
    return null;
  }

  static Future<List<String>> _localIpv4Subnets() async {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );

    final subnets = <String>{};
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        final raw = address.rawAddress;
        if (raw.length != 4) continue;

        final firstOctet = raw[0];
        final secondOctet = raw[1];
        final isPrivate = firstOctet == 10 ||
            (firstOctet == 172 && secondOctet >= 16 && secondOctet <= 31) ||
            (firstOctet == 192 && secondOctet == 168);
        if (!isPrivate) continue;

        subnets.add('${raw[0]}.${raw[1]}.${raw[2]}');
      }
    }

    return subnets.toList();
  }

  static Future<String?> _scanSubnetForSocketIo({
    required String subnetPrefix,
    required int port,
  }) async {
    const maxConcurrency = 40;
    var nextHost = 2;

    Future<String?> worker() async {
      while (true) {
        final current = nextHost++;
        if (current > 254) return null;
        final host = '$subnetPrefix.$current';
        final ok = await _probeSocketIoHost(host: host, port: port);
        if (ok) return host;
      }
    }

    final workers = List<Future<String?>>.generate(
      maxConcurrency,
      (_) => worker(),
    );

    for (final result in await Future.wait(workers)) {
      if (result != null) return result;
    }
    return null;
  }

  static Future<bool> _probeSocketIoHost({
    required String host,
    required int port,
  }) async {
    try {
      final uri = Uri.parse(
        'http://$host:$port/socket.io/?EIO=4&transport=polling&t=${DateTime.now().microsecondsSinceEpoch}',
      );
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 450);
      final req = await client.getUrl(uri).timeout(
        const Duration(milliseconds: 450),
      );
      final res = await req.close().timeout(const Duration(milliseconds: 450));
      final body = await res.transform(const Utf8Decoder()).join();
      client.close(force: true);

      return res.statusCode == 200 && body.startsWith('0{');
    } catch (_) {
      return false;
    }
  }

  static String? _normalizeOptionalWebSocketUrl(String? input) {
    final trimmed = input?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'ws' && uri.scheme != 'wss') return null;
    return uri.replace(fragment: '').toString();
  }

  bool _isAuthFailure(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains(' 401') ||
        message.contains(' 403') ||
        message.contains('status code: 401') ||
        message.contains('status code: 403') ||
        message.contains('unauthorized') ||
        message.contains('auth_required');
  }

  String _safeUrlForLog(String input) {
    final uri = Uri.tryParse(input);
    if (uri == null) return input;
    if (!uri.queryParameters.containsKey('access_token')) return input;
    final qp = Map<String, String>.from(uri.queryParameters);
    final token = qp['access_token'] ?? '';
    final previewLength = token.length < 8 ? token.length : 8;
    qp['access_token'] = token.isEmpty
        ? ''
        : '${token.substring(0, previewLength)}...';
    return uri.replace(queryParameters: qp).toString();
  }
}


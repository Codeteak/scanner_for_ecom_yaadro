import 'package:flutter/material.dart';

import 'barcode_scanner_screen.dart';
import 'scanner_socket_service.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Barcode Scanner',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      home: const RootScaffold(),
    );
  }
}

class RootScaffold extends StatefulWidget {
  const RootScaffold({super.key});

  @override
  State<RootScaffold> createState() => _RootScaffoldState();
}

class _RootScaffoldState extends State<RootScaffold> {
  int _selectedIndex = 0;

  String _serverUrl = 'http://10.0.2.2:3000';
  String _directWebSocketUrl = '';
  String _scannerId = 'scanner-001';
  String _scannerName = 'Front Desk';

  List<Widget> get _pages => [
        BarcodeScannerScreen(
          serverUrl: _serverUrl,
          directWebSocketUrl: _directWebSocketUrl,
          scannerId: _scannerId,
          scannerName: _scannerName,
        ),
        SettingsPage(
          serverUrl: _serverUrl,
          directWebSocketUrl: _directWebSocketUrl,
          scannerId: _scannerId,
          scannerName: _scannerName,
          onChanged: (value) {
            setState(() {
              _serverUrl = value.serverUrl;
              _directWebSocketUrl = value.directWebSocketUrl;
              _scannerId = value.scannerId;
              _scannerName = value.scannerName;
            });
          },
        ),
      ];

  static const _items = <BottomNavigationBarItem>[
    BottomNavigationBarItem(
      icon: Icon(Icons.qr_code_scanner),
      label: 'Scan',
    ),
    BottomNavigationBarItem(
      icon: Icon(Icons.settings),
      label: 'Settings',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: _pages,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        items: _items,
        onTap: (index) => setState(() => _selectedIndex = index),
      ),
    );
  }
}

@immutable
class ScannerConfig {
  const ScannerConfig({
    required this.serverUrl,
    required this.directWebSocketUrl,
    required this.scannerId,
    required this.scannerName,
  });

  final String serverUrl;
  final String directWebSocketUrl;
  final String scannerId;
  final String scannerName;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.serverUrl,
    required this.directWebSocketUrl,
    required this.scannerId,
    required this.scannerName,
    required this.onChanged,
  });

  final String serverUrl;
  final String directWebSocketUrl;
  final String scannerId;
  final String scannerName;
  final ValueChanged<ScannerConfig> onChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _serverUrl;
  late final TextEditingController _directWebSocketUrl;
  late final TextEditingController _scannerId;
  late final TextEditingController _scannerName;
  bool _dirty = false;
  bool _testingConnection = false;
  bool _detectingLan = false;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    _serverUrl = TextEditingController(text: widget.serverUrl);
    _directWebSocketUrl = TextEditingController(text: widget.directWebSocketUrl);
    _scannerId = TextEditingController(text: widget.scannerId);
    _scannerName = TextEditingController(text: widget.scannerName);
  }

  @override
  void dispose() {
    _serverUrl.dispose();
    _directWebSocketUrl.dispose();
    _scannerId.dispose();
    _scannerName.dispose();
    super.dispose();
  }

  void _emit() {
    widget.onChanged(
      ScannerConfig(
        serverUrl: _serverUrl.text.trim(),
        directWebSocketUrl: _directWebSocketUrl.text.trim(),
        scannerId: _scannerId.text.trim(),
        scannerName: _scannerName.text.trim(),
      ),
    );
  }

  void _markDirty() {
    if (_dirty) return;
    setState(() => _dirty = true);
  }

  Future<void> _testConnection() async {
    final wsUrl = _directWebSocketUrl.text.trim();
    final url = _serverUrl.text.trim();
    final usingDirectWs = wsUrl.isNotEmpty;
    if ((usingDirectWs && wsUrl.isEmpty) || (!usingDirectWs && url.isEmpty)) {
      setState(() {
        _testMessage = usingDirectWs
            ? 'Enter Direct WebSocket URL first.'
            : 'Enter Socket.IO server URL first.';
      });
      return;
    }

    setState(() {
      _testingConnection = true;
      _testMessage = null;
    });

    final ok = usingDirectWs
        ? await ScannerSocketService.testDirectWebSocketReachability(wsUrl)
        : await ScannerSocketService.testServerReachability(url);
    if (!mounted) return;

    setState(() {
      _testingConnection = false;
      _testMessage = ok
          ? 'Reachable: real-time connection looks good.'
          : 'Not reachable: check URL, token, server status, firewall, and same Wi-Fi.';
    });
  }

  Future<void> _autoFillLanServerUrl() async {
    setState(() {
      _detectingLan = true;
      _testMessage = null;
    });

    final detected = await ScannerSocketService.discoverLocalServerUrl();
    if (!mounted) return;

    setState(() {
      _detectingLan = false;
      if (detected == null) {
        _testMessage =
            'Could not auto-detect a local server. Ensure phone and server are on same Wi-Fi, then try again.';
        return;
      }

      _serverUrl.text = detected;
      _dirty = true;
      _testMessage = 'Detected LAN server: $detected';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          TextButton(
            onPressed: _dirty
                ? () {
                    _emit();
                    setState(() => _dirty = false);
                  }
                : null,
            child: const Text('Save'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Connection',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _serverUrl,
            decoration: const InputDecoration(
              labelText: 'Socket.IO server URL',
              hintText: 'https://example.com or http://192.168.1.10:3000',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            onChanged: (_) => _markDirty(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _directWebSocketUrl,
            decoration: const InputDecoration(
              labelText: 'Direct WebSocket URL (optional)',
              hintText: 'wss://example.com/ws?access_token=...',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            onChanged: (_) => _markDirty(),
          ),
          const SizedBox(height: 16),
          Text(
            'Scanner identity',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _scannerId,
            decoration: const InputDecoration(
              labelText: 'Scanner ID',
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.next,
            onChanged: (_) => _markDirty(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _scannerName,
            decoration: const InputDecoration(
              labelText: 'Scanner name',
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) => _markDirty(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _dirty
                ? () {
                    _emit();
                    setState(() => _dirty = false);
                  }
                : null,
            child: const Text('Save'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _testingConnection ? null : _testConnection,
            icon: _testingConnection
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_tethering),
            label: Text(
              _testingConnection
                  ? 'Testing...'
                  : 'Test same Wi-Fi server connection',
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _detectingLan ? null : _autoFillLanServerUrl,
            icon: _detectingLan
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_fix_high),
            label: Text(
              _detectingLan ? 'Detecting LAN IP...' : 'Auto-fill LAN URL',
            ),
          ),
          if (_testMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _testMessage!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'If Direct WebSocket URL is filled, it will be used; otherwise Socket.IO URL is used. No data is stored. These values reset when the app restarts.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

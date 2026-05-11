import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'scanner_socket_service.dart';

/// Full-screen barcode scanner UI that streams scans to a Socket.IO server.
///
/// No local storage. Each successful detection is immediately emitted via
/// `ScannerSocketService.sendScan(...)`.
final class BarcodeScannerScreen extends StatefulWidget {
  const BarcodeScannerScreen({
    super.key,
    required this.serverUrl,
    required this.directWebSocketUrl,
    required this.scannerId,
    required this.scannerName,
  });

  /// Example: `http://192.168.1.10:3001` or `https://your-domain.com`
  final String serverUrl;
  final String directWebSocketUrl;

  /// Unique scanner identifier.
  final String scannerId;

  /// Friendly name shown in admin panel.
  final String scannerName;

  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen>
    with WidgetsBindingObserver {
  final MobileScannerController _scannerController = MobileScannerController();
  final ScannerSocketService _socketService = ScannerSocketService();
  final TextEditingController _manualController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _socketService.configure(
      serverUrl: widget.serverUrl,
      directWebSocketUrl: widget.directWebSocketUrl,
      scannerId: widget.scannerId,
      scannerName: widget.scannerName,
    );
    _socketService.connect();
  }

  @override
  void didUpdateWidget(covariant BarcodeScannerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    final changed = oldWidget.serverUrl != widget.serverUrl ||
        oldWidget.directWebSocketUrl != widget.directWebSocketUrl ||
        oldWidget.scannerId != widget.scannerId ||
        oldWidget.scannerName != widget.scannerName;

    if (changed) {
      _socketService.configure(
        serverUrl: widget.serverUrl,
        directWebSocketUrl: widget.directWebSocketUrl,
        scannerId: widget.scannerId,
        scannerName: widget.scannerName,
      );
      _socketService.disconnect().then((_) => _socketService.connect());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _manualController.dispose();
    _scannerController.dispose();
    _socketService.disconnect();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _scannerController.start();
        _socketService.connect();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _scannerController.stop();
        _socketService.disconnect();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: MobileScanner(
              controller: _scannerController,
              fit: BoxFit.cover,
              placeholderBuilder: (context) {
                return const ColoredBox(
                  color: Colors.black,
                  child: Center(child: CircularProgressIndicator()),
                );
              },
              errorBuilder: (context, error) {
                final text = switch (error) {
                  MobileScannerException(:final errorCode)
                      when errorCode ==
                          MobileScannerErrorCode.permissionDenied =>
                    'Camera permission denied.\nEnable it in system settings.',
                  _ => 'Camera error:\n$error',
                };

                return ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.camera_alt_outlined, size: 48),
                          const SizedBox(height: 12),
                          Text(text, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: () async {
                              await _scannerController.stop();
                              await _scannerController.start();
                            },
                            child: const Text('Try again'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
              onDetect: (capture) {
                final barcode = capture.barcodes.firstOrNull;
                final value = barcode?.rawValue;
                if (value == null || value.isEmpty) return;
                _socketService.sendScan(value);
              },
            ),
          ),

          // Aiming overlay.
          IgnorePointer(
            child: Center(
              child: Container(
                width: 260,
                height: 180,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.85),
                    width: 2,
                  ),
                ),
              ),
            ),
          ),

          // Top bar: connection status + controls.
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ValueListenableBuilder<ScannerSocketStatus>(
                    valueListenable: _socketService.status,
                    builder: (context, status, _) {
                      final (icon, color) = switch (status) {
                        ScannerSocketStatus.connected =>
                          (Icons.cloud_done, Colors.green),
                        ScannerSocketStatus.connecting =>
                          (Icons.cloud_sync, Colors.amber),
                        ScannerSocketStatus.error =>
                          (Icons.cloud_off, Colors.red),
                        ScannerSocketStatus.disconnected =>
                          (Icons.cloud_off, Colors.grey),
                      };
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, color: color, size: 18),
                            const SizedBox(width: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Text(
                                '${widget.scannerName} (${widget.scannerId})',
                                style: const TextStyle(color: Colors.white),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _socketService.connect(),
                    child: const Text('Connect'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _socketService.disconnect(),
                    child: const Text('Disconnect'),
                  ),
                  IconButton(
                    tooltip: 'Toggle torch',
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _scannerController.toggleTorch(),
                    icon: const Icon(Icons.flash_on),
                  ),
                  IconButton(
                    tooltip: 'Switch camera',
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _scannerController.switchCamera(),
                    icon: const Icon(Icons.cameraswitch),
                  ),
                  IconButton(
                    tooltip: 'Manual test scan',
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _openManualScanSheet(context),
                    icon: const Icon(Icons.keyboard),
                  ),
                ],
              ),
            ),
          ),

          // Bottom: connection error hint (non-blocking).
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              minimum: const EdgeInsets.all(12),
              child: ValueListenableBuilder<String?>(
                valueListenable: _socketService.lastErrorMessage,
                builder: (context, msg, _) {
                  if (msg == null || msg.isEmpty) return const SizedBox.shrink();
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          const Icon(Icons.warning_amber),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              msg,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => _socketService.connect(),
                            child: const Text('Reconnect'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openManualScanSheet(BuildContext context) async {
    _manualController.text = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        final bottom = MediaQuery.viewInsetsOf(context).bottom;
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Send test barcode',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _manualController,
                decoration: const InputDecoration(
                  labelText: 'Barcode',
                  border: OutlineInputBorder(),
                ),
                textInputAction: TextInputAction.send,
                onSubmitted: (value) {
                  _socketService.sendScan(value);
                  Navigator.of(context).pop();
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        _socketService.sendScan(_manualController.text);
                        Navigator.of(context).pop();
                      },
                      child: const Text('Send'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}


# Barcode Scanner (Flutter → Socket.IO → Next.js Admin)

This Flutter app scans barcodes and streams them in real-time to a Socket.IO server (custom Next.js server). **No database** is used.

## How to run

1) Start your Next.js custom server on port **3000**

2) Run the Flutter app:

```bash
flutter clean
flutter pub get
flutter run
```

3) In the app, open **Settings** and set **Socket.IO server URL**:

- **Android emulator**: `http://10.0.2.2:3000`
- **iOS simulator**: `http://localhost:3000` (or LAN IP if needed)
- **Real device on Wi‑Fi**: `http://192.168.1.XXX:3000` (your computer LAN IP)
- **Production**: `https://your-domain.com`

Then go to **Scan** and tap **Connect**.

## Events (Flutter → Server)

### `register_scanner`

```json
{
  "scannerId": "scanner-001",
  "name": "Front Desk Scanner",
  "online_at": "2026-04-15T10:00:00.000Z"
}
```

### `scan`

```json
{
  "scannerId": "scanner-001",
  "barcode": "0123456789012",
  "timestamp": "2026-04-15T10:00:05.000Z"
}
```

# barcode_scanner

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

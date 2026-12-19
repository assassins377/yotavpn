import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Android camera scan. Desktop builds do not open this screen.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  var _done = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Сканировать QR')),
    body: MobileScanner(
      onDetect: (capture) {
        if (_done) return;
        final value = capture.barcodes.map((code) => code.rawValue).whereType<String>().firstOrNull;
        if (value == null || value.trim().isEmpty) return;
        _done = true;
        Navigator.pop(context, value);
      },
    ),
  );
}

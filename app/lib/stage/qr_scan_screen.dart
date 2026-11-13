// QR-Code vom Bedienplatz scannen („Handy verbinden“) → Adresse und PIN.
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'stage_link.dart';

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});
  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('QR-Code scannen')),
      body: Stack(children: [
        MobileScanner(
          onDetect: (capture) {
            if (_done) return;
            for (final b in capture.barcodes) {
              final link = StageLink.parseLink(b.rawValue ?? '');
              if (link != null) {
                _done = true;
                Navigator.pop(context, link);
                return;
              }
            }
          },
          errorBuilder: (context, error) => Center(
              child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
                'Kamera nicht verfügbar (${error.errorCode.name}). '
                'Bitte die Kamera erlauben oder die Adresse von Hand eingeben.',
                textAlign: TextAlign.center),
          )),
        ),
        const Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('Am Bedienplatz: Menü → „Handy verbinden“',
                style: TextStyle(
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 6, color: Colors.black)])),
          ),
        ),
      ]),
    );
  }
}

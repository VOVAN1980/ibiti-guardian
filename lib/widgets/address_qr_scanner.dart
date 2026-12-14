import 'package:flutter/material.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

/// The wallet address inside a scanned or pasted text: a plain address, or
/// a payment link such as `ethereum:0x…@56?value=1`.
String addressFromScan(String raw) {
  var text = raw.trim();
  final colon = text.indexOf(':');
  if (colon > 0 && colon < 12) text = text.substring(colon + 1);
  return text.split(RegExp(r'[?@/]')).first.trim();
}

/// Opens the camera full screen and returns the first wallet address read
/// from a QR code, or null if the owner closed it or gave no camera access.
Future<String?> scanAddressQr(BuildContext context) async {
  final t = LocalizationService.instance;
  final status = await Permission.camera.request();
  if (!status.isGranted) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(t.t('walletCameraPermission')),
        behavior: SnackBarBehavior.floating,
      ));
    }
    return null;
  }
  if (!context.mounted) return null;
  var done = false;
  return Navigator.of(context, rootNavigator: true).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (scanCtx) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          title: Text(t.t('walletScanQr'),
              style: const TextStyle(color: Colors.white)),
          leading: IconButton(
            icon: const Icon(Icons.close, color: Colors.white),
            onPressed: () => Navigator.of(scanCtx).pop(),
          ),
        ),
        body: MobileScanner(
          onDetect: (capture) {
            if (done || capture.barcodes.isEmpty) return;
            final raw = capture.barcodes.first.rawValue ?? '';
            if (raw.isEmpty) return;
            done = true;
            Navigator.of(scanCtx).pop(addressFromScan(raw));
          },
        ),
      ),
    ),
  );
}

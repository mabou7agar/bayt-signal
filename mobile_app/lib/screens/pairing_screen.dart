import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/api_client.dart';
import '../core/app_strings.dart';
import '../models/pairing_link.dart';
import '../services/system_controller.dart';

Future<bool?> openPairingScreen(
  BuildContext context,
  SystemController controller,
) {
  return Navigator.of(context).push<bool>(
    MaterialPageRoute(builder: (_) => PairingScreen(controller: controller)),
  );
}

class PairingScreen extends StatefulWidget {
  const PairingScreen({super.key, required this.controller});

  final SystemController controller;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _linkText = TextEditingController();
  PairingLink? _link;
  bool _pasting = false;
  bool _connecting = false;
  String? _message;

  @override
  void dispose() {
    _linkText.dispose();
    super.dispose();
  }

  void _accept(String value) {
    if (_link != null) return;
    try {
      final link = PairingLink.parse(value);
      setState(() {
        _link = link;
        _message = null;
        _linkText.clear();
      });
    } on FormatException {
      if (_message != 'This is not a controller setup QR.') {
        setState(() => _message = 'This is not a controller setup QR.');
      }
    }
  }

  void _detect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (barcode.format == BarcodeFormat.qrCode && value != null) {
        _accept(value);
        if (_link != null) return;
      }
    }
  }

  Future<void> _connect() async {
    final link = _link;
    if (link == null || _connecting) return;
    setState(() {
      _connecting = true;
      _message = null;
    });
    try {
      await widget.controller.pairWithController(link);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _link = null;
        _message =
            error is ApiException && error.statusCode == 410
                ? 'This QR has expired or was already used. Generate a new one.'
                : 'Could not pair. Check local network access and generate a new QR.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = _link;
    return PopScope(
      canPop: !_connecting,
      child: Scaffold(
        appBar: AppBar(title: Text(context.tr('Scan setup QR'))),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                context.tr(
                  'Choose Pair phone on the controller display and scan the QR on its home network.',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'With remote access enabled, the app uses Cloudflare away from home.',
                ),
              ),
              const SizedBox(height: 16),
              if (link != null) ...[
                Text(
                  context.tr('Connect to this controller?'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  link.controller.authority,
                  textDirection: TextDirection.ltr,
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: _connecting ? null : _connect,
                  child: Text(
                    context.tr(_connecting ? 'Connecting...' : 'Connect'),
                  ),
                ),
                TextButton(
                  onPressed:
                      _connecting ? null : () => setState(() => _link = null),
                  child: Text(context.tr('Scan another QR')),
                ),
              ] else if (_pasting) ...[
                TextField(
                  controller: _linkText,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: context.tr('Setup link'),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => _accept(_linkText.text),
                  child: Text(context.tr('Continue')),
                ),
                TextButton(
                  onPressed: () => setState(() => _pasting = false),
                  child: Text(context.tr('Use camera')),
                ),
              ] else ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: MobileScanner(
                      onDetect: _detect,
                      errorBuilder:
                          (context, error) => Center(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Text(
                                context.tr(
                                  'Camera unavailable. You can paste a setup link.',
                                ),
                              ),
                            ),
                          ),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _pasting = true),
                  child: Text(context.tr('Paste setup link')),
                ),
              ],
              if (_message != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    context.tr(_message!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

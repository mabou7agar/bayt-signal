import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';

class InvitePhoneScreen extends StatefulWidget {
  const InvitePhoneScreen({super.key, required this.controller});

  final SystemController controller;

  @override
  State<InvitePhoneScreen> createState() => _InvitePhoneScreenState();
}

class _InvitePhoneScreenState extends State<InvitePhoneScreen> {
  final _name = TextEditingController();
  PhoneInvitation? _invitation;
  Timer? _countdown;
  int _remaining = 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _countdown?.cancel();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = adminError(context, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _generate() => _run(() async {
    FocusScope.of(context).unfocus();
    final invitation = await widget.controller.invitePhone(_name.text.trim());
    if (!mounted) return;
    _countdown?.cancel();
    setState(() {
      _invitation = invitation;
      _remaining = invitation.validForSeconds;
    });
    final clock = Stopwatch()..start();
    _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      final remaining = math.max(
        0,
        invitation.validForSeconds - clock.elapsed.inSeconds,
      );
      if (remaining == 0) timer.cancel();
      setState(() => _remaining = remaining);
    });
  });

  Future<void> _cancel() => _run(() async {
    await widget.controller.cancelPhoneInvitation();
    if (!mounted) return;
    _countdown?.cancel();
    setState(() => _invitation = null);
  });

  Future<void> _copy(PhoneInvitation invitation) async {
    if (_remaining == 0) return;
    await Clipboard.setData(ClipboardData(text: invitation.setupLink));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.tr('Setup link copied.'))));
  }

  @override
  Widget build(BuildContext context) {
    final invitation = _invitation;
    final showCode = invitation != null && _remaining > 0;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Pair another phone'))),
      body: AdminAccess(
        controller: widget.controller,
        allowed: () => widget.controller.canManagePairedPhones,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              context.tr(
                'The new phone scans the code on the home Wi-Fi and starts with View only access.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              maxLength: 60,
              enabled: !_busy && !showCode,
              decoration: InputDecoration(labelText: context.tr('Phone name')),
            ),
            if (showCode) ...[
              const SizedBox(height: 8),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: Semantics(
                      image: true,
                      label: context.tr('Setup QR code'),
                      child: CustomPaint(
                        painter: _QrPainter(invitation.modules),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                context.tr('Expires in {0} seconds', [_remaining]),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _copy(invitation),
                icon: const Icon(Icons.copy_outlined),
                label: Text(context.tr('Copy setup link')),
              ),
              TextButton(
                onPressed: _busy ? null : _cancel,
                child: Text(context.tr('Cancel invitation')),
              ),
            ] else ...[
              if (invitation != null)
                AdminStatus(context.tr('This setup code expired.')),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _generate,
                icon: const Icon(Icons.qr_code),
                label: Text(context.tr('Generate setup QR')),
              ),
            ],
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?) AdminStatus(error, isError: true),
          ],
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.modules);

  final List<String> modules;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    if (modules.isEmpty) return;
    final step = size.width / modules.length;
    final ink =
        Paint()
          ..color = Colors.black
          ..isAntiAlias = false;
    for (var y = 0; y < modules.length; y++) {
      final row = modules[y];
      for (var x = 0; x < row.length; x++) {
        if (row.codeUnitAt(x) == 49) {
          canvas.drawRect(Rect.fromLTWH(x * step, y * step, step, step), ink);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.modules != modules;
}

import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../models/pairing_link.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';
import '../widgets/dvr_number_field.dart';

class DvrOptionsEditor extends StatefulWidget {
  const DvrOptionsEditor({
    super.key,
    required this.controller,
    required this.config,
  });

  final SystemController controller;
  final DvrAdminConfig config;

  @override
  State<DvrOptionsEditor> createState() => _DvrOptionsEditorState();
}

class _DvrOptionsEditorState extends State<DvrOptionsEditor> {
  final _form = GlobalKey<FormState>();
  DvrOptions get _original => widget.config.options;

  late String _ip = _original.ip;
  late int _port = _original.port;
  late String _username = _original.username;
  String? _password;
  late double _cooldown = _original.cooldown;
  late int _volume = _original.volume;
  late String _voice = _original.voice;
  late int _speed = _original.speed;
  late bool _bridgeEnabled = _original.bridgeEnabled;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    _form.currentState!.save();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await widget.controller.saveDvrOptions(
        DvrOptions(
          ip: _ip,
          port: _port,
          username: _username,
          password: _password,
          cooldown: _cooldown,
          volume: _volume,
          voice: _voice,
          speed: _speed,
          bridgeEnabled: _bridgeEnabled,
        ),
        _original,
      );
      if (mounted) Navigator.of(context).pop(updated);
    } catch (error) {
      if (mounted) setState(() => _error = adminError(context, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _text(
    String label,
    String initial,
    int max,
    ValueChanged<String> save, {
    String? Function(String)? validateChanged,
  }) => TextFormField(
    initialValue: initial,
    enabled: !_busy,
    textDirection: TextDirection.ltr,
    maxLength: max,
    decoration: InputDecoration(labelText: context.tr(label), counterText: ''),
    validator: (value) {
      final text = value?.trim() ?? '';
      if (text.isEmpty) return context.tr('Required');
      return text == initial ? null : validateChanged?.call(text);
    },
    onSaved: (value) => save(value!.trim()),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Connection and audio'))),
    body: AdminAccess(
      controller: widget.controller,
      allowed: () => widget.controller.canManageDvr,
      child: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _text(
              'DVR local IP',
              _original.ip,
              128,
              (value) => _ip = value,
              validateChanged:
                  (value) =>
                      value != '127.0.0.1' && PairingLink.isLocalHost(value)
                          ? null
                          : context.tr('Enter a private IPv4 address.'),
            ),
            const SizedBox(height: 12),
            DvrNumberField(
              label: 'HTTP port',
              initial: _original.port,
              minimum: 1,
              maximum: 65535,
              enabled: !_busy,
              onSaved: (value) => _port = value.toInt(),
            ),
            const SizedBox(height: 12),
            _text(
              'DVR username',
              _original.username,
              64,
              (value) => _username = value,
            ),
            const SizedBox(height: 12),
            TextFormField(
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textDirection: TextDirection.ltr,
              maxLength: 128,
              decoration: InputDecoration(
                labelText: context.tr('DVR password'),
                helperText:
                    widget.config.hasPassword
                        ? context.tr(
                          'A password is saved. Re-enter it if the connection changes.',
                        )
                        : null,
                helperMaxLines: 3,
                counterText: '',
              ),
              onSaved: (value) => _password = value,
            ),
            const SizedBox(height: 12),
            DvrNumberField(
              label: 'Cooldown (seconds)',
              initial: _original.cooldown,
              minimum: 0,
              maximum: 300,
              enabled: !_busy,
              onSaved: (value) => _cooldown = value.toDouble(),
            ),
            const SizedBox(height: 12),
            DvrNumberField(
              label: 'Voice volume (%)',
              initial: _original.volume,
              minimum: 0,
              maximum: 100,
              enabled: !_busy,
              onSaved: (value) => _volume = value.toInt(),
            ),
            const SizedBox(height: 12),
            _text(
              'Voice language code',
              _original.voice,
              32,
              (value) => _voice = value,
              validateChanged:
                  (value) =>
                      RegExp(r'^[A-Za-z][A-Za-z0-9_+-]{0,31}$').hasMatch(value)
                          ? null
                          : context.tr('Enter a voice code such as en or ar.'),
            ),
            const SizedBox(height: 12),
            DvrNumberField(
              label: 'Speech speed (words per minute)',
              initial: _original.speed,
              minimum: 80,
              maximum: 300,
              enabled: !_busy,
              onSaved: (value) => _speed = value.toInt(),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Enable motion relay routing')),
              value: _bridgeEnabled,
              onChanged:
                  _busy
                      ? null
                      : (value) => setState(() => _bridgeEnabled = value),
            ),
            if (_error case final error?) AdminStatus(error, isError: true),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(context.tr(_busy ? 'Saving…' : 'Save DVR settings')),
            ),
          ],
        ),
      ),
    ),
  );
}

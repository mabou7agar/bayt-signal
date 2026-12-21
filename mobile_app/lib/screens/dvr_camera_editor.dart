import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';
import '../widgets/dvr_number_field.dart';

class DvrCameraEditor extends StatefulWidget {
  const DvrCameraEditor({
    super.key,
    required this.controller,
    required this.camera,
  });

  final SystemController controller;
  final DvrCameraOptions camera;

  @override
  State<DvrCameraEditor> createState() => _DvrCameraEditorState();
}

class _DvrCameraEditorState extends State<DvrCameraEditor> {
  final _form = GlobalKey<FormState>();
  DvrCameraOptions get _original => widget.camera;

  late String _name = _original.name;
  late String _phrase = _original.phrase;
  late bool _voice = _original.voiceEnabled;
  late bool _alarm = _original.triggersAlarm;
  late int _relay = _original.relayId;
  late bool _pulse = _original.pulse;
  late double _delay = _original.delay;
  late double _on = _original.pulseOn;
  late double _off = _original.pulseOff;
  late int _repeats = _original.repeats;
  late double _stop = _original.autoStop;
  bool _busy = false;
  String? _message;
  bool _failed = false;

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _failed = false;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted)
        setState(() {
          _message = adminError(context, error);
          _failed = true;
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    _form.currentState!.save();
    await _run(() async {
      final config = await widget.controller.saveDvrCamera(
        DvrCameraOptions(
          index: _original.index,
          name: _name,
          voiceEnabled: _voice,
          phrase: _phrase,
          triggersAlarm: _alarm,
          relayId: _relay,
          pulse: _pulse,
          delay: _delay,
          pulseOn: _on,
          pulseOff: _off,
          repeats: _repeats,
          autoStop: _stop,
        ),
      );
      if (mounted) Navigator.of(context).pop(config);
    });
  }

  Future<void> _voiceTest() => _run(() async {
    final played = await widget.controller.testDvrVoice(_original.index);
    if (mounted)
      setState(() {
        _failed = !played;
        _message = context.tr(
          played ? 'Voice test completed.' : 'Voice playback failed.',
        );
      });
  });

  Future<void> _alarmTest() async {
    final confirmed = await confirmAdminAction(
      context,
      title: 'Test the saved alarm rule?',
      description: 'This activates the saved relay and may sound the alarm.',
      action: 'Test alarm',
    );
    if (confirmed && mounted) {
      await _run(() async {
        await widget.controller.triggerDvrAlarm(_original.index);
        if (mounted)
          setState(() => _message = context.tr('Alarm test started.'));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final relays = widget.controller.relays;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Camera {0}', [_original.index + 1])),
      ),
      body: AdminAccess(
        controller: widget.controller,
        allowed: () => widget.controller.canManageDvr,
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextFormField(
                initialValue: _original.name,
                enabled: !_busy,
                maxLength: 64,
                decoration: InputDecoration(
                  labelText: context.tr('Camera name'),
                  counterText: '',
                ),
                validator:
                    (value) =>
                        value == null || value.trim().isEmpty
                            ? context.tr('Required')
                            : null,
                onSaved: (value) => _name = value!.trim(),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('Voice alerts')),
                value: _voice,
                onChanged:
                    _busy ? null : (value) => setState(() => _voice = value),
              ),
              TextFormField(
                initialValue: _original.phrase,
                enabled: !_busy,
                maxLength: 256,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: context.tr('Spoken fallback phrase'),
                ),
                validator:
                    (value) =>
                        (value ?? '').trimLeft().startsWith('-')
                            ? context.tr('Start the spoken phrase with a word.')
                            : null,
                onSaved: (value) => _phrase = (value ?? '').trim(),
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('Trigger relay on motion')),
                value: _alarm,
                onChanged:
                    _busy ? null : (value) => setState(() => _alarm = value),
              ),
              DropdownButtonFormField<int>(
                initialValue:
                    relays.any((relay) => relay.id == _relay) ? _relay : null,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: context.tr('Target relay'),
                ),
                items: [
                  for (final relay in relays)
                    DropdownMenuItem(
                      value: relay.id,
                      child: Text(context.appStrings.deviceLabel(relay.name)),
                    ),
                ],
                validator:
                    (value) => value == null ? context.tr('Required') : null,
                onChanged:
                    _busy ? null : (value) => setState(() => _relay = value!),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<bool>(
                initialValue: _pulse,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: context.tr('Relay pattern'),
                ),
                items: [
                  DropdownMenuItem(
                    value: false,
                    child: Text(context.tr('Continuous')),
                  ),
                  DropdownMenuItem(
                    value: true,
                    child: Text(context.tr('Pulse')),
                  ),
                ],
                onChanged:
                    _busy ? null : (value) => setState(() => _pulse = value!),
              ),
              const SizedBox(height: 12),
              DvrNumberField(
                label: 'Start delay (seconds)',
                initial: _original.delay,
                minimum: 0,
                maximum: 300,
                enabled: !_busy,
                onSaved: (value) => _delay = value.toDouble(),
              ),
              const SizedBox(height: 12),
              DvrNumberField(
                label: 'Auto-stop (seconds, 0 is manual)',
                initial: _original.autoStop,
                minimum: 0,
                maximum: 86400,
                enabled: !_busy,
                onSaved: (value) => _stop = value.toDouble(),
              ),
              Visibility(
                visible: _pulse,
                maintainState: true,
                child: Column(
                  children: [
                    const SizedBox(height: 12),
                    DvrNumberField(
                      label: 'Pulse on (seconds)',
                      initial: _original.pulseOn,
                      minimum: 0.05,
                      maximum: 3600,
                      enabled: _pulse && !_busy,
                      onSaved: (value) => _on = value.toDouble(),
                    ),
                    const SizedBox(height: 12),
                    DvrNumberField(
                      label: 'Pulse off (seconds)',
                      initial: _original.pulseOff,
                      minimum: 0.05,
                      maximum: 3600,
                      enabled: _pulse && !_busy,
                      onSaved: (value) => _off = value.toDouble(),
                    ),
                    const SizedBox(height: 12),
                    DvrNumberField(
                      label: 'Repeats (0 is until stopped)',
                      initial: _original.repeats,
                      minimum: 0,
                      maximum: 1000,
                      enabled: _pulse && !_busy,
                      onSaved: (value) => _repeats = value.toInt(),
                    ),
                  ],
                ),
              ),
              if (_message case final message?) ...[
                const SizedBox(height: 12),
                AdminStatus(message, isError: _failed),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: Text(context.tr('Save camera settings')),
              ),
              if (_busy) const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Text(context.tr('Tests use the saved camera settings.')),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _busy ? null : _voiceTest,
                    child: Text(context.tr('Test voice')),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _alarmTest,
                    child: Text(context.tr('Test alarm')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

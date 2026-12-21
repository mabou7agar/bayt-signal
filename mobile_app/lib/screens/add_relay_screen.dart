import 'package:flutter/material.dart';

import '../core/api_client.dart';
import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';

class AddRelayScreen extends StatefulWidget {
  const AddRelayScreen({super.key, required this.controller});

  final SystemController controller;

  @override
  State<AddRelayScreen> createState() => _AddRelayScreenState();
}

class _AddRelayScreenState extends State<AddRelayScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  late Future<GpioRelayOptions> _options = _load();
  int? _pin;
  bool? _activeLow;
  bool _busy = false;
  String? _error;

  Future<GpioRelayOptions> _load() async =>
      widget.controller.fetchRelayOptions();

  void _reloadPins() {
    final options = _load();
    setState(() {
      _options = options;
      _pin = null;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    final pin = _pin!;
    final confirmed = await confirmAdminAction(
      context,
      title: 'Add this relay?',
      description:
          'The controller will configure an output on the selected BCM pin. Check the pin and polarity on your installed relay module.',
      action: 'Add relay',
    );
    if (!mounted || !confirmed) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.addGpioRelay(
        GpioRelayDraft(_name.text.trim(), pin, _activeLow!),
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      final pinTaken = error is ApiException && error.statusCode == 409;
      setState(() {
        _error =
            pinTaken
                ? context.tr(
                  'This GPIO pin is no longer available. Choose another pin.',
                )
                : adminError(context, error);
      });
      if (pinTaken) _reloadPins();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Add relay'))),
    body: AdminAccess(
      controller: widget.controller,
      allowed: () => widget.controller.canAddRelay,
      child: AdminRequest<GpioRelayOptions>(
        future: _options,
        retry: _reloadPins,
        builder:
            (options) => Form(
              key: _form,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (!options.enabled)
                    AdminStatus(
                      context.tr(
                        'Approve the wired relay pins on the controller first.',
                      ),
                    )
                  else if (options.availablePins.isEmpty)
                    AdminStatus(
                      context.tr('No spare relay GPIO pins are available.'),
                    )
                  else ...[
                    TextFormField(
                      controller: _name,
                      enabled: !_busy,
                      maxLength: 48,
                      decoration: InputDecoration(
                        labelText: context.tr('Relay Name'),
                      ),
                      validator:
                          (text) =>
                              (text ?? '').trim().isEmpty
                                  ? context.tr('Required')
                                  : null,
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int>(
                      initialValue: _pin,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: context.tr('GPIO pin (BCM)'),
                      ),
                      items: [
                        for (final pin in options.availablePins)
                          DropdownMenuItem(
                            value: pin,
                            child: Text(context.tr('BCM {0}', [pin])),
                          ),
                      ],
                      onChanged:
                          _busy ? null : (pin) => setState(() => _pin = pin),
                      validator:
                          (pin) => pin == null ? context.tr('Required') : null,
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<bool>(
                      initialValue: _activeLow,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: context.tr('Relay input polarity'),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: true,
                          child: Text(context.tr('Active low')),
                        ),
                        DropdownMenuItem(
                          value: false,
                          child: Text(context.tr('Active high')),
                        ),
                      ],
                      onChanged:
                          _busy
                              ? null
                              : (polarity) =>
                                  setState(() => _activeLow = polarity),
                      validator:
                          (polarity) =>
                              polarity == null ? context.tr('Required') : null,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _save,
                      child: Text(context.tr(_busy ? 'Saving…' : 'Add relay')),
                    ),
                  ],
                  if (_error case final error?) ...[
                    const SizedBox(height: 12),
                    AdminStatus(error, isError: true),
                  ],
                  if (_busy) const LinearProgressIndicator(),
                ],
              ),
            ),
      ),
    ),
  );
}

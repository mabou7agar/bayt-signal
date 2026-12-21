import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../models/controller_admin_models.dart';
import '../models/system_models.dart';
import '../services/system_controller.dart';
import '../widgets/admin_controls.dart';
import 'invite_phone_screen.dart';

class PairedPhonesScreen extends StatefulWidget {
  const PairedPhonesScreen({super.key, required this.controller});

  final SystemController controller;

  @override
  State<PairedPhonesScreen> createState() => _PairedPhonesScreenState();
}

class _PairedPhonesScreenState extends State<PairedPhonesScreen> {
  late Future<List<PairedPhone>> _phones = _load();

  Future<List<PairedPhone>> _load() async =>
      widget.controller.fetchPairedPhones();

  void _reload() {
    if (!widget.controller.canManagePairedPhones) return;
    final phones = _load();
    setState(() {
      _phones = phones;
    });
  }

  Future<void> _open(PairedPhone phone) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder:
            (_) => _PhonePermissionsScreen(
              controller: widget.controller,
              phone: phone,
            ),
      ),
    );
    if (changed == true && mounted) _reload();
  }

  Future<void> _invite() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => InvitePhoneScreen(controller: widget.controller),
      ),
    );
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Paired phones')),
      actions: [
        IconButton(
          onPressed: widget.controller.canManagePairedPhones ? _invite : null,
          icon: const Icon(Icons.person_add_alt_1_outlined),
          tooltip: context.tr('Pair another phone'),
        ),
        IconButton(
          onPressed: _reload,
          icon: const Icon(Icons.refresh),
          tooltip: context.tr('Refresh'),
        ),
      ],
    ),
    body: AdminAccess(
      controller: widget.controller,
      allowed: () => widget.controller.canManagePairedPhones,
      child: AdminRequest<List<PairedPhone>>(
        future: _phones,
        retry: _reload,
        builder:
            (phones) => ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: phones.isEmpty ? 1 : phones.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (phones.isEmpty) {
                  return Text(
                    context.tr('Pair a phone on the controller display.'),
                  );
                }
                final phone = phones[index];
                return ListTile(
                  leading: const Icon(Icons.smartphone_outlined),
                  title: Text(_phoneName(context, phone)),
                  subtitle: Text(
                    phone.isCurrent
                        ? context.tr('{0} • This phone', [
                          context.tr(phone.access.label),
                        ])
                        : context.tr(phone.access.label),
                  ),
                  trailing: const Icon(Icons.navigate_next),
                  onTap: () => _open(phone),
                );
              },
            ),
      ),
    ),
  );
}

String _phoneName(BuildContext context, PairedPhone phone) {
  final name = phone.label.isNotEmpty ? phone.label : phone.registeredName;
  if (name != null && name.isNotEmpty) return name;
  return context.tr('Phone {0}', [phone.id.substring(0, 6)]);
}

class _PhonePermissionsScreen extends StatefulWidget {
  const _PhonePermissionsScreen({
    required this.controller,
    required this.phone,
  });

  final SystemController controller;
  final PairedPhone phone;

  @override
  State<_PhonePermissionsScreen> createState() =>
      _PhonePermissionsScreenState();
}

class _PhonePermissionsScreenState extends State<_PhonePermissionsScreen> {
  late final _name = TextEditingController(text: widget.phone.label);
  late String _role = widget.phone.access.role;
  late final _relays = {...widget.phone.access.relayIds};
  late final _sensors = {...widget.phone.access.sensorIds};
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() request) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await request();
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = adminError(context, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (widget.phone.isCurrent && _role != 'full') {
      final confirmed = await confirmAdminAction(
        context,
        title: 'Change this phone’s access?',
        description:
            'You will lose access to phone management and DVR settings on this phone.',
        action: 'Change access',
      );
      if (!confirmed || !mounted) return;
    }
    final grant = PhoneGrant(
      _name.text.trim(),
      PhoneAccess(
        _role,
        relayIds: _role == 'selected' ? _relays : const {},
        sensorIds: _role == 'selected' ? _sensors : const {},
      ),
    );
    await _run(() async {
      await widget.controller.savePhoneGrant(widget.phone.id, grant);
    });
  }

  Future<void> _forget() async {
    final confirmed = await confirmAdminAction(
      context,
      title: 'Forget this phone?',
      description:
          widget.phone.isCurrent
              ? 'This phone will disconnect. Use a new QR code to reconnect it.'
              : 'It will need a new QR code to connect again.',
      action: 'Forget phone',
    );
    if (confirmed && mounted)
      await _run(() => widget.controller.forgetPhone(widget.phone.id));
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      appBar: AppBar(title: Text(_phoneName(context, widget.phone))),
      body: AdminAccess(
        controller: controller,
        allowed: () => controller.canManagePairedPhones,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _name,
              enabled: !_busy,
              maxLength: 60,
              decoration: InputDecoration(labelText: context.tr('Phone name')),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _role,
              isExpanded: true,
              decoration: InputDecoration(labelText: context.tr('Access role')),
              items:
                  const ['view_only', 'selected', 'settings', 'full']
                      .map(
                        (role) => DropdownMenuItem(
                          value: role,
                          child: Text(context.tr(PhoneAccess(role).label)),
                        ),
                      )
                      .toList(),
              onChanged: _busy ? null : (role) => setState(() => _role = role!),
            ),
            if (_role == 'selected') ...[
              const SizedBox(height: 16),
              Text(
                context.tr('Devices this phone can control'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final relay in controller.relays)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.appStrings.deviceLabel(relay.name)),
                  subtitle: Text(
                    context.tr('Relay {0} • BCM {1}', [relay.id, relay.pin]),
                  ),
                  value: _relays.contains(relay.id),
                  onChanged:
                      _busy
                          ? null
                          : (value) => setState(() {
                            if (value == true) {
                              _relays.add(relay.id);
                            } else {
                              _relays.remove(relay.id);
                            }
                          }),
                ),
              for (final sensor in controller.sensors)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.appStrings.deviceLabel(sensor.name)),
                  subtitle: Text(context.tr('Sensor • BCM {0}', [sensor.pin])),
                  value: _sensors.contains(sensor.id),
                  onChanged:
                      _busy
                          ? null
                          : (value) => setState(() {
                            if (value == true) {
                              _sensors.add(sensor.id);
                            } else {
                              _sensors.remove(sensor.id);
                            }
                          }),
                ),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              AdminStatus(error, isError: true),
            ],
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(context.tr(_busy ? 'Saving…' : 'Save permissions')),
            ),
            TextButton(
              onPressed: _busy ? null : _forget,
              child: Text(
                context.tr('Forget phone'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

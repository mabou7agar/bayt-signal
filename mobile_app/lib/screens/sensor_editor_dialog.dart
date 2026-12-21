import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api_client.dart';
import '../core/app_strings.dart';
import '../models/sensor_management.dart';
import '../services/system_controller.dart';

String sensorManagementError(
    BuildContext context, Object error, String fallback) {
  final message = switch (error) {
    ApiException(statusCode: 404) =>
      'Sensor management is unavailable on the controller.',
    ApiException(statusCode: 409) => 'That GPIO pin is no longer available.',
    ApiException(statusCode: 422) =>
      'Check the sensor name and input settings.',
    ApiException(statusCode: 503) =>
      'The controller could not configure the GPIO input.',
    TimeoutException() =>
      'The controller took too long to respond. Check the sensor list before retrying.',
    _ => fallback,
  };
  return context.tr(message);
}

class SensorEditorDialog extends StatefulWidget {
  const SensorEditorDialog({super.key, required this.controller});

  final SystemController controller;

  @override
  State<SensorEditorDialog> createState() => _SensorEditorDialogState();
}

class _SensorEditorDialogState extends State<SensorEditorDialog> {
  static const _types = {
    'generic': 'Generic',
    'door': 'Door contact',
    'motion': 'Motion',
    'smoke_gas': 'Gas or smoke',
    'water': 'Water',
  };

  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  late Future<SensorManagementOptions> _options =
      widget.controller.fetchSensorOptions();
  int? _pin;
  String _type = 'generic';
  bool _activeHigh = false;
  bool _pullUp = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.addSensor(SensorInputConfig(
        name: _name.text.trim(),
        pin: _pin!,
        sensorType: _type,
        activeHigh: _activeHigh,
        pullUp: _pullUp,
      ));
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = sensorManagementError(context, error, 'Could not add sensor.');
        if (error is ApiException && error.statusCode == 409) {
          _pin = null;
          _options = widget.controller.fetchSensorOptions();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<SensorManagementOptions>(
      future: _options,
      builder: (context, snapshot) {
        final options = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final canAdd = options != null &&
            options.enabled &&
            options.availablePins.isNotEmpty;
        return AlertDialog(
          scrollable: true,
          title: Text(context.tr('Add sensor')),
          content: SizedBox(
            width: 360,
            child: canAdd
                ? _buildForm(options.availablePins)
                : _buildStatus(snapshot, options),
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
              child: Text(context.tr('Cancel')),
            ),
            if (snapshot.connectionState == ConnectionState.done &&
                snapshot.hasError)
              TextButton(
                onPressed: () => setState(() {
                  _options = widget.controller.fetchSensorOptions();
                }),
                child: Text(context.tr('Retry')),
              ),
            if (canAdd)
              FilledButton(
                onPressed: _saving ? null : _save,
                child:
                    Text(context.tr(_saving ? 'Adding sensor…' : 'Add sensor')),
              ),
          ],
        );
      },
    );
  }

  Widget _buildStatus(
    AsyncSnapshot<SensorManagementOptions> snapshot,
    SensorManagementOptions? options,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const LinearProgressIndicator();
    }
    if (snapshot.hasError) {
      return Text(sensorManagementError(
        context,
        snapshot.error!,
        'Could not load available GPIO pins.',
      ));
    }
    return Text(context.tr(options?.enabled == true
        ? 'No GPIO inputs are available.'
        : 'GPIO sensors are disabled on the controller.'));
  }

  Widget _buildForm(List<int> pins) {
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _name,
            enabled: !_saving,
            maxLength: 48,
            decoration: InputDecoration(labelText: context.tr('Sensor name')),
            validator: (value) {
              final length = (value ?? '').trim().runes.length;
              if (length == 0) return context.tr('Enter a sensor name.');
              if (length > 48) return context.tr('Use at most 48 characters.');
              return null;
            },
          ),
          DropdownButtonFormField<int>(
            value: _pin,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.tr('GPIO input')),
            items: [
              for (final pin in pins)
                DropdownMenuItem(
                    value: pin, child: Text(context.tr('BCM {0}', [pin]))),
            ],
            onChanged: _saving ? null : (pin) => setState(() => _pin = pin),
            validator: (pin) =>
                pin == null ? context.tr('Choose a GPIO input.') : null,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _type,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.tr('Sensor type')),
            items: [
              for (final type in _types.entries)
                DropdownMenuItem(
                    value: type.key, child: Text(context.tr(type.value))),
            ],
            onChanged: _saving ? null : (type) => setState(() => _type = type!),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<bool>(
            value: _activeHigh,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.tr('Trigger level')),
            items: [
              DropdownMenuItem(value: false, child: Text(context.tr('Low'))),
              DropdownMenuItem(value: true, child: Text(context.tr('High'))),
            ],
            onChanged:
                _saving ? null : (high) => setState(() => _activeHigh = high!),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('Use internal pull-up')),
            subtitle:
                Text(context.tr('Switch off to use the internal pull-down.')),
            value: _pullUp,
            onChanged:
                _saving ? null : (value) => setState(() => _pullUp = value),
          ),
          Text(context.tr('New sensors start disarmed.')),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
    );
  }
}

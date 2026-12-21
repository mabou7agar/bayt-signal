import 'package:flutter/material.dart';

import '../core/app_strings.dart';

class DvrNumberField extends StatelessWidget {
  const DvrNumberField({
    super.key,
    required this.label,
    required this.initial,
    required this.minimum,
    required this.maximum,
    required this.onSaved,
    this.enabled = true,
  });

  final String label;
  final num initial;
  final num minimum;
  final num maximum;
  final ValueChanged<num> onSaved;
  final bool enabled;

  num? _parse(String? input) {
    final normalized = (input ?? '').trim().replaceAllMapped(
      RegExp(r'[٠-٩۰-۹٫]'),
      (match) {
        final code = match[0]!.codeUnitAt(0);
        if (code == 0x66b) return '.';
        return (code >= 0x6f0 ? code - 0x6f0 : code - 0x660).toString();
      },
    );
    return initial is int
        ? int.tryParse(normalized)
        : double.tryParse(normalized.replaceAll(RegExp(r'[,،]'), '.'));
  }

  @override
  Widget build(BuildContext context) => TextFormField(
    enabled: enabled,
    initialValue: '$initial',
    textDirection: TextDirection.ltr,
    keyboardType: TextInputType.numberWithOptions(decimal: initial is! int),
    decoration: InputDecoration(labelText: context.tr(label)),
    validator: (value) {
      if (!enabled) return null;
      final number = _parse(value);
      if (number == null ||
          !number.isFinite ||
          number < minimum ||
          number > maximum) {
        return context.tr('Enter a value from {0} to {1}.', [minimum, maximum]);
      }
      return null;
    },
    onSaved: (value) {
      if (enabled) onSaved(_parse(value)!);
    },
  );
}

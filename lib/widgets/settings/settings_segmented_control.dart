import 'package:flutter/material.dart';
import '../shared/app_choice_group.dart';

/// Compact segmented control used by settings choices.
class SettingsSegmentedControl<T> extends StatelessWidget {
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  const SettingsSegmentedControl({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) =>
      AppChoiceGroup<T>(value: value, options: options, onChanged: onChanged);
}

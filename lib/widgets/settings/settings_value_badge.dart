import 'package:flutter/material.dart';
import '../shared/app_surface.dart';

enum SettingsValueBadgeTone {
  neutral,
  active,
  success,
  warning,
}

/// Lightweight badge for current values, counts, and compact status labels.
class SettingsValueBadge extends StatelessWidget {
  const SettingsValueBadge({
    super.key,
    required this.label,
    this.tone = SettingsValueBadgeTone.neutral,
  });

  final String label;
  final SettingsValueBadgeTone tone;

  @override
  Widget build(BuildContext context) => AppBadge(
      label: label,
      tone: switch (tone) {
        SettingsValueBadgeTone.neutral => AppBadgeTone.neutral,
        SettingsValueBadgeTone.active => AppBadgeTone.active,
        SettingsValueBadgeTone.success => AppBadgeTone.success,
        SettingsValueBadgeTone.warning => AppBadgeTone.warning,
      });
}

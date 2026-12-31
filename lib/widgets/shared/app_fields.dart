import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';

/// Shared text field shell for compact configuration forms.
class AppTextInputField extends StatelessWidget {
  const AppTextInputField({
    super.key,
    required this.label,
    required this.hintText,
    required this.controller,
    this.inputKey,
    this.focusNode,
    this.validator,
    this.onChanged,
    this.onFieldSubmitted,
    this.keyboardType,
    this.textInputAction,
    this.obscureText = false,
    this.enabled = true,
    this.errorText,
  });

  final String label;
  final String hintText;
  final TextEditingController controller;
  final Key? inputKey;
  final FocusNode? focusNode;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onFieldSubmitted;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final String? errorText;

  /// Conceals credentials and disables keyboard suggestions for this field.
  final bool obscureText;

  /// Locks editing while the submitted value is being saved.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return AppField(
        label: label,
        child: TextFormField(
            key: inputKey,
            controller: controller,
            focusNode: focusNode,
            validator: validator,
            onChanged: onChanged,
            onFieldSubmitted: onFieldSubmitted,
            keyboardType: keyboardType,
            textInputAction: textInputAction,
            obscureText: obscureText,
            enabled: enabled,
            autocorrect: !obscureText,
            enableSuggestions: !obscureText,
            style: context.uiType(14),
            decoration: InputDecoration(
                hintText: hintText, errorText: errorText, errorMaxLines: 4)));
  }
}

/// Shared picker shell that mirrors the input field skeleton.
class AppSelectField extends StatelessWidget {
  const AppSelectField({
    super.key,
    required this.label,
    required this.placeholder,
    required this.onTap,
    this.valueText,
    this.enabled = true,
  });

  final String label;
  final String placeholder;
  final VoidCallback onTap;
  final String? valueText;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final hasValue = (valueText ?? '').trim().isNotEmpty;
    final radius = BorderRadius.circular(spec.core.radius.md);
    return AppField(
        label: label,
        child: Semantics(
            button: true,
            enabled: enabled,
            child: AppPressFeedback(
                enabled: enabled,
                pressedScale: 1,
                shape: RoundedRectangleBorder(borderRadius: radius),
                child: Material(
                    color: spec.paper,
                    borderRadius: radius,
                    child: InkWell(
                      onTap: enabled ? onTap : null,
                      borderRadius: radius,
                      highlightColor: Colors.transparent,
                      child: InputDecorator(
                          decoration: InputDecoration(
                              filled: false,
                              enabled: enabled,
                              suffixIcon: const AppIcon(
                                  LucideIcons.chevronDown,
                                  size: AppIconSize.sm)),
                          child: Text(hasValue ? valueText! : placeholder,
                              overflow: TextOverflow.ellipsis,
                              style: context.uiType(14,
                                  color: !enabled
                                      ? Theme.of(context).disabledColor
                                      : hasValue
                                          ? spec.primaryText
                                          : spec.semantic.text.tertiary))),
                    )))));
  }
}

/// Stable external label for form controls, announced with the input once.
class AppField extends StatelessWidget {
  const AppField({super.key, required this.label, required this.child});

  /// Single visible and accessible name for the field.
  final String label;

  /// Input without a duplicate decoration label.
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: context.appThemeSpec.core.spacing.xs,
          children: [
            ExcludeSemantics(
              child: Text(label,
                  style: context.uiType(14, weight: FontWeight.w500)),
            ),
            Semantics(label: label, child: child)
          ]);
}

/// Multiline editor for an existing, caller-owned draft. Keeps selection,
/// composition and focus when validation or saving changes the decoration.
class AppTextArea extends StatelessWidget {
  const AppTextArea({
    super.key,
    required this.label,
    required this.controller,
    this.inputKey,
    this.focusNode,
    this.minLines = 3,
    this.maxLines = 8,
    this.maxLength,
    this.readOnly = false,
    this.hintText,
    this.helperText,
    this.errorText,
    this.onChanged,
  }) : assert(minLines > 0 && maxLines >= minLines);

  /// Label above the editor.
  final String label;

  /// Owned and disposed by the surrounding form.
  final TextEditingController controller;

  /// Identity of the native text control for tests and focus lookup.
  final Key? inputKey;

  /// Optional focus restored by the caller after an auxiliary picker.
  final FocusNode? focusNode;

  /// Initial number of visible lines.
  final int minLines;

  /// Lines before internal scrolling starts.
  final int maxLines;

  /// Optional character limit and counter.
  final int? maxLength;

  /// Allow selection but lock changes during a save.
  final bool readOnly;

  /// Example shown while the draft is empty.
  final String? hintText;

  /// Persistent guidance unless an error takes its place.
  final String? helperText;

  /// Validation message provided by the form.
  final String? errorText;

  /// Notifies the owner of edits only.
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => AppField(
        label: label,
        child: TextField(
          key: inputKey,
          controller: controller,
          focusNode: focusNode,
          readOnly: readOnly,
          minLines: minLines,
          maxLines: maxLines,
          maxLength: maxLength,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          style: context.uiType(15).copyWith(height: 1.5),
          decoration: InputDecoration(
            hintText: hintText,
            helperText: helperText,
            helperMaxLines: 3,
            errorText: errorText,
            errorMaxLines: 4,
          ),
          onChanged: onChanged,
        ),
      );
}

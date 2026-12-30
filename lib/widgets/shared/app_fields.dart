import 'package:flutter/material.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';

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
    return _Field(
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
    return _Field(
        label: label,
        child: Semantics(
            button: true,
            enabled: enabled,
            child: Material(
                color: spec.paper,
                borderRadius: radius,
                child: InkWell(
                  onTap: enabled ? onTap : null,
                  borderRadius: radius,
                  child: InputDecorator(
                      decoration: InputDecoration(
                          filled: false,
                          enabled: enabled,
                          suffixIcon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 18)),
                      child: Text(hasValue ? valueText! : placeholder,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiType(14,
                              color: !enabled
                                  ? Theme.of(context).disabledColor
                                  : hasValue
                                      ? spec.primaryText
                                      : spec.semantic.text.tertiary))),
                ))));
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.child});
  final String label;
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

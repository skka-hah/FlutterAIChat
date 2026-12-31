import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/llm/llm_provider_model.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';

/// Show inline search for catalogs longer than a short phone list.
const modelSearchThreshold = 8;

/// Search only the local display name and upstream ID, without changing order.
bool matchesModel(LlmProviderModel model, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  final haystack = '${model.displayName} ${model.id}'.toLowerCase();
  return needle.split(RegExp(r'\s+')).every(haystack.contains);
}

/// A local catalog filter. Typing never selects a model or sends a query.
class ModelSearchField extends AppSearchField {
  const ModelSearchField(
      {super.key, required super.onChanged, super.controller})
      : super(hintText: '搜索模型名称或 ID');
}

/// A clearable search field for a local catalog.
class AppSearchField extends StatefulWidget {
  const AppSearchField(
      {super.key,
      required this.hintText,
      required this.onChanged,
      this.controller,
      this.focusNode,
      this.inputKey,
      this.clearKey});

  /// Optional key for targeting the underlying editor.
  final Key? inputKey;

  /// Optional key for the clear action when text is present.
  final Key? clearKey;

  /// Describes the fields matched by the catalog.
  final String hintText;

  /// Optional caller-owned input, for catalogs whose search field can remount.
  final TextEditingController? controller;

  /// Allows a directory to restore search focus after opening a detail.
  final FocusNode? focusNode;

  /// Called on input and on explicit clear.
  final ValueChanged<String> onChanged;

  @override
  State<AppSearchField> createState() => _AppSearchFieldState();
}

class _AppSearchFieldState extends State<AppSearchField> {
  TextEditingController? _localController;

  @override
  void dispose() {
    _localController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller =
        widget.controller ?? (_localController ??= TextEditingController());
    final spec = context.appThemeSpec;
    final border = OutlineInputBorder(
      borderSide: BorderSide.none,
      borderRadius: BorderRadius.circular(spec.core.radius.md),
    );
    return TextField(
      key: widget.inputKey,
      controller: controller,
      focusNode: widget.focusNode,
      onChanged: widget.onChanged,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: TextInputAction.search,
      style: context.uiType(14),
      decoration: InputDecoration(
        hintText: widget.hintText,
        filled: true,
        isDense: true,
        fillColor: spec.structuredSurface,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: spec.semantic.interaction.focus),
        ),
        contentPadding: EdgeInsets.symmetric(vertical: spec.core.spacing.sm),
        prefixIconConstraints:
            const BoxConstraints.tightFor(width: 44, height: 44),
        prefixIcon:
            AppIcon(LucideIcons.search, size: AppIconSize.sm, color: spec.secondaryText),
        suffixIconConstraints:
            const BoxConstraints.tightFor(width: 44, height: 44),
        suffixIcon: ValueListenableBuilder(
          valueListenable: controller,
          builder: (context, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  key: widget.clearKey,
                  tooltip: '清除搜索',
                  icon: const AppIcon(LucideIcons.x, size: AppIconSize.sm),
                  onPressed: () {
                    controller.clear();
                    widget.onChanged('');
                  },
                ),
        ),
      ),
    );
  }
}

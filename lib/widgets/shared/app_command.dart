import 'package:flutter/material.dart';

import 'app_menu.dart';

/// Anchored command suggestions, with the editor retaining focus and its cursor.
/// The host owns filtering, editing, keyboard handling and dismissal.
class AppCommand<T extends Object> extends StatelessWidget {
  const AppCommand({
    super.key,
    required this.semanticLabel,
    required this.anchorBuilder,
    required this.items,
    required this.onSelected,
    required this.onDismiss,
  });

  /// Accessible title for the suggestion list.
  final String semanticLabel;

  /// Current bounds of the editor in overlay coordinates.
  final ValueGetter<Rect> anchorBuilder;

  /// The filtered rows, keyed by a unique value or an explicit item key.
  final List<AppMenuItem<T>> items;

  /// Reports an explicit choice. The host decides how to update its draft.
  final ValueChanged<T> onSelected;

  /// Outside taps close this list without activating anything underneath.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: onDismiss,
        ),
        AppMenuPanel(
          anchorBuilder: anchorBuilder,
          preferredWidth: MediaQuery.sizeOf(context).width < 700 ? 300 : 340,
          child: TextFieldTapRegion(
            child: ExcludeFocus(
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                label: semanticLabel,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final item in items)
                    AppMenuRow(
                      key: item.key ?? ValueKey(item.value),
                      icon: item.icon,
                      label: item.label,
                      description: item.description,
                      destructive: item.destructive,
                      onTap: item.enabled ? () => onSelected(item.value) : null,
                    ),
                ]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

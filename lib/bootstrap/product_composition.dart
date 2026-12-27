import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Optional settings supplied only by the selected entry point.
final productSettingsProvider = Provider<WidgetBuilder?>((ref) => null);

/// Product identity is fixed by the entry point, never by a stored preference.
final isLabsProductProvider = Provider<bool>((ref) => false);

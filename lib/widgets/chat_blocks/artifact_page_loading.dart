import 'package:flutter/material.dart';
import 'artifact_authoring_loading.dart';

/// Stable inline reservation before the first readable WebView frame.
class ArtifactPageLoading extends StatelessWidget {
  const ArtifactPageLoading(
      {super.key,
      required this.height,
      required this.generating,
      this.lastProgressAt});
  static const initialHeight = 196.0;
  final double height;
  final bool generating;

  /// Last actual content delta, rather than view rebuild time.
  final DateTime? lastProgressAt;
  @override
  Widget build(BuildContext context) => SizedBox(
        key: const Key('artifact-interactive-placeholder'),
        width: double.infinity,
        height: height,
        child: Align(
            alignment: Alignment.topCenter,
            child: ArtifactAuthoringLoading(
                opening: !generating, lastProgressAt: lastProgressAt)),
      );
}

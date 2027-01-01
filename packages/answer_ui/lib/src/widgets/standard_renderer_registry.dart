import 'action_control_renderers.dart';
import 'chart_diagram_renderers.dart';
import 'display_comparison_renderers.dart';
import 'geo_renderers.dart';
import 'primitive_renderers.dart';
import 'renderer_context.dart';

/// Builds the full native renderer registry matching [standardAnswerUiCatalog].
AnswerUiRendererRegistry buildStandardRendererRegistry() {
  return AnswerUiRendererRegistry({
    ...buildPrimitiveRenderers(),
    ...buildDisplayComparisonRenderers(),
    ...buildActionControlRenderers(),
    ...buildChartDiagramRenderers(),
    ...buildGeoRenderers(),
  });
}

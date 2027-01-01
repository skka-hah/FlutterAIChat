import 'component_spec.dart';

/// Shared token enums guarding visual consistency across themes & accessibility.
abstract final class UiStyleTokens {
  static const surfaces = <String>['plain', 'subtle', 'tinted', 'outlined'];
  static const tones = <String>[
    'default',
    'muted',
    'accent',
    'positive',
    'warning',
    'danger',
    'tip',
  ];
  static const spacings = <String>['none', 'xs', 'sm', 'md', 'lg'];
  static const radii = <String>['none', 'sm', 'md', 'lg'];
  static const alignments = <String>['start', 'center', 'end', 'stretch'];
  static const photoAspects = <String>['16:9', '4:3', '1:1', '3:4'];
  static const buttonVariants = <String>['primary', 'secondary', 'quiet'];
  static const mapHeights = <String>['compact', 'standard', 'tall'];
}

/// Built-in catalog combining Layer A semantic components, Layer B composable
/// primitives, and Layer C visualization embedding.
final UiComponentCatalog standardAnswerUiCatalog = UiComponentCatalog(const [
  // ── Layer B: Layout Primitives ───────────────────────────────────────────
  UiComponentSpec(
    name: 'Stack',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Vertical stack of child nodes',
    summaryZh: '纵向排列子节点',
    props: [
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(
        name: 'gap',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'md',
      ),
      UiPropSpec(
        name: 'align',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.alignments,
        defaultValue: 'stretch',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Row',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Horizontal responsive row (wraps gracefully on narrow screens)',
    summaryZh: '横向排列，窄屏自动折行',
    props: [
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(
        name: 'gap',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'sm',
      ),
      UiPropSpec(
        name: 'align',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.alignments,
        defaultValue: 'start',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Grid',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Responsive multi-column grid (1-4 columns)',
    summaryZh: '自适应多列网格（1-4列）',
    props: [
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(
        name: 'columns',
        kind: UiPropKind.number,
        defaultValue: 2,
        hint: '1..4',
      ),
      UiPropSpec(
        name: 'gap',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'sm',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Box',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Flexible styled container using semantic surface & tone tokens',
    summaryZh: '受控样式容器，自由组合版面',
    props: [
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(
        name: 'surface',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.surfaces,
        defaultValue: 'subtle',
      ),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
      UiPropSpec(
        name: 'padding',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'md',
      ),
      UiPropSpec(
        name: 'gap',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'sm',
      ),
      UiPropSpec(
        name: 'radius',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.radii,
        defaultValue: 'md',
      ),
      UiPropSpec(name: 'flex', kind: UiPropKind.number),
    ],
  ),
  UiComponentSpec(
    name: 'Divider',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Subtle horizontal rule',
    summaryZh: '细分隔线',
    props: [],
  ),
  UiComponentSpec(
    name: 'Spacer',
    tier: UiComponentTier.primitive,
    category: 'layout',
    summaryEn: 'Vertical whitespace',
    summaryZh: '留白间距',
    props: [
      UiPropSpec(
        name: 'size',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.spacings,
        defaultValue: 'sm',
      ),
    ],
  ),

  // ── Layer B: Atomic Content Primitives ───────────────────────────────────
  UiComponentSpec(
    name: 'Title',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Section or card heading',
    summaryZh: '标题文字',
    props: [
      UiPropSpec(name: 'text', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'level',
        kind: UiPropKind.number,
        defaultValue: 2,
        hint: '1|2|3',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Text',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Body text with optional semantic tone and tabular numbers',
    summaryZh: '正文文本，支持语义色调与等宽数字',
    props: [
      UiPropSpec(name: 'text', kind: UiPropKind.anyScalar, required: true),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
      UiPropSpec(
        name: 'weight',
        kind: UiPropKind.enumValue,
        allowedValues: ['regular', 'medium', 'semibold'],
        defaultValue: 'regular',
      ),
      UiPropSpec(name: 'tabular', kind: UiPropKind.boolean, defaultValue: false),
    ],
  ),
  UiComponentSpec(
    name: 'Caption',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Secondary caption or footnote text',
    summaryZh: '次级说明文字',
    props: [
      UiPropSpec(name: 'text', kind: UiPropKind.anyScalar, required: true),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'muted',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Badge',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Compact semantic status or category pill',
    summaryZh: '紧凑状态/分类标签',
    props: [
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Icon',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Offline semantic icon from host Lucide subset',
    summaryZh: '内置语义图标',
    props: [
      UiPropSpec(name: 'name', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
      UiPropSpec(name: 'size', kind: UiPropKind.number, defaultValue: 18),
    ],
  ),
  UiComponentSpec(
    name: 'Photo',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Verified photo from this turn by exact photoId',
    summaryZh: '引用本轮已校验的 photoId 照片',
    props: [
      UiPropSpec(name: 'id', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'caption', kind: UiPropKind.string),
      UiPropSpec(
        name: 'aspect',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.photoAspects,
        defaultValue: '16:9',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Sparkline',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Compact inline trend sparkline',
    summaryZh: '紧凑迷你趋势线',
    props: [
      UiPropSpec(
        name: 'values',
        kind: UiPropKind.list,
        required: true,
        hint: '[num,...]',
      ),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'accent',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Markdown',
    tier: UiComponentTier.primitive,
    category: 'content',
    summaryEn: 'Formatted Markdown prose block inside a UI container',
    summaryZh: '内嵌 Markdown 文本段落',
    props: [
      UiPropSpec(name: 'text', kind: UiPropKind.string, required: true),
    ],
  ),

  // ── Layer A: Semantic Display & Media ────────────────────────────────────
  UiComponentSpec(
    name: 'Card',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Structured surface grouping related content with optional header',
    summaryZh: '带标题/标签的分组卡片',
    props: [
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(name: 'subtitle', kind: UiPropKind.string),
      UiPropSpec(name: 'badge', kind: UiPropKind.string),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'MediaCard',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Rich entity card combining verified photoId, badge, specs, and summary',
    summaryZh: '图文实体卡片（支持 photoId 配图、标签、规格与摘要）',
    props: [
      UiPropSpec(name: 'title', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'photo', kind: UiPropKind.string, hint: 'photoId'),
      UiPropSpec(name: 'subtitle', kind: UiPropKind.string),
      UiPropSpec(name: 'badge', kind: UiPropKind.string),
      UiPropSpec(name: 'summary', kind: UiPropKind.string),
      UiPropSpec(
        name: 'specs',
        kind: UiPropKind.list,
        hint: '[[k,v],...]',
      ),
      UiPropSpec(name: 'actions', kind: UiPropKind.nodeList),
    ],
  ),
  UiComponentSpec(
    name: 'Carousel',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Horizontally scrollable card deck for options or gallery items',
    summaryZh: '横向滑动卡片流',
    props: [
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
    ],
  ),
  UiComponentSpec(
    name: 'PhotoGallery',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Multi-photo grid/strip using verified photoIds with tap-to-zoom',
    summaryZh: '多图画廊（仅限本轮 photoId）',
    props: [
      UiPropSpec(
        name: 'photos',
        kind: UiPropKind.list,
        required: true,
        hint: '[[photoId,caption],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Callout',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Highlighted takeaway, tip, or caution banner',
    summaryZh: '高亮结论、提示或风险提醒',
    props: [
      UiPropSpec(name: 'title', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'body', kind: UiPropKind.anyScalar, required: true),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'tip',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'KeyValue',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Compact specification list of label-value pairs',
    summaryZh: '紧凑键值规格列表',
    props: [
      UiPropSpec(
        name: 'items',
        kind: UiPropKind.list,
        required: true,
        hint: '[[k,v],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Metric',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Prominent KPI readout supporting reactive formulas',
    summaryZh: '核心数值指标（支持公式联动）',
    props: [
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'value', kind: UiPropKind.anyScalar, required: true),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
      UiPropSpec(name: 'delta', kind: UiPropKind.string),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'default',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Progress',
    tier: UiComponentTier.semantic,
    category: 'display',
    summaryEn: 'Progress bar with fraction and percentage readout',
    summaryZh: '进度条与占比读数',
    props: [
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'value', kind: UiPropKind.number, required: true),
      UiPropSpec(name: 'max', kind: UiPropKind.number, required: true),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
      UiPropSpec(
        name: 'tone',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.tones,
        defaultValue: 'accent',
      ),
    ],
  ),

  // ── Layer A: Comparison & Tables ─────────────────────────────────────────
  UiComponentSpec(
    name: 'CompareView',
    tier: UiComponentTier.semantic,
    category: 'comparison',
    summaryEn: 'Mobile-friendly side-by-side option comparison cards',
    summaryZh: '移动端友好的多方案对比视图',
    props: [
      UiPropSpec(
        name: 'items',
        kind: UiPropKind.list,
        required: true,
        hint: '[{title,badge?,photo?,specs:[[k,v]],pros?,cons?},...]',
      ),
      UiPropSpec(name: 'highlight', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'DataTable',
    tier: UiComponentTier.semantic,
    category: 'comparison',
    summaryEn: 'Sortable native data table with header sort and clean narrow-screen scroll',
    summaryZh: '支持点击表头排序的原生数据表',
    props: [
      UiPropSpec(
        name: 'columns',
        kind: UiPropKind.list,
        required: true,
        hint: '[col,...]',
      ),
      UiPropSpec(
        name: 'rows',
        kind: UiPropKind.list,
        required: true,
        hint: '[[v1,v2,...],...]',
      ),
      UiPropSpec(name: 'sortable', kind: UiPropKind.boolean, defaultValue: true),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
    ],
  ),

  // ── Layer A: Action & Learning ───────────────────────────────────────────
  UiComponentSpec(
    name: 'Checklist',
    tier: UiComponentTier.semantic,
    category: 'action',
    summaryEn: 'Interactive checkable list tracking completion count',
    summaryZh: '可勾选清单，自动统计完成进度',
    props: [
      UiPropSpec(
        name: 'items',
        kind: UiPropKind.list,
        required: true,
        hint: '[label|[label,detail?,done?],...]',
      ),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding),
    ],
  ),
  UiComponentSpec(
    name: 'Accordion',
    tier: UiComponentTier.semantic,
    category: 'action',
    summaryEn: 'Collapsible disclosure sections for secondary details',
    summaryZh: '按需展开的折叠详情列表',
    props: [
      UiPropSpec(
        name: 'items',
        kind: UiPropKind.list,
        required: true,
        hint: '[[title,bodyOrNode],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Tabs',
    tier: UiComponentTier.semantic,
    category: 'action',
    summaryEn: 'Peer view switcher keeping each tab child mounted cleanly',
    summaryZh: '同级视图选项卡切换',
    props: [
      UiPropSpec(
        name: 'labels',
        kind: UiPropKind.list,
        required: true,
        hint: '[label,...]',
      ),
      UiPropSpec(name: 'children', kind: UiPropKind.nodeList, required: true),
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding),
    ],
  ),
  UiComponentSpec(
    name: 'Quiz',
    tier: UiComponentTier.semantic,
    category: 'action',
    summaryEn: 'Single-choice practice question with immediate explanation',
    summaryZh: '互动单选测验与即时解析',
    props: [
      UiPropSpec(name: 'question', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'options',
        kind: UiPropKind.list,
        required: true,
        hint: '[option,...]',
      ),
      UiPropSpec(
        name: 'answer',
        kind: UiPropKind.number,
        required: true,
        hint: '0-based index',
      ),
      UiPropSpec(name: 'explanation', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'Flashcard',
    tier: UiComponentTier.semantic,
    category: 'action',
    summaryEn: 'Tap-to-flip study card with front prompt and back answer',
    summaryZh: '点击翻转的学习记忆卡',
    props: [
      UiPropSpec(name: 'front', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'back', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'hint', kind: UiPropKind.string),
    ],
  ),

  // ── Layer A: Charts & Diagrams ───────────────────────────────────────────
  UiComponentSpec(
    name: 'BarChart',
    tier: UiComponentTier.semantic,
    category: 'charts',
    summaryEn: 'Interactive horizontal bar comparison chart',
    summaryZh: '交互式横向条形对比图',
    props: [
      UiPropSpec(
        name: 'data',
        kind: UiPropKind.list,
        required: true,
        hint: '[[label,num],...]',
      ),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'LineChart',
    tier: UiComponentTier.semantic,
    category: 'charts',
    summaryEn: 'Interactive trend chart for evenly spaced series with scrub readout',
    summaryZh: '交互式等间隔趋势折线图',
    props: [
      UiPropSpec(
        name: 'data',
        kind: UiPropKind.list,
        required: true,
        hint: '[[label,num],...]',
      ),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
      UiPropSpec(name: 'baseline', kind: UiPropKind.number),
    ],
  ),
  UiComponentSpec(
    name: 'DonutChart',
    tier: UiComponentTier.semantic,
    category: 'charts',
    summaryEn: 'Part-to-whole ring chart (up to 6 slices)',
    summaryZh: '占比环形图（最多6项）',
    props: [
      UiPropSpec(
        name: 'data',
        kind: UiPropKind.list,
        required: true,
        hint: '[[label,num],...]',
      ),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'Timeline',
    tier: UiComponentTier.semantic,
    category: 'charts',
    summaryEn: 'Chronological schedule, itinerary, or milestone list',
    summaryZh: '时间线（行程/里程碑/步骤）',
    props: [
      UiPropSpec(
        name: 'items',
        kind: UiPropKind.list,
        required: true,
        hint: '[[time,title,detail?],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Flowchart',
    tier: UiComponentTier.semantic,
    category: 'charts',
    summaryEn: 'Sequential and parallel workflow diagram',
    summaryZh: '串行/并行流程图',
    props: [
      UiPropSpec(
        name: 'steps',
        kind: UiPropKind.list,
        required: true,
        hint: '[step|[parallel1,parallel2],...]',
      ),
    ],
  ),

  // ── Layer A: Maps & Places ──────────────────────────────────────────────
  UiComponentSpec(
    name: 'MapView',
    tier: UiComponentTier.semantic,
    category: 'geo',
    summaryEn:
        'Interactive multi-place and route map with offline vector canvas and ordered stop fallback',
    summaryZh: '交互式多地点与分日路线地图视图（支持离线矢量画布与站点列表降级）',
    props: [
      UiPropSpec(
        name: 'places',
        kind: UiPropKind.list,
        required: true,
        hint: '[placeId|{id?,title?,day?,tag?,address?,note?},...]',
      ),
      UiPropSpec(
        name: 'routes',
        kind: UiPropKind.list,
        hint: '[routeId|{id?,label?,day?,mode?,stops?},...]',
      ),
      UiPropSpec(name: 'day', kind: UiPropKind.anyScalar),
      UiPropSpec(name: 'selected', kind: UiPropKind.stateBinding),
      UiPropSpec(name: 'title', kind: UiPropKind.string),
      UiPropSpec(
        name: 'height',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.mapHeights,
        defaultValue: 'standard',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'PlaceCard',
    tier: UiComponentTier.semantic,
    category: 'geo',
    summaryEn:
        'Place detail card with verified placeId/photoId binding and explicit navigation actions',
    summaryZh: '地点实体卡片（支持本轮 placeId/photoId 绑定与一键导航动作）',
    props: [
      UiPropSpec(name: 'title', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'place', kind: UiPropKind.string, hint: 'placeId'),
      UiPropSpec(name: 'address', kind: UiPropKind.string),
      UiPropSpec(name: 'category', kind: UiPropKind.string),
      UiPropSpec(
        name: 'meta',
        kind: UiPropKind.list,
        hint: '[[k,v],...]',
      ),
      UiPropSpec(name: 'photo', kind: UiPropKind.string, hint: 'photoId'),
      UiPropSpec(name: 'summary', kind: UiPropKind.string),
      UiPropSpec(name: 'actions', kind: UiPropKind.nodeList),
    ],
  ),

  // ── Layer A: Interactive Controls ────────────────────────────────────────
  UiComponentSpec(
    name: 'Slider',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn: r'Continuous range or discrete sample slider bound to $state',
    summaryZh: r'绑定 $state 的连续或离散滑块',
    props: [
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding, required: true),
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'min', kind: UiPropKind.number),
      UiPropSpec(name: 'max', kind: UiPropKind.number),
      UiPropSpec(name: 'step', kind: UiPropKind.number),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
      UiPropSpec(
        name: 'samples',
        kind: UiPropKind.list,
        hint: '[[label,num],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Segmented',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn: r'Compact single-select choice group bound to $state',
    summaryZh: r'绑定 $state 的单选分段控件',
    props: [
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding, required: true),
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'options',
        kind: UiPropKind.list,
        required: true,
        hint: '[[label,value],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'Toggle',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn: r'Boolean switch bound to $state',
    summaryZh: r'绑定 $state 的布尔开关',
    props: [
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding, required: true),
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'subtitle', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'NumberInput',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn: r'Numeric stepper/input bound to $state',
    summaryZh: r'绑定 $state 的数字输入/步进框',
    props: [
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding, required: true),
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'min', kind: UiPropKind.number),
      UiPropSpec(name: 'max', kind: UiPropKind.number),
      UiPropSpec(name: 'step', kind: UiPropKind.number, defaultValue: 1),
      UiPropSpec(name: 'unit', kind: UiPropKind.string),
    ],
  ),
  UiComponentSpec(
    name: 'Select',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn: r'Dropdown selector bound to $state for longer option lists',
    summaryZh: r'绑定 $state 的下拉选择器',
    props: [
      UiPropSpec(name: 'state', kind: UiPropKind.stateBinding, required: true),
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(
        name: 'options',
        kind: UiPropKind.list,
        required: true,
        hint: '[[label,value],...]',
      ),
    ],
  ),
  UiComponentSpec(
    name: 'ActionButton',
    tier: UiComponentTier.semantic,
    category: 'controls',
    summaryEn:
        'Explicit button invoking @Set, @Toggle, @Copy, @Draft, @Navigate, or @OpenPlace',
    summaryZh: '触发 @Set/@Toggle/@Copy/@Draft/@Navigate/@OpenPlace 的显式按钮',
    props: [
      UiPropSpec(name: 'label', kind: UiPropKind.string, required: true),
      UiPropSpec(name: 'action', kind: UiPropKind.action, required: true),
      UiPropSpec(
        name: 'variant',
        kind: UiPropKind.enumValue,
        allowedValues: UiStyleTokens.buttonVariants,
        defaultValue: 'secondary',
      ),
      UiPropSpec(name: 'icon', kind: UiPropKind.string),
    ],
  ),

  // ── Layer C: Escape Hatch ────────────────────────────────────────────────
  UiComponentSpec(
    name: 'EmbedVisualization',
    tier: UiComponentTier.escapeHatch,
    category: 'escape',
    summaryEn: 'Embed a turn-verified create_visualization artifact inline',
    summaryZh: '内嵌本轮已生成的 create_visualization 图解',
    props: [
      UiPropSpec(
        name: 'id',
        kind: UiPropKind.string,
        required: true,
        hint: 'artifactId',
      ),
      UiPropSpec(name: 'caption', kind: UiPropKind.string),
    ],
  ),
]);

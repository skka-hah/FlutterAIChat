import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_inspection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';

bool _hasNode() {
  try {
    final result = Process.runSync('node', const ['--version']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Map<String, dynamic> _runNodeJson(String script) {
  final result = Process.runSync(
    'node',
    ['-e', script],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (result.exitCode != 0) {
    fail(
      'Node script failed (exit ${result.exitCode}):\n'
      'STDOUT:\n${result.stdout}\nSTDERR:\n${result.stderr}',
    );
  }
  return jsonDecode((result.stdout as String).trim()) as Map<String, dynamic>;
}

void main() {
  group('ApplicationInspectionReport serialization and formatting', () {
    test('round-trips fromJson/toJson and formats structured diagnostics', () {
      final raw = <String, dynamic>{
        'viewportWidth': 390,
        'viewportHeight': 844,
        'isBlank': false,
        'canvasCount': 1,
        'webglActive': true,
        'interactiveCount': 3,
        'issues': [
          {
            'kind': 'capsule_overlap',
            'label': 'Menu',
            'tag': 'button',
            'rect': {'x': 290, 'y': 16, 'w': 80, 'h': 40},
            'detail': 'Overlaps immersive capsule by 44x32px',
          },
          {
            'kind': 'offscreen_clip',
            'label': 'Save',
            'tag': 'button',
            'rect': {'x': 350, 'y': 120, 'w': 80, 'h': 44},
            'detail': 'Clipped outside viewport (right edge)',
          },
          {
            'kind': 'small_touch_target',
            'label': 'x',
            'tag': 'button',
            'rect': {'x': 12, 'y': 12, 'w': 24, 'h': 24},
            'detail': 'Touch target 24x24px is under 36px minimum',
          },
        ],
        'controls': [
          {
            'selector': '#start-btn',
            'tag': 'button',
            'role': 'button',
            'label': 'Start Game',
            'rect': {'x': 120, 'y': 400, 'w': 150, 'h': 48},
            'disabled': false,
          },
          {
            'selector': '#reset-btn',
            'tag': 'button',
            'role': '',
            'label': 'Reset',
            'rect': {'x': 120, 'y': 460, 'w': 150, 'h': 48},
            'disabled': true,
          },
        ],
        'consoleErrors': ['TypeError: cannot read x'],
        'textExcerpt': 'Score: 42 Ready to play',
        'actionResults': ['tap ok: #start-btn', 'wait ok: 200ms'],
      };

      final report = ApplicationInspectionReport.fromJson(raw);
      expect(report.viewportWidth, 390);
      expect(report.viewportHeight, 844);
      expect(report.isBlank, isFalse);
      expect(report.canvasCount, 1);
      expect(report.webglActive, isTrue);
      expect(report.interactiveCount, 3);
      expect(report.issues, hasLength(3));
      expect(report.issues.first.kind, ApplicationLayoutIssue.kindCapsuleOverlap);
      expect(report.issues[1].kind, ApplicationLayoutIssue.kindOffscreenClip);
      expect(report.issues[2].kind, ApplicationLayoutIssue.kindSmallTouchTarget);
      expect(report.controls, hasLength(2));
      expect(report.controls.last.disabled, isTrue);
      expect(report.consoleErrors, ['TypeError: cannot read x']);
      expect(report.actionResults, ['tap ok: #start-btn', 'wait ok: 200ms']);

      final roundTripped =
          ApplicationInspectionReport.fromJson(report.toJson());
      expect(roundTripped.toJson(), report.toJson());

      final formatted = report.formatForAssistant(
        title: 'Neon Orbit',
        sourcePath: '/workspaces/w1/artifacts/neon.app.jsx',
        includeScreenshotHint: true,
      );
      expect(formatted, contains('Neon Orbit'));
      expect(formatted, contains('viewport=390x844'));
      expect(formatted, contains('blank=no'));
      expect(formatted, contains('webgl=active'));
      expect(formatted, contains('[capsule_overlap]'));
      expect(formatted, contains('[offscreen_clip]'));
      expect(formatted, contains('[small_touch_target]'));
      expect(formatted, contains('Console errors (1):'));
      expect(formatted, contains('TypeError: cannot read x'));
      expect(formatted, contains('#start-btn'));
      expect(formatted, contains('[disabled]'));
      expect(formatted, contains('Actions (2):'));
      expect(formatted, contains('screenshot'));
    });

    test('formats blank screen warnings and enforces strict bounds/redaction',
        () {
      final hostPath = ['', 'private', 'var', 'mobile', 'secret.js'].join('/');
      final report = ApplicationInspectionReport.fromJson({
        'viewportWidth': 360,
        'viewportHeight': 780,
        'isBlank': true,
        'canvasCount': 0,
        'webglActive': false,
        'interactiveCount': 0,
        'issues': [
          for (var i = 0; i < 25; i++)
            {
              'kind': 'small_touch_target',
              'label': 'b$i',
              'tag': 'button',
              'rect': {'x': i, 'y': 0, 'w': 20, 'h': 20},
              'detail': 'too small',
            },
          {
            'kind': 'forged_unknown_kind',
            'label': 'bad',
            'tag': 'div',
            'rect': {'x': 0, 'y': 0, 'w': 10, 'h': 10},
            'detail': 'ignored',
          },
        ],
        'controls': [
          for (var i = 0; i < 40; i++)
            {
              'selector': '#btn-$i',
              'tag': 'button',
              'role': '',
              'label': 'Btn $i',
              'rect': {'x': 0, 'y': 0, 'w': 48, 'h': 48},
              'disabled': false,
            },
        ],
        'consoleErrors': [
          for (var i = 0; i < 15; i++) 'Error $i at $hostPath ${'x' * 300}',
        ],
        'textExcerpt': 'A' * 900,
      });

      expect(report.issues, hasLength(ApplicationInspectionReport.maxIssues));
      expect(
          report.controls, hasLength(ApplicationInspectionReport.maxControls));
      expect(
        report.consoleErrors,
        hasLength(ApplicationInspectionReport.maxConsoleErrors),
      );
      for (final err in report.consoleErrors) {
        expect(
          err.length,
          lessThanOrEqualTo(ApplicationInspectionReport.maxConsoleErrorLength),
        );
        expect(err, isNot(contains('secret.js')));
        expect(err, contains('<sandbox>'));
      }
      expect(
        report.textExcerpt.length,
        lessThanOrEqualTo(ApplicationInspectionReport.maxTextExcerptLength),
      );

      final formatted = report.formatForAssistant(
        title: 'Blank App',
        sourcePath: '/workspaces/.default/artifacts/blank.html',
      );
      expect(formatted, contains('blank=yes'));
      expect(formatted, contains('rendered blank'));
      expect(formatted, isNot(contains('screenshot')));
    });
  });

  group('ApplicationInteractionStep.parseList', () {
    test('validates tap, input, drag, and clamped wait steps', () {
      final result = ApplicationInteractionStep.parseList([
        {'type': 'tap', 'target': ' #play-btn '},
        {'type': 'input', 'target': 'Search', 'value': 'hello'},
        {'type': 'input', 'target': '#clearable', 'value': ''},
        {
          'type': 'drag',
          'target': '#board',
          'fromX': 0.2,
          'fromY': 0.5,
          'toX': 0.8,
          'toY': 0.5,
        },
        {'type': 'wait', 'ms': 10},
        {'type': 'wait', 'ms': 9999},
      ]);

      expect(result.error, isNull);
      final steps = result.steps!;
      expect(steps, hasLength(6));
      expect(steps[0].type, 'tap');
      expect(steps[0].target, '#play-btn');
      expect(steps[1].type, 'input');
      expect(steps[1].value, 'hello');
      expect(steps[2].value, '');
      expect(steps[3].type, 'drag');
      expect(steps[3].fromX, 0.2);
      expect(steps[3].toX, 0.8);
      expect(steps[4].ms, ApplicationInteractionStep.minWaitMs);
      expect(steps[5].ms, ApplicationInteractionStep.maxWaitMs);
      expect(steps[0].toJson(), {'type': 'tap', 'target': '#play-btn'});
    });

    test('rejects invalid step lists, types, counts, and missing fields', () {
      expect(ApplicationInteractionStep.parseList(null).error, isNotNull);
      expect(ApplicationInteractionStep.parseList(const []).error, isNotNull);
      expect(
        ApplicationInteractionStep.parseList(
          List.generate(7, (_) => {'type': 'wait', 'ms': 100}),
        ).error,
        contains('cannot exceed 6'),
      );
      expect(
        ApplicationInteractionStep.parseList([
          {'type': 'eval', 'code': 'alert(1)'},
        ]).error,
        contains('type must be one of'),
      );
      expect(
        ApplicationInteractionStep.parseList([
          {'type': 'tap', 'target': '   '},
        ]).error,
        contains('target'),
      );
      expect(
        ApplicationInteractionStep.parseList([
          {'type': 'input', 'target': '#name', 'value': 123},
        ]).error,
        contains('value'),
      );
      expect(
        ApplicationInteractionStep.parseList([
          {
            'type': 'drag',
            'fromX': -1,
            'fromY': 0,
            'toX': 10,
            'toY': 10,
          },
        ]).error,
        contains('drag'),
      );
      expect(
        ApplicationInteractionStep.parseList([
          {'type': 'wait', 'ms': 'fast'},
        ]).error,
        contains('ms'),
      );
    });
  });

  group('buildApplicationDocument inspection and automation bridge', () {
    test('omits automation hooks by default and supports custom capsuleSize',
        () {
      final html = buildApplicationDocument(
        source: '<button id="go">Go</button>',
        session: 'session-token-1',
        modules: const {'storage'},
        theme: const {},
        reducedMotion: false,
        displayMode: ApplicationDisplayMode.immersive,
        safeArea: (top: 44, right: 0, bottom: 34, left: 0),
        capsuleSize: (width: 124.5, height: 42),
      );

      expect(html, contains("connect-src 'none'"));
      expect(html, contains('window.__inspectArtifact'));
      expect(html, isNot(contains('window.__interactArtifact')));

      final inner = parse(html).querySelector('iframe')!.attributes['srcdoc']!;
      expect(inner, contains('--app-capsule-width: 124.5px;'));
      expect(inner, contains('--app-capsule-height: 42px;'));
      expect(inner, contains('artifact-inspect'));
      expect(inner, contains('capsuleWidth'));
      expect(inner, contains('capsuleHeight'));
      expect(inner, isNot(contains('artifact-interact')));
    });

    test('injects __interactArtifact only when allowAutomation is true', () {
      final html = buildApplicationDocument(
        source: '<button id="go">Go</button>',
        session: 'session-token-2',
        modules: const {'storage'},
        theme: const {},
        reducedMotion: false,
        allowAutomation: true,
      );

      expect(html, contains('window.__inspectArtifact'));
      expect(html, contains('window.__interactArtifact'));

      final inner = parse(html).querySelector('iframe')!.attributes['srcdoc']!;
      expect(inner, contains('artifact-inspect'));
      expect(inner, contains('artifact-interact'));
      expect(inner, isNot(contains('eval(')));
      expect(inner, isNot(contains('new Function')));
    });
  });

  final hasNode = _hasNode();

  group(
    'Sandbox JS inspection and interaction Node VM verification',
    () {
      test(
          'runs console capture, layout inspection, bounds, and dynamic safe-area capsule updates',
          () {
        final html = buildApplicationDocument(
          source: '<button id="go">Go</button>',
          session: 'session-vm-1',
          modules: const {'storage'},
          theme: const {},
          reducedMotion: false,
          displayMode: ApplicationDisplayMode.immersive,
          allowAutomation: true,
        );
        final innerDoc =
            parse(html).querySelector('iframe')!.attributes['srcdoc']!;
        final headScript = parse(innerDoc).querySelector('head script')!.text;

        final nodeScript = '''
const vm = require('vm');
const script = ${jsonEncode(headScript)};

function makeRect(x, y, w, h) {
  return { left: x, top: y, width: w, height: h, right: x + w, bottom: y + h };
}

function makeEl({ tag, id = '', attrs = {}, text = '', rect = makeRect(0, 0, 100, 44), disabled = false, hidden = false, value = '', style = {} }) {
  const listeners = new Map();
  const events = [];
  const el = {
    tagName: tag.toUpperCase(),
    id,
    hidden,
    disabled,
    value,
    style,
    textContent: text,
    innerText: text,
    children: [],
    parentElement: null,
    getAttribute(name) { return Object.prototype.hasOwnProperty.call(attrs, name) ? attrs[name] : null; },
    getBoundingClientRect() { rectCalls++; return rect; },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    dispatchEvent(evt) {
      events.push(evt);
      const list = listeners.get(evt.type) || [];
      for (const fn of list) fn(evt);
      return true;
    },
    _events: events,
  };
  return el;
}

let rectCalls = 0;
const styleProps = {};
const posted = [];
const windowListeners = [];
const originalErrors = [];

const overlapBtn = makeEl({
  tag: 'button',
  id: 'menu-btn',
  text: 'Menu',
  rect: makeRect(290, 16, 84, 44),
});
const offscreenBtn = makeEl({
  tag: 'button',
  id: 'offscreen-btn',
  text: 'Overflow',
  rect: makeRect(350, 120, 90, 44),
});
const tinyBtn = makeEl({
  tag: 'button',
  id: 'tiny-btn',
  attrs: { 'aria-label': 'Close tip' },
  rect: makeRect(16, 200, 24, 24),
});
const nameInput = makeEl({
  tag: 'input',
  id: 'player-name',
  attrs: { placeholder: 'Player name' },
  rect: makeRect(20, 280, 220, 44),
});
const canvas = makeEl({
  tag: 'canvas',
  id: 'stage',
  rect: makeRect(0, 0, 390, 500),
});
canvas.getContext = (type) => (type === 'webgl2' ? { isContextLost: () => false } : null);

const allInteractive = [overlapBtn, offscreenBtn, tinyBtn, nameInput];
const allMedia = [canvas];
const allNodes = [...allInteractive, ...allMedia];

let rootBlank = false;
const root = {
  id: 'artifact-root',
  hidden: false,
  get innerText() { return rootBlank ? '   ' : 'Neon Arena Score 100'; },
  get textContent() { return rootBlank ? '' : 'Neon Arena Score 100'; },
  querySelector(sel) {
    if (sel === '[broken') throw new SyntaxError('Invalid selector');
    if (sel.startsWith('#')) {
      const id = sel.slice(1);
      return allNodes.find(n => n.id === id) || null;
    }
    if (sel === 'canvas') return canvas;
    return null;
  },
  querySelectorAll(sel) {
    if (rootBlank) return [];
    if (sel.includes('canvas')) return allMedia;
    if (sel.includes('input')) return allInteractive;
    return allInteractive;
  },
};

const parentObj = {
  postMessage(msg) { posted.push(msg); },
};

const ctx = {
  window: null,
  self: null,
  globalThis: null,
  parent: parentObj,
  TextEncoder,
  console: {
    error(...args) { originalErrors.push(args.join(' ')); },
  },
  setTimeout,
  clearTimeout,
  innerWidth: 390,
  innerHeight: 844,
  getComputedStyle(el) {
    return {
      display: el.style?.display || 'block',
      visibility: el.style?.visibility || 'visible',
      opacity: el.style?.opacity ?? '1',
    };
  },
  document: {
    readyState: 'loading',
    documentElement: {
      clientWidth: 390,
      clientHeight: 844,
      scrollHeight: 844,
      style: {
        setProperty(k, v) { styleProps[k] = v; },
      },
    },
    body: root,
    getElementById(id) { return id === 'artifact-root' ? root : null; },
    querySelectorAll() { return []; },
    elementFromPoint() { return canvas; },
    addEventListener() {},
  },
  addEventListener(type, fn) {
    if (type === 'message') windowListeners.push(fn);
  },
  matchMedia: () => ({ matches: false, addEventListener() {} }),
};
ctx.window = ctx.self = ctx.globalThis = ctx;
vm.createContext(ctx);
vm.runInContext(script, ctx);

function dispatchHostMessage(data, source = parentObj) {
  for (const fn of windowListeners) {
    fn({ source, data });
  }
}

// 1. Verify console.error captures last 10 (<= 240 chars) while preserving original call.
for (let i = 0; i < 12; i++) {
  ctx.console.error('err-' + i, 'z'.repeat(260));
}

// 2. Verify dynamic capsule width/height update through artifact-safe-area.
dispatchHostMessage({
  type: 'artifact-safe-area',
  insets: { top: 47, right: 0, bottom: 34, left: 0, capsuleWidth: 116.4, capsuleHeight: 40 },
});

// 3. Verify messages from untrusted source are ignored.
dispatchHostMessage({ type: 'artifact-inspect', requestId: 'forged' }, {});

// 4. Trigger legitimate inspect with capsuleRect.
const capsuleRect = { x: 274, y: 12, w: 108, h: 48 };
dispatchHostMessage({ type: 'artifact-inspect', requestId: 'req-1', capsuleRect });
const inspectMsg = posted.find(m => m.event === 'inspectResult' && m.requestId === 'req-1');

// 5. Verify blank detection when root is empty.
rootBlank = true;
dispatchHostMessage({ type: 'artifact-inspect', requestId: 'req-blank', capsuleRect });
const blankMsg = posted.find(m => m.event === 'inspectResult' && m.requestId === 'req-blank');
rootBlank = false;

// 6. Trigger interact sequence: tap by selector, tap by aria-label, input, drag (norm), invalid selector, wait + excess step cap.
let dragPoints = [];
canvas.addEventListener('pointermove', e => dragPoints.push([e.clientX, e.clientY]));
dispatchHostMessage({
  type: 'artifact-interact',
  requestId: 'act-1',
  capsuleRect,
  steps: [
    { type: 'tap', target: '#menu-btn' },
    { type: 'tap', target: 'Close tip' },
    { type: 'input', target: 'Player name', value: 'Nova' },
    { type: 'drag', target: '#stage', fromX: 0.1, fromY: 0.2, toX: 0.9, toY: 0.8 },
    { type: 'tap', target: '[broken' },
    { type: 'wait', ms: 50 },
    { type: 'tap', target: '#offscreen-btn' }, // 7th step must be ignored (cap = 6)
  ],
});

setTimeout(() => {
  const interactMsg = posted.find(m => m.event === 'interactResult' && m.requestId === 'act-1');
  const reportBytes = Buffer.byteLength(JSON.stringify(inspectMsg.report), 'utf8');
  console.log(JSON.stringify({
    originalErrorCount: originalErrors.length,
    leakedConsoleGlobal: ctx.window.__artifactConsoleErrors !== undefined,
    styleProps,
    forgedHandled: posted.some(m => m.requestId === 'forged'),
    inspectReport: inspectMsg.report,
    reportBytes,
    blankIsBlank: blankMsg.report.isBlank,
    menuEvents: overlapBtn._events.map(e => e.type),
    tinyEvents: tinyBtn._events.map(e => e.type),
    inputValue: nameInput.value,
    inputEvents: nameInput._events.map(e => e.type),
    canvasEvents: canvas._events.map(e => e.type),
    dragMoveCount: dragPoints.length,
    offscreenTapped: offscreenBtn._events.length > 0,
    interactActionResults: interactMsg.report.actionResults,
  }));
}, 120);
''';

        final out = _runNodeJson(nodeScript);
        expect(out['originalErrorCount'], 12);
        expect(out['leakedConsoleGlobal'], isFalse);
        expect(out['forgedHandled'], isFalse);

        final styleProps = out['styleProps'] as Map<String, dynamic>;
        expect(styleProps['--app-safe-top'], '47px');
        expect(styleProps['--app-capsule-width'], '116.4px');
        expect(styleProps['--app-capsule-height'], '40px');

        expect(out['reportBytes'], lessThanOrEqualTo(12288));
        expect(out['blankIsBlank'], isTrue);

        final report = ApplicationInspectionReport.fromJson(
          out['inspectReport'] as Map<String, dynamic>,
        );
        expect(report.viewportWidth, 390);
        expect(report.viewportHeight, 844);
        expect(report.isBlank, isFalse);
        expect(report.canvasCount, 1);
        expect(report.webglActive, isTrue);
        expect(report.interactiveCount, 4);
        expect(report.consoleErrors, hasLength(10));
        expect(report.consoleErrors.first, startsWith('err-2'));
        expect(report.consoleErrors.last, startsWith('err-11'));
        expect(report.consoleErrors.last.length, lessThanOrEqualTo(240));

        final kinds = report.issues.map((i) => i.kind).toSet();
        expect(
          kinds,
          containsAll([
            ApplicationLayoutIssue.kindCapsuleOverlap,
            ApplicationLayoutIssue.kindOffscreenClip,
            ApplicationLayoutIssue.kindSmallTouchTarget,
          ]),
        );

        expect(out['menuEvents'], ['pointerdown', 'pointerup', 'click']);
        expect(out['tinyEvents'], ['pointerdown', 'pointerup', 'click']);
        expect(out['inputValue'], 'Nova');
        expect(out['inputEvents'], ['input', 'change']);
        expect(out['dragMoveCount'], 5);
        expect(
          out['canvasEvents'],
          [
            'pointerdown',
            'pointermove',
            'pointermove',
            'pointermove',
            'pointermove',
            'pointermove',
            'pointerup',
          ],
        );
        expect(out['offscreenTapped'], isFalse);

        final actionResults = (out['interactActionResults'] as List).cast<String>();
        expect(actionResults, hasLength(6));
        expect(actionResults[0], contains('tap ok'));
        expect(actionResults[1], contains('tap ok'));
        expect(actionResults[2], contains('input ok'));
        expect(actionResults[3], contains('drag ok'));
        expect(actionResults[4], contains('tap failed'));
        expect(actionResults[5], 'wait ok: 50ms');
      });

      test('enforces 150-node traversal cap and 12 KiB JSON payload budget', () {
        final nodeScript = '''
const vm = require('vm');
const inspectSrc = ${jsonEncode(applicationConsoleCaptureScript + applicationInspectHandlerScript)};

let rectLookups = 0;
const manyButtons = Array.from({ length: 220 }, (_, i) => ({
  tagName: 'BUTTON',
  id: 'btn-' + i,
  hidden: false,
  disabled: false,
  textContent: 'Action Button Number ' + i + ' ' + 'W'.repeat(60),
  innerText: 'Action Button Number ' + i + ' ' + 'W'.repeat(60),
  getAttribute: () => null,
  getBoundingClientRect() {
    rectLookups++;
    return { left: 10, top: 10 + i, width: 20, height: 20, right: 30, bottom: 30 + i };
  },
}));

const posted = [];
const listeners = [];
const parentObj = { postMessage(msg) { posted.push(msg); } };
const root = {
  id: 'artifact-root',
  hidden: false,
  innerText: 'X'.repeat(12000),
  textContent: 'X'.repeat(12000),
  querySelectorAll(sel) {
    if (sel.includes('canvas')) return [];
    return manyButtons;
  },
};

const ctx = {
  window: null,
  self: null,
  globalThis: null,
  parent: parentObj,
  TextEncoder,
  console,
  innerWidth: 390,
  innerHeight: 844,
  document: {
    documentElement: { clientWidth: 390, clientHeight: 844, scrollHeight: 844 },
    body: root,
    getElementById: () => root,
  },
  addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
};
ctx.window = ctx.self = ctx.globalThis = ctx;
vm.createContext(ctx);
vm.runInContext('(() => { const send = d => parent.postMessage(d, "*");\\n' + inspectSrc + '\\n})();', ctx);

for (const fn of listeners) {
  fn({ source: parentObj, data: { type: 'artifact-inspect', requestId: 'cap-1' } });
}
const msg = posted.find(m => m.event === 'inspectResult');
const bytes = Buffer.byteLength(JSON.stringify(msg.report), 'utf8');
console.log(JSON.stringify({
  rectLookups,
  interactiveCount: msg.report.interactiveCount,
  controlsLength: msg.report.controls.length,
  issuesLength: msg.report.issues.length,
  bytes,
}));
''';

        final out = _runNodeJson(nodeScript);
        expect(out['rectLookups'], lessThanOrEqualTo(150));
        expect(out['interactiveCount'], lessThanOrEqualTo(150));
        expect(out['controlsLength'], lessThanOrEqualTo(30));
        expect(out['issuesLength'], lessThanOrEqualTo(20));
        expect(out['bytes'], lessThanOrEqualTo(12288));
      });
    },
    skip: hasNode ? null : 'Node.js is not available in PATH',
  );
}

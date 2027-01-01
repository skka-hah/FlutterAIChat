import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:flutter_test/flutter_test.dart';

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
    fail('Node script failed (exit ${result.exitCode}):\n'
        'STDOUT:\n${result.stdout}\nSTDERR:\n${result.stderr}');
  }
  return jsonDecode((result.stdout as String).trim()) as Map<String, dynamic>;
}

const _nodeCompilerPrelude = r'''
const fs = require('fs');
const vm = require('vm');

function loadCompiler() {
  const ctx = {
    globalThis: null,
    self: null,
    window: null,
    TextEncoder,
    console,
  };
  ctx.globalThis = ctx.self = ctx.window = ctx;
  vm.createContext(ctx);
  vm.runInContext(fs.readFileSync('assets/application/react/babel.min.js', 'utf8'), ctx);
  vm.runInContext(fs.readFileSync('assets/application/react/compiler.js', 'utf8'), ctx);
  return ctx.compileApplicationReact;
}

function compile(source, options) {
  const fn = loadCompiler();
  const raw = options === undefined ? fn(source) : fn(source, options);
  return JSON.parse(raw);
}

function runCompiled(script, extraGlobals = {}) {
  let rendered = null;
  const mockReact = {
    Fragment: Symbol.for('react.fragment'),
    createElement(type, props, ...children) {
      if (typeof type === 'function') {
        return type({ ...(props || {}), children });
      }
      return { type, props: props || {}, children };
    },
    useState(initial) {
      return [typeof initial === 'function' ? initial() : initial, () => {}];
    },
    useEffect() {},
    useRef(v) { return { current: v }; },
  };
  const mockReactDOM = {
    createRoot(container) {
      return {
        render(element) {
          rendered = { container, element };
        },
      };
    },
  };
  const ctx = {
    globalThis: null,
    self: null,
    window: null,
    React: mockReact,
    ReactDOM: mockReactDOM,
    document: {
      getElementById(id) { return { id }; },
    },
    console,
    ...extraGlobals,
  };
  ctx.globalThis = ctx.self = ctx.window = ctx;
  vm.createContext(ctx);
  vm.runInContext(script, ctx);
  return rendered;
}
''';

void main() {
  group('compileApplicationReact Dart validation', () {
    test('keeps 1-argument call signature backward compatible', () async {
      const Future<String> Function(String) legacyCaller =
          compileApplicationReact;
      await expectLater(
        () => legacyCaller('   '),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_source_empty'),
        ),
      );
    });

    test('rejects empty source', () async {
      await expectLater(
        () => compileApplicationReact(' \n\t '),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_source_empty'),
        ),
      );
    });

    test('rejects source larger than 128 KiB', () async {
      final oversized = 'a' * (128 * 1024 + 1);
      await expectLater(
        () => compileApplicationReact(oversized),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_source_too_large'),
        ),
      );

      // Multi-byte UTF-8 boundary check (under 128K code units, over 128 KiB).
      final multibyteOversized = '中' * (45 * 1024);
      await expectLater(
        () => compileApplicationReact(multibyteOversized),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_source_too_large'),
        ),
      );
    });

    test('rejects more than 16 companion files', () async {
      final files = {
        for (var i = 0; i < 17; i++) 'mod$i.js': 'export const n = $i;',
      };
      await expectLater(
        () => compileApplicationReact(
          'const x = 1;',
          files: files,
        ),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_too_many_files'),
        ),
      );
    });

    test('rejects invalid companion module paths and traversal', () async {
      const invalidPaths = [
        '../escape.js',
        'sub/../../escape.js',
        '/absolute.js',
        '.hidden.js',
        'styles.txt',
        'index.jsx',
        'a/b/c/d/too_deep.js',
      ];
      for (final badPath in invalidPaths) {
        await expectLater(
          () => compileApplicationReact(
            'const x = 1;',
            files: {badPath: 'export const ok = true;'},
          ),
          throwsA(
            isA<ApplicationReactCompileException>()
                .having((e) => e.code, 'code', 'react_invalid_module_path'),
          ),
          reason: 'Expected invalid path rejection for "$badPath"',
        );
      }
    });

    test('rejects duplicate companion module paths after normalization',
        () async {
      await expectLater(
        () => compileApplicationReact(
          'const x = 1;',
          files: const {
            './engine.js': 'export const a = 1;',
            'engine.js': 'export const a = 2;',
          },
        ),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_duplicate_module_path'),
        ),
      );
    });

    test('rejects companion files exceeding 384 KiB total', () async {
      final chunk = 'x' * (100 * 1024);
      await expectLater(
        () => compileApplicationReact(
          'const x = 1;',
          files: {
            'a.js': chunk,
            'b.js': chunk,
            'c.js': chunk,
            'd.js': chunk,
          },
        ),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_files_too_large'),
        ),
      );
    });

    test('passes validation for valid 128 KiB source and companion files',
        () async {
      // On desktop test host, validation completes and reaches the mobile guard.
      await expectLater(
        () => compileApplicationReact(
          'const x = "${'a' * (64 * 1024)}";',
          allowThree: true,
          files: const {
            './engine.js': 'export const speed = 2;',
            'components/Hud.jsx':
                'export default function Hud() { return null; }',
          },
        ),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.code, 'code', 'react_compiler_unavailable'),
        ),
      );
    });
  });

  final hasNode = _hasNode();

  group(
    'compiler.js + babel.min.js Node verification',
    () {
      test('compiles and executes basic React JSX with 1-argument call', () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const res = compile(`
  import React, { useState } from 'react';
  import { createRoot } from 'react-dom/client';
  function App() {
    const [count] = useState(42);
    return <section data-count={count}>Hello {count}</section>;
  }
  createRoot(document.getElementById('artifact-root')).render(<App />);
`);
if (!res.script) throw new Error('Expected compiled script: ' + JSON.stringify(res));
const rendered = runCompiled(res.script);
console.log(JSON.stringify({ rendered }));
''');
        final rendered = output['rendered'] as Map<String, dynamic>;
        final element = rendered['element'] as Map<String, dynamic>;
        expect(element['type'], 'section');
        expect((element['props'] as Map<String, dynamic>)['data-count'], 42);
        expect(element['children'], ['Hello ', 42]);
      });

      test('compiles and executes lucide-react named icon imports with fallback',
          () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const res = compile(`
  import { Play, RotateCcw as Reset, Trophy } from 'lucide-react';
  import { createRoot } from 'react-dom/client';
  function App() {
    return <div><Play size={16} /><Reset /><Trophy /></div>;
  }
  createRoot(document.getElementById('artifact-root')).render(<App />);
`);
if (!res.script) throw new Error('Compile failed: ' + JSON.stringify(res));

const renderedWithHost = runCompiled(res.script, {
  __artifactLucideReact: {
    get(name) {
      return (props) => ({ icon: name, size: props.size || 24 });
    },
  },
});

const renderedFallback = runCompiled(res.script);

const badDefault = compile(`import Icons from 'lucide-react';`);
const badNamespace = compile(`import * as Icons from 'lucide-react';`);

console.log(JSON.stringify({
  withHost: renderedWithHost.element.children,
  fallback: renderedFallback.element.children,
  badDefaultCode: badDefault.code,
  badNamespaceCode: badNamespace.code,
}));
''');
        expect(output['withHost'], [
          {'icon': 'Play', 'size': 16},
          {'icon': 'RotateCcw', 'size': 24},
          {'icon': 'Trophy', 'size': 24},
        ]);
        expect(output['fallback'], [null, null, null]);
        expect(output['badDefaultCode'], 'react_unsupported_import');
        expect(output['badNamespaceCode'], 'react_unsupported_import');
      });

      test('gates three and artifact/3d behind allowThree option', () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const threeSource = `
  import * as THREE from 'three';
  import { Scene, Mesh } from 'three';
  import ThreeDefault from 'three';
  import { OrbitControls, mount, mountLoop } from 'artifact/3d';
  import { createRoot } from 'react-dom/client';
  const vec = new THREE.Vector3(1, 2, 3);
  const scene = new Scene();
  const ok = ThreeDefault === THREE && typeof Mesh === 'function'
    && typeof OrbitControls === 'function'
    && typeof mount === 'function'
    && typeof mountLoop === 'function'
    && scene.isScene === true;
  createRoot(document.getElementById('artifact-root')).render(
    <div data-ok={ok} data-len={vec.lengthSq()} />
  );
`;

const deniedThree = compile(threeSource);
const deniedArtifact3d = compile(`
  import { mountLoop } from 'artifact/3d';
`, { allowThree: false });
const badArtifact3dExport = compile(`
  import { UnknownExport } from 'artifact/3d';
`, { allowThree: true });

const allowed = compile(threeSource, { allowThree: true });
if (!allowed.script) throw new Error('Expected allowThree compile success: ' + JSON.stringify(allowed));

const threeBundle = fs.readFileSync('assets/application/three/three.production.min.js', 'utf8');
const threeCtx = {
  window: null, self: null, globalThis: null,
  document: { visibilityState: 'visible' },
  navigator: { userAgent: '' },
  AbortController, console, performance,
};
threeCtx.window = threeCtx.self = threeCtx.globalThis = threeCtx;
vm.createContext(threeCtx);
vm.runInContext(threeBundle, threeCtx);

const rendered = runCompiled(allowed.script, {
  artifact3d: threeCtx.window.artifact3d,
});

console.log(JSON.stringify({
  deniedThreeCode: deniedThree.code,
  deniedThreeMessage: deniedThree.message,
  deniedArtifact3dCode: deniedArtifact3d.code,
  badArtifact3dExportCode: badArtifact3dExport.code,
  props: rendered.element.props,
}));
''');
        expect(output['deniedThreeCode'], 'react_three_runtime_required');
        expect(output['deniedThreeMessage'],
            'Set runtime to "react-three" to import from three.');
        expect(output['deniedArtifact3dCode'], 'react_three_runtime_required');
        expect(output['badArtifact3dExportCode'], 'react_unknown_export');
        final props = output['props'] as Map<String, dynamic>;
        expect(props['data-ok'], isTrue);
        expect(props['data-len'], 14);
      });

      test('bundles and executes multi-file virtual modules including JSON',
          () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const res = compile(`
  import { createRoot } from 'react-dom/client';
  import { computeScore } from './engine';
  import Hud, { badgeLabel } from './components/Hud';
  import levels from './levels.json';

  const score = computeScore(levels.base, 3);
  createRoot(document.getElementById('artifact-root')).render(
    <Hud score={score} label={badgeLabel} count={levels.stages.length} />
  );
`, {
  files: {
    './engine.js': `
      import { multiplier } from './math/calc';
      export function computeScore(base, combo) {
        return base * combo * multiplier;
      }
    `,
    'math/calc.js': `
      export const multiplier = 10;
    `,
    'components/Hud.jsx': `
      import { Trophy } from 'lucide-react';
      import { stages } from '../levels.json';
      export const badgeLabel = 'Stage ' + stages[0];
      export default function Hud({ score, label, count }) {
        return <main data-score={score} data-label={label} data-count={count}><Trophy /></main>;
      }
    `,
    'levels.json': JSON.stringify({ base: 5, stages: ['Alpha', 'Beta'] }),
  },
});

if (!res.script) throw new Error('Multi-file compile failed: ' + JSON.stringify(res));
const rendered = runCompiled(res.script, {
  __artifactLucideReact: {
    get: (name) => () => ({ icon: name }),
  },
});
console.log(JSON.stringify({ element: rendered.element }));
''');
        final element = output['element'] as Map<String, dynamic>;
        expect(element['type'], 'main');
        final props = element['props'] as Map<String, dynamic>;
        expect(props['data-score'], 150);
        expect(props['data-label'], 'Stage Alpha');
        expect(props['data-count'], 2);
        expect(element['children'], [
          {'icon': 'Trophy'},
        ]);
      });

      test('supports circular companion modules and relative re-exports', () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const res = compile(`
  import { createRoot } from 'react-dom/client';
  import { total } from './barrel';
  createRoot(document.getElementById('artifact-root')).render(<div data-total={total()} />);
`, {
  files: {
    'barrel.js': `export { total } from './a';`,
    'a.js': `
      import { bVal } from './b';
      export const aVal = 10;
      export function total() { return aVal + bVal(); }
    `,
    'b.js': `
      import { aVal } from './a';
      export function bVal() { return aVal * 2; }
    `,
  },
});
if (!res.script) throw new Error('Circular/re-export compile failed: ' + JSON.stringify(res));
const rendered = runCompiled(res.script);
console.log(JSON.stringify({ total: rendered.element.props['data-total'] }));
''');
        expect(output['total'], 30);
      });

      test('reports react_missing_module with line and column', () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const res = compile(`
import { useState } from 'react';
import { ghost } from './missing';
const x = useState(0);
`, {
  files: { 'other.js': 'export const a = 1;' },
});
console.log(JSON.stringify(res));
''');
        expect(output['code'], 'react_missing_module');
        expect(output['line'], 3);
        expect(output['column'], 1);
      });

      test('preserves security and syntax diagnostics', () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const reserved = compile('const __artifactRuntimeReact = 1;');
const reservedThree = compile('const __artifactRuntimeThree = 1;');
const reservedReq = compile('const __artifactRequire = 1;');
const dynamicImport = compile('const p = import("./foo.js");');
const importMeta = compile('const u = import.meta.url;');
const topAwait = compile('await Promise.resolve(1);');
const entryExport = compile('export const a = 1;');
const unknownModule = compile('import x from "lodash";');
const syntaxError = compile('const a = 1;\\nconst b = <div;');
const badJson = compile('import d from "./bad.json";', {
  files: { 'bad.json': '{not valid json' },
});
const scriptTag = compile('const s = "</script>";');

console.log(JSON.stringify({
  reserved: reserved.code,
  reservedThree: reservedThree.code,
  reservedReq: reservedReq.code,
  dynamicImport: dynamicImport.code,
  importMeta: importMeta.code,
  topAwait: topAwait.code,
  entryExport: entryExport.code,
  unknownModule: unknownModule.code,
  syntaxErrorCode: syntaxError.code,
  syntaxErrorLine: syntaxError.line,
  syntaxErrorColumn: syntaxError.column,
  badJson: badJson.code,
  scriptTag: scriptTag.code,
}));
''');
        expect(output['reserved'], 'react_reserved_identifier');
        expect(output['reservedThree'], 'react_reserved_identifier');
        expect(output['reservedReq'], 'react_reserved_identifier');
        expect(output['dynamicImport'], 'react_unsupported_import');
        expect(output['importMeta'], 'react_unsupported_import');
        expect(output['topAwait'], 'react_unsupported_syntax');
        expect(output['entryExport'], 'react_unsupported_export');
        expect(output['unknownModule'], 'react_unknown_module');
        expect(output['syntaxErrorCode'], 'react_syntax_error');
        expect(output['syntaxErrorLine'], 2);
        expect(output['syntaxErrorColumn'], isA<int>());
        expect(output['badJson'], 'react_syntax_error');
        expect(output['scriptTag'], 'react_script_text');
      });

      test(
          'three.production.min.js exports expanded THREE, OrbitControls, mount, mountLoop',
          () {
        final output = _runNodeJson(r'''
const fs = require('fs');
const vm = require('vm');
const src = fs.readFileSync('assets/application/three/three.production.min.js', 'utf8');
const hasUnsafeMarkup = /<\/?script|<!--/i.test(src);

const posted = [];
const ctx = {
  window: null, self: null, globalThis: null,
  parent: { postMessage(msg) { posted.push(msg); } },
  document: {
    visibilityState: 'visible',
    addEventListener() {},
    removeEventListener() {},
  },
  navigator: { userAgent: '' },
  addEventListener() {},
  removeEventListener() {},
  ResizeObserver: class { observe() {} disconnect() {} },
  AbortController, console, performance,
};
ctx.window = ctx.self = ctx.globalThis = ctx;
vm.createContext(ctx);
vm.runInContext(src, ctx);

const api = ctx.window.artifact3d;
const requiredThree = [
  'ACESFilmicToneMapping', 'AdditiveBlending', 'AmbientLight', 'ArrowHelper',
  'AxesHelper', 'BoxGeometry', 'BufferAttribute', 'BufferGeometry',
  'CanvasTexture', 'CatmullRomCurve3', 'CircleGeometry', 'ClampToEdgeWrapping',
  'Clock', 'Color', 'ColorManagement', 'ConeGeometry', 'CubeTexture',
  'CylinderGeometry', 'DataTexture', 'DirectionalLight', 'DodecahedronGeometry',
  'DoubleSide', 'EdgesGeometry', 'Euler', 'ExtrudeGeometry',
  'Float32BufferAttribute', 'Fog', 'FogExp2', 'FrontSide', 'GridHelper',
  'Group', 'HemisphereLight', 'IcosahedronGeometry', 'InstancedMesh',
  'LatheGeometry', 'Line', 'LineBasicMaterial', 'LineLoop', 'LineSegments',
  'LinearFilter', 'LinearSRGBColorSpace', 'MathUtils', 'Matrix4', 'Mesh',
  'MeshBasicMaterial', 'MeshLambertMaterial', 'MeshNormalMaterial',
  'MeshPhongMaterial', 'MeshPhysicalMaterial', 'MeshStandardMaterial',
  'MeshToonMaterial', 'NearestFilter', 'NormalBlending', 'Object3D',
  'OctahedronGeometry', 'OrthographicCamera', 'PCFSoftShadowMap',
  'PerspectiveCamera', 'Plane', 'PlaneGeometry', 'PointLight', 'Points',
  'PointsMaterial', 'Quaternion', 'REVISION', 'Raycaster', 'RepeatWrapping',
  'RingGeometry', 'SRGBColorSpace', 'Scene', 'ShaderMaterial', 'Shape',
  'ShapeGeometry', 'SphereGeometry', 'SpotLight', 'Sprite', 'SpriteMaterial',
  'TetrahedronGeometry', 'Texture', 'TorusGeometry', 'TorusKnotGeometry',
  'TubeGeometry', 'Uint16BufferAttribute', 'Uint32BufferAttribute', 'Uniform',
  'Vector2', 'Vector3', 'Vector4',
];

const missing = requiredThree.filter((key) => api.THREE[key] === undefined);

// Smoke-test mountLoop fallback when WebGL2 is unavailable and optional resetButton/fallback are omitted.
const fakeCanvas = {
  style: { visibility: '' },
  hidden: false,
  clientWidth: 320,
  clientHeight: 240,
  getContext() { return null; },
  addEventListener() {},
  removeEventListener() {},
};
const handle = api.mountLoop({
  canvas: fakeCanvas,
  scene: new api.THREE.Scene(),
  camera: new api.THREE.PerspectiveCamera(60, 1, 0.1, 100),
});
const pausedBefore = handle.isPaused();
handle.pause();
const pausedAfter = handle.isPaused();
handle.resume();
const resumedAfter = handle.isPaused();

console.log(JSON.stringify({
  hasUnsafeMarkup,
  frozenApi: Object.isFrozen(api),
  frozenThree: Object.isFrozen(api.THREE),
  hasOrbitControls: typeof api.OrbitControls === 'function',
  hasMount: typeof api.mount === 'function',
  hasMountLoop: typeof api.mountLoop === 'function',
  missing,
  totalThreeKeys: Object.keys(api.THREE).length,
  handleKeys: Object.keys(handle).sort(),
  handleFrozen: Object.isFrozen(handle),
  posted,
  pausedBefore,
  pausedAfter,
  resumedAfter,
}));
''');
        expect(output['hasUnsafeMarkup'], isFalse);
        expect(output['frozenApi'], isTrue);
        expect(output['frozenThree'], isTrue);
        expect(output['hasOrbitControls'], isTrue);
        expect(output['hasMount'], isTrue);
        expect(output['hasMountLoop'], isTrue);
        expect(output['missing'], isEmpty);
        expect(output['totalThreeKeys'], 88);
        expect(output['handleFrozen'], isTrue);
        expect(output['handleKeys'], [
          'controls',
          'dispose',
          'invalidate',
          'isPaused',
          'pause',
          'renderer',
          'resume',
          'setPaused',
        ]);
        expect(output['posted'], [
          {'event': 'threeFallback'},
        ]);
        expect(output['pausedBefore'], isFalse);
        expect(output['pausedAfter'], isTrue);
        expect(output['resumedAfter'], isFalse);
      });

      test(
          'reports precise Babel syntax errors and companion module filenames',
          () {
        final output = _runNodeJson('''
$_nodeCompilerPrelude
const unclosedEntry = compile(`
  import React from 'react';
  function App() {
    return <div><span>broken</div>;
  }
`);
const brokenCompanion = compile(
  `import { step } from './engine.js'; console.log(step());`,
  {
    files: {
      'engine.js': 'export function step() { return 1 + ; }',
    },
  },
);
const missingImportInCompanion = compile(
  `import { Hud } from './Hud.jsx'; console.log(Hud);`,
  {
    files: {
      'Hud.jsx': `import { ghost } from './nope.js'; export function Hud() { return ghost; }`,
    },
  },
);
console.log(JSON.stringify({
  unclosedEntry,
  brokenCompanion,
  missingImportInCompanion,
}));
''');
        final unclosed = output['unclosedEntry'] as Map<String, dynamic>;
        expect(unclosed['code'], 'react_syntax_error');
        expect(unclosed['message'], contains('Unterminated JSX contents'));
        expect(unclosed['message'], isNot(contains('Check JSX and JavaScript')));
        expect(unclosed['line'], 4);
        expect(unclosed['column'], greaterThan(0));

        final companion = output['brokenCompanion'] as Map<String, dynamic>;
        expect(companion['code'], 'react_syntax_error');
        expect(companion['message'], startsWith('engine.js: '));
        expect(companion['message'], contains('Unexpected token'));
        expect(companion['line'], 1);

        final missing =
            output['missingImportInCompanion'] as Map<String, dynamic>;
        expect(missing['code'], 'react_missing_module');
        expect(missing['message'], contains('Hud.jsx: Module not found: ./nope.js'));
        expect(missing['message'], contains('Available files: Hud.jsx'));
      });

      test('supports companion .css imports safely and gives actionable @react-three/fiber hints',
          () {
        final output = _runNodeJson(r'''
const fs = require('fs');
const vm = require('vm');
const ctx = { TextEncoder, console };
ctx.window = ctx.self = ctx.globalThis = ctx;
vm.createContext(ctx);
vm.runInContext(fs.readFileSync('assets/application/react/babel.min.js', 'utf8'), ctx);
vm.runInContext(fs.readFileSync('assets/application/react/compiler.js', 'utf8'), ctx);

const cssResult = JSON.parse(ctx.compileApplicationReact(
  `import React from 'react';
import { createRoot } from 'react-dom/client';
import './style.css';
createRoot(document.getElementById('artifact-root')).render(<div>ok</div>);`,
  {
    files: {
      'style.css': 'body { color: cyan; } /* </style><script>alert(1)</script> */',
    },
  },
));

const r3fResult = JSON.parse(ctx.compileApplicationReact(
  `import React from 'react';
import { Canvas } from '@react-three/fiber';
console.log(Canvas);`,
  { allowThree: true },
));

console.log(JSON.stringify({ cssResult, r3fResult }));
''');

        final cssResult = output['cssResult'] as Map<String, dynamic>;
        expect(cssResult['script'], isA<String>());
        final script = cssResult['script'] as String;
        expect(script, contains('createElement(\'style\')'));
        expect(script, contains('textContent='));
        expect(script, isNot(contains('</script>')));

        final r3fResult = output['r3fResult'] as Map<String, dynamic>;
        expect(r3fResult['code'], 'react_unknown_module');
        expect(r3fResult['message'], contains('@react-three/fiber'));
        expect(r3fResult['message'], contains('mountLoop'));
      });
    },
    skip: hasNode ? null : 'Node.js is not available in PATH',
  );
}

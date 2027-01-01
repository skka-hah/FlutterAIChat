'use strict';

(() => {
  const reactBinding = '__artifactRuntimeReact';
  const reactDomBinding = '__artifactRuntimeReactDOM';
  const lucideBinding = '__artifactRuntimeLucide';
  const threeBinding = '__artifactRuntimeThree';
  const artifact3dBinding = '__artifactRuntimeArtifact3d';
  const moduleReqBinding = '__artifactRequire';
  const moduleCacheBinding = '__artifactModules';
  const moduleTableBinding = '__artifactModuleTable';

  const maxOutputBytes = 400 * 1024;
  const maxFilesCount = 16;
  const maxTotalFilesBytes = 384 * 1024;

  const reserved = new Set([
    reactBinding,
    reactDomBinding,
    lucideBinding,
    threeBinding,
    artifact3dBinding,
    moduleReqBinding,
    moduleCacheBinding,
    moduleTableBinding,
  ]);

  const reactExports = new Set([
    'Children', 'Component', 'Fragment', 'Profiler', 'PureComponent',
    'StrictMode', 'Suspense', 'cloneElement', 'createContext', 'createElement',
    'createFactory', 'createRef', 'forwardRef', 'isValidElement', 'lazy', 'memo',
    'startTransition', 'useCallback', 'useContext', 'useDebugValue',
    'useDeferredValue', 'useEffect', 'useId', 'useImperativeHandle',
    'useInsertionEffect', 'useLayoutEffect', 'useMemo', 'useReducer', 'useRef',
    'useState', 'useSyncExternalStore', 'useTransition', 'version',
  ]);
  const reactDomExports = new Set(['createRoot']);
  const artifact3dExports = new Set(['THREE', 'OrbitControls', 'mount', 'mountLoop']);

  const moduleSegmentPattern = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
  const validIconPattern = /^[A-Za-z][A-Za-z0-9]*$/;
  const validJsIdentifier = /^[A-Za-z_$][A-Za-z0-9_$]*$/;
  const forbiddenPropertyNames = new Set(['__proto__', 'prototype', 'constructor']);

  class Diagnostic extends Error {
    constructor(code, message, location) {
      super(message);
      this.code = code;
      this.diagnostic = message;
      this.location = location;
    }
  }

  function fail(path, code, message) {
    throw new Diagnostic(code, message, path?.node?.loc?.start ?? null);
  }

  function normalizeModulePath(raw) {
    if (typeof raw !== 'string') return null;
    let value = raw.trim().replace(/\\/g, '/');
    while (value.startsWith('./')) {
      value = value.slice(2);
    }
    if (!value || value.startsWith('/') || value.includes('\x00')) return null;
    const segments = value.split('/');
    if (segments.length > 4) return null;
    for (const seg of segments) {
      if (!seg || seg === '.' || seg === '..' || seg.startsWith('.') ||
          !moduleSegmentPattern.test(seg)) {
        return null;
      }
    }
    const last = segments[segments.length - 1];
    if (!(last.endsWith('.js') || last.endsWith('.jsx') || last.endsWith('.json') || last.endsWith('.css'))) {
      return null;
    }
    const normalized = segments.join('/');
    if (normalized.toLowerCase() === 'index.jsx') return null;
    return normalized;
  }

  function normalizeFilesOption(rawFiles) {
    const filesMap = new Map();
    const seenLower = new Set();
    if (rawFiles == null) return filesMap;
    if (typeof rawFiles !== 'object' || Array.isArray(rawFiles)) {
      throw new Diagnostic('react_invalid_files', 'Companion module files must be a map of relative path to source string.', null);
    }
    const entries = Object.entries(rawFiles);
    if (entries.length > maxFilesCount) {
      throw new Diagnostic('react_too_many_files', 'Application cannot exceed 16 companion module files.', null);
    }
    const encoder = new TextEncoder();
    let totalBytes = 0;
    for (const [rawKey, value] of entries) {
      if (typeof value !== 'string') {
        throw new Diagnostic('react_invalid_files', 'Companion module file contents must be strings.', null);
      }
      const normalized = normalizeModulePath(rawKey);
      if (!normalized) {
        throw new Diagnostic('react_invalid_module_path', 'Companion module paths must be relative .js, .jsx, .css, or .json files.', null);
      }
      const lowerKey = normalized.toLowerCase();
      if (seenLower.has(lowerKey)) {
        throw new Diagnostic('react_duplicate_module_path', 'Duplicate companion module path after normalization.', null);
      }
      seenLower.add(lowerKey);
      totalBytes += encoder.encode(value).length;
      if (totalBytes > maxTotalFilesBytes) {
        throw new Diagnostic('react_files_too_large', 'Companion module files exceed 384 KiB.', null);
      }
      filesMap.set(normalized, value);
    }
    return filesMap;
  }

  function resolveRelativeModule(fromPath, specifier, filesMap) {
    if (typeof specifier !== 'string') return null;
    const baseDir = fromPath.split('/').slice(0, -1);
    const resolved = [...baseDir];
    const parts = specifier.split('/');
    for (const part of parts) {
      if (!part) return null;
      if (part === '.') continue;
      if (part === '..') {
        if (resolved.length === 0) return null;
        resolved.pop();
      } else {
        resolved.push(part);
      }
    }
    if (resolved.length === 0) return null;
    const candidate = resolved.join('/');
    const attempts = [
      candidate,
      `${candidate}.jsx`,
      `${candidate}.js`,
      `${candidate}.json`,
      `${candidate}.css`,
      `${candidate}/index.jsx`,
      `${candidate}/index.js`,
    ];
    for (const key of attempts) {
      if (filesMap.has(key)) return key;
    }
    return null;
  }

  function formatMissingModuleMessage(specifier, filesMap) {
    const available = Array.from(filesMap.keys());
    const hint = available.length
      ? ` Available files: ${available.join(', ')}. Include every imported relative module in "files".`
      : ' No companion files were provided in "files". Either pass them in "files" or inline the code.';
    return `Module not found: ${specifier}.${hint}`;
  }

  function createModuleBindingsPlugin({ isEntry, currentPath, allowThree, filesMap, discoveredDeps }) {
    return function moduleBindings({ types }) {
      function rejectReserved(path) {
        if (reserved.has(path.node.name)) {
          fail(path, 'react_reserved_identifier', 'Use a different identifier.');
        }
      }

      function rejectDynamicImport(path) {
        fail(path, 'react_unsupported_import', 'Use static imports.');
      }

      function rejectTopLevelAwait(path) {
        if (!path.getFunctionParent()) {
          fail(path, 'react_unsupported_syntax', 'Move await inside an async function.');
        }
      }

      function rejectImportModifiers(entry, node) {
        const { attributes, assertions, phase, module } = node;
        if (attributes?.length || assertions?.length || phase || module) {
          fail(entry, 'react_unsupported_import', 'Import attributes and modifiers are not supported.');
        }
      }

      return {
        visitor: {
          Program: {
            enter(path, state) {
              // Babel JSX pragmas in comments must not override the fixed runtime.
              state.file.ast.comments = [];
              path.traverse({
                Identifier: rejectReserved,
                JSXIdentifier: rejectReserved,
                ImportExpression: rejectDynamicImport,
                MetaProperty(meta) {
                  if (meta.node.meta.name === 'import') rejectDynamicImport(meta);
                },
                AwaitExpression: rejectTopLevelAwait,
                ForOfStatement(loop) {
                  if (loop.node.await) rejectTopLevelAwait(loop);
                },
              });

              const declarations = [];
              for (const entry of path.get('body')) {
                if (entry.isExportDeclaration()) {
                  if (isEntry) {
                    fail(entry, 'react_unsupported_export', 'Mount the app with createRoot instead of exporting it.');
                  }
                  if (entry.node.source) {
                    rejectImportModifiers(entry, entry.node);
                    const src = entry.node.source.value;
                    if (!(src.startsWith('./') || src.startsWith('../'))) {
                      fail(entry, 'react_unknown_module', 'Re-exports are only supported from local relative modules.');
                    }
                    const resolvedId = resolveRelativeModule(currentPath, src, filesMap);
                    if (!resolvedId) {
                      fail(entry, 'react_missing_module', formatMissingModuleMessage(src, filesMap));
                    }
                    discoveredDeps.add(resolvedId);
                    entry.node.source = types.stringLiteral(resolvedId);
                  }
                  continue;
                }

                if (!entry.isImportDeclaration()) continue;
                rejectImportModifiers(entry, entry.node);
                const sourceValue = entry.node.source.value;

                if (sourceValue.startsWith('./') || sourceValue.startsWith('../')) {
                  const resolvedId = resolveRelativeModule(currentPath, sourceValue, filesMap);
                  if (!resolvedId) {
                    fail(entry, 'react_missing_module', formatMissingModuleMessage(sourceValue, filesMap));
                  }
                  discoveredDeps.add(resolvedId);
                  entry.node.source = types.stringLiteral(resolvedId);
                  continue;
                }

                if (sourceValue === 'react' || sourceValue === 'react-dom/client') {
                  const bindingName = sourceValue === 'react' ? reactBinding : reactDomBinding;
                  const allowedExports = sourceValue === 'react' ? reactExports : reactDomExports;
                  for (const specifier of entry.get('specifiers')) {
                    const binding = types.identifier(bindingName);
                    let value = binding;
                    if (specifier.isImportSpecifier()) {
                      const { imported } = specifier.node;
                      const name = types.isIdentifier(imported) ? imported.name : imported.value;
                      if (name !== 'default') {
                        if (!allowedExports.has(name)) {
                          fail(specifier, 'react_unknown_export', 'This export is not available in the bundled React modules.');
                        }
                        value = types.memberExpression(binding, types.identifier(name));
                      }
                    }
                    declarations.push(types.variableDeclarator(specifier.node.local, value));
                  }
                  entry.remove();
                  continue;
                }

                if (sourceValue === 'lucide-react') {
                  for (const specifier of entry.get('specifiers')) {
                    if (!specifier.isImportSpecifier()) {
                      fail(specifier, 'react_unsupported_import', 'Use named imports from lucide-react, e.g. import { Play } from "lucide-react".');
                    }
                    const { imported } = specifier.node;
                    const name = types.isIdentifier(imported) ? imported.name : imported.value;
                    if (name === 'default' || !validIconPattern.test(name)) {
                      fail(specifier, 'react_unknown_export', 'Use valid named icon imports from lucide-react.');
                    }
                    const value = types.callExpression(
                      types.memberExpression(types.identifier(lucideBinding), types.identifier('get')),
                      [types.stringLiteral(name)],
                    );
                    declarations.push(types.variableDeclarator(specifier.node.local, value));
                  }
                  entry.remove();
                  continue;
                }

                if (sourceValue === 'three') {
                  if (!allowThree) {
                    fail(entry, 'react_three_runtime_required', 'Set runtime to "react-three" to import from three.');
                  }
                  for (const specifier of entry.get('specifiers')) {
                    const binding = types.identifier(threeBinding);
                    let value = binding;
                    if (specifier.isImportSpecifier()) {
                      const { imported } = specifier.node;
                      const name = types.isIdentifier(imported) ? imported.name : imported.value;
                      if (name !== 'default') {
                        if (!validJsIdentifier.test(name) || forbiddenPropertyNames.has(name)) {
                          fail(specifier, 'react_unknown_export', 'This export is not available in three.');
                        }
                        value = types.memberExpression(binding, types.identifier(name));
                      }
                    }
                    declarations.push(types.variableDeclarator(specifier.node.local, value));
                  }
                  entry.remove();
                  continue;
                }

                if (sourceValue === 'artifact/3d') {
                  if (!allowThree) {
                    fail(entry, 'react_three_runtime_required', 'Set runtime to "react-three" to import from artifact/3d.');
                  }
                  for (const specifier of entry.get('specifiers')) {
                    const binding = types.identifier(artifact3dBinding);
                    let value = binding;
                    if (specifier.isImportSpecifier()) {
                      const { imported } = specifier.node;
                      const name = types.isIdentifier(imported) ? imported.name : imported.value;
                      if (name !== 'default') {
                        if (!artifact3dExports.has(name)) {
                          fail(specifier, 'react_unknown_export', 'This export is not available in artifact/3d.');
                        }
                        value = types.memberExpression(binding, types.identifier(name));
                      }
                    }
                    declarations.push(types.variableDeclarator(specifier.node.local, value));
                  }
                  entry.remove();
                  continue;
                }

                const r3fHint = /^@react-three\//.test(sourceValue)
                  ? ' Do not import @react-three/fiber or @react-three/drei; use raw THREE from "three" and mountLoop from "artifact/3d".'
                  : '';
                fail(
                  entry,
                  'react_unknown_module',
                  allowThree
                    ? `Unknown module "${sourceValue}".${r3fHint} Only static imports from react, react-dom/client, lucide-react, three, artifact/3d, and local relative modules are available.`
                    : `Unknown module "${sourceValue}".${r3fHint} Only static imports from react, react-dom/client, lucide-react, and local relative modules are available.`,
                );
              }

              if (declarations.length) {
                path.unshiftContainer('body', types.variableDeclaration('const', declarations));
              }
            },
          },
        },
      };
    };
  }

  function transformJsModule(source, { filename, isEntry, allowThree, filesMap, useCommonJs }) {
    const discoveredDeps = new Set();
    const plugins = [
      createModuleBindingsPlugin({
        isEntry,
        currentPath: filename,
        allowThree,
        filesMap,
        discoveredDeps,
      }),
    ];
    if (useCommonJs) {
      plugins.push(['transform-modules-commonjs', { strictMode: false }]);
    }
    const { code } = Babel.transform(source, {
      filename,
      sourceType: 'module',
      parserOpts: { createImportExpressions: true },
      plugins,
      presets: [['react', {
        runtime: 'classic',
        pragma: `${reactBinding}.createElement`,
        pragmaFrag: `${reactBinding}.Fragment`,
      }]],
      comments: false,
      compact: true,
      generatorOpts: { jsescOption: { isScriptContext: true } },
    });
    return { code, discoveredDeps };
  }

  function response(code, message, location) {
    return JSON.stringify({
      code,
      message,
      line: Number.isInteger(location?.line) ? location.line : null,
      column: Number.isInteger(location?.column) ? location.column + 1 : null,
    });
  }

  function formatSyntaxError(error, filename) {
    const fallback = filename === 'index.jsx'
      ? 'Check JSX and JavaScript syntax.'
      : `Check JSX and JavaScript syntax in ${filename}.`;
    const raw = typeof error?.message === 'string' ? error.message : '';
    const firstLine = raw.split(/\r?\n/, 1)[0].trim();
    if (!firstLine) return fallback;
    // Strip Babel's leading "filename: " prefix and trailing "(line:col)".
    const stripped = firstLine
      .replace(/^[A-Za-z0-9_./-]+\.(?:jsx|js|json):\s*/, '')
      .replace(/\s*\(\d+:\d+\)\s*$/, '')
      .trim();
    if (!stripped) return fallback;
    const detail = stripped.length > 160 ? `${stripped.slice(0, 159)}…` : stripped;
    return filename === 'index.jsx' ? detail : `${filename}: ${detail}`;
  }

  globalThis.compileApplicationReact = (source, options = {}) => {
    if (globalThis.Babel?.version !== '7.29.21') {
      return response('react_compiler_unavailable', 'The local JSX compiler could not be loaded.');
    }
    const opts = options && typeof options === 'object' ? options : {};
    const allowThree = opts.allowThree === true;

    let currentFile = 'index.jsx';
    try {
      const filesMap = normalizeFilesOption(opts.files);
      const useCommonJs = filesMap.size > 0;

      const entryResult = transformJsModule(source, {
        filename: 'index.jsx',
        isEntry: true,
        allowThree,
        filesMap,
        useCommonJs,
      });

      const compiledModules = new Map();
      const queue = Array.from(entryResult.discoveredDeps);

      while (queue.length > 0) {
        const moduleId = queue.shift();
        if (compiledModules.has(moduleId)) continue;
        currentFile = moduleId;
        const moduleSource = filesMap.get(moduleId);

        if (moduleId.endsWith('.css')) {
          const serializedCss = JSON.stringify(moduleSource)
            .replace(/</g, '\\u003c')
            .replace(/\u2028/g, '\\u2028')
            .replace(/\u2029/g, '\\u2029');
          compiledModules.set(
            moduleId,
            `if(typeof document!=='undefined'&&document.head){const s=document.createElement('style');s.setAttribute('data-app-module',${JSON.stringify(moduleId)});s.textContent=${serializedCss};document.head.appendChild(s);}module.exports=${serializedCss};`,
          );
          continue;
        }

        if (moduleId.endsWith('.json')) {
          let parsed;
          try {
            parsed = JSON.parse(moduleSource);
          } catch (_) {
            throw new Diagnostic('react_syntax_error', `Invalid JSON in ${moduleId}.`, null);
          }
          const serialized = JSON.stringify(parsed)
            .replace(/</g, '\\u003c')
            .replace(/\u2028/g, '\\u2028')
            .replace(/\u2029/g, '\\u2029');
          compiledModules.set(moduleId, `module.exports=${serialized};`);
          continue;
        }

        const modResult = transformJsModule(moduleSource, {
          filename: moduleId,
          isEntry: false,
          allowThree,
          filesMap,
          useCommonJs: true,
        });
        compiledModules.set(moduleId, modResult.code);
        for (const dep of modResult.discoveredDeps) {
          if (!compiledModules.has(dep)) queue.push(dep);
        }
      }

      let body;
      if (!useCommonJs) {
        body = entryResult.code;
      } else {
        const tableEntries = Array.from(compiledModules.entries())
          .map(([id, code]) => `${JSON.stringify(id)}:function(require,module,exports){\n${code}\n}`)
          .join(',\n');
        body = [
          `const ${moduleTableBinding}=Object.assign(Object.create(null),{\n${tableEntries}\n});`,
          `const ${moduleCacheBinding}=Object.create(null);`,
          `function ${moduleReqBinding}(id){if(Object.prototype.hasOwnProperty.call(${moduleCacheBinding},id))return ${moduleCacheBinding}[id].exports;const factory=${moduleTableBinding}[id];if(!factory)throw new Error('Missing module: '+id);const module={exports:{}};${moduleCacheBinding}[id]=module;factory(${moduleReqBinding},module,module.exports);return module.exports;}`,
          `(function(require,module,exports){\n${entryResult.code}\n})(${moduleReqBinding},{exports:{}},{});`,
        ].join('\n');
      }

      const script = `((${reactBinding},${reactDomBinding},${lucideBinding},${threeBinding},${artifact3dBinding})=>{'use strict';\n${body}\n})(globalThis.React,Object.freeze({createRoot:globalThis.ReactDOM.createRoot}),globalThis.__artifactLucideReact||{get:()=>()=>null},globalThis.artifact3d?.THREE,globalThis.artifact3d);`;
      if (new TextEncoder().encode(script).length > maxOutputBytes) {
        return response('react_output_too_large', 'Compiled JSX exceeds 400 KiB.');
      }
      if (/<\/?script|<!--/i.test(script)) {
        return response('react_script_text', 'Escape angle brackets in script markup strings with \\x3c.');
      }
      return JSON.stringify({ script });
    } catch (error) {
      if (error instanceof Diagnostic) {
        const message = currentFile !== 'index.jsx' &&
            !error.diagnostic.startsWith(`${currentFile}:`)
          ? `${currentFile}: ${error.diagnostic}`
          : error.diagnostic;
        return response(error.code, message, error.location);
      }
      return response(
        'react_syntax_error',
        formatSyntaxError(error, currentFile),
        error?.loc,
      );
    }
  };
})();

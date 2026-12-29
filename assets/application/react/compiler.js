'use strict';

(() => {
  const reactBinding = '__artifactRuntimeReact';
  const reactDomBinding = '__artifactRuntimeReactDOM';
  const reserved = new Set([reactBinding, reactDomBinding]);
  const reactExports = new Set([
    'Children', 'Component', 'Fragment', 'Profiler', 'PureComponent',
    'StrictMode', 'Suspense', 'cloneElement', 'createContext', 'createElement',
    'createFactory', 'createRef', 'forwardRef', 'isValidElement', 'lazy', 'memo',
    'startTransition', 'useCallback', 'useContext', 'useDebugValue',
    'useDeferredValue', 'useEffect', 'useId', 'useImperativeHandle',
    'useInsertionEffect', 'useLayoutEffect', 'useMemo', 'useReducer', 'useRef',
    'useState', 'useSyncExternalStore', 'useTransition', 'version',
  ]);
  const modules = new Map([
    ['react', { binding: reactBinding, exports: reactExports }],
    ['react-dom/client', { binding: reactDomBinding, exports: new Set(['createRoot']) }],
  ]);

  class Diagnostic extends Error {
    constructor(code, message, location) {
      super(message);
      this.code = code;
      this.diagnostic = message;
      this.location = location;
    }
  }

  function fail(path, code, message) {
    throw new Diagnostic(code, message, path.node.loc?.start);
  }

  function moduleBindings({ types }) {
    function rejectReserved(path) {
      if (reserved.has(path.node.name)) {
        fail(path, 'react_reserved_identifier', 'Use a different identifier.');
      }
    }

    function rejectDynamicImport(path) {
      fail(path, 'react_unsupported_import', 'Use static React imports.');
    }

    function rejectTopLevelAwait(path) {
      if (!path.getFunctionParent()) {
        fail(path, 'react_unsupported_syntax', 'Move await inside an async function.');
      }
    }

    return {
      visitor: {
        Program(path, state) {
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
              fail(entry, 'react_unsupported_export', 'Mount the app with createRoot instead of exporting it.');
            }
            if (!entry.isImportDeclaration()) continue;
            const { source, attributes, assertions, phase, module } = entry.node;
            const dependency = modules.get(source.value);
            if (!dependency || attributes?.length || assertions?.length || phase || module) {
              fail(entry, 'react_unknown_module', 'Only static imports from react and react-dom/client are available.');
            }
            for (const specifier of entry.get('specifiers')) {
              const binding = types.identifier(dependency.binding);
              let value = binding;
              if (specifier.isImportSpecifier()) {
                const { imported } = specifier.node;
                const name = types.isIdentifier(imported) ? imported.name : imported.value;
                if (name !== 'default') {
                  if (!dependency.exports.has(name)) {
                    fail(specifier, 'react_unknown_export', 'This export is not available in the bundled React modules.');
                  }
                  value = types.memberExpression(binding, types.identifier(name));
                }
              }
              declarations.push(types.variableDeclarator(specifier.node.local, value));
            }
            entry.remove();
          }
          if (declarations.length) {
            path.unshiftContainer('body', types.variableDeclaration('const', declarations));
          }
        },
      },
    };
  }

  function response(code, message, location) {
    return JSON.stringify({
      code,
      message,
      line: Number.isInteger(location?.line) ? location.line : null,
      column: Number.isInteger(location?.column) ? location.column + 1 : null,
    });
  }

  globalThis.compileApplicationReact = (source) => {
    if (globalThis.Babel?.version !== '7.29.21') {
      return response('react_compiler_unavailable', 'The local JSX compiler could not be loaded.');
    }
    try {
      const { code } = Babel.transform(source, {
        filename: 'application.jsx',
        sourceType: 'module',
        parserOpts: { createImportExpressions: true },
        plugins: [moduleBindings],
        presets: [['react', {
          runtime: 'classic',
          pragma: `${reactBinding}.createElement`,
          pragmaFrag: `${reactBinding}.Fragment`,
        }]],
        comments: false,
        compact: true,
        generatorOpts: { jsescOption: { isScriptContext: true } },
      });
      const script = `((${reactBinding},${reactDomBinding})=>{'use strict';\n${code}\n})(globalThis.React,Object.freeze({createRoot:globalThis.ReactDOM.createRoot}));`;
      if (new TextEncoder().encode(script).length > 200 * 1024) {
        return response('react_output_too_large', 'Compiled JSX exceeds 200 KiB.');
      }
      if (/<\/?script|<!--/i.test(script)) {
        return response('react_script_text', 'Escape angle brackets in script markup strings with \\x3c.');
      }
      return JSON.stringify({ script });
    } catch (error) {
      if (error instanceof Diagnostic) {
        return response(error.code, error.diagnostic, error.location);
      }
      return response('react_syntax_error', 'Check JSX and JavaScript syntax.', error?.loc);
    }
  };
})();

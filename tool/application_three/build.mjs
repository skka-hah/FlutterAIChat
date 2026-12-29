import {build} from 'esbuild';

const {outputFiles: [bundle]} = await build({
  entryPoints: ['runtime.mjs'],
  bundle: true,
  format: 'iife',
  target: 'es2020',
  minify: true,
  legalComments: 'none',
  supported: {'inline-script': false},
  write: false,
});

// The bundled GLSL keeps its line breaks. Strip trailing horizontal whitespace
// without changing token boundaries or line continuations.
if (/\\[ \t]+$/m.test(bundle.text)) {
  throw new Error('Cannot normalize whitespace after a line continuation.');
}
process.stdout.write(bundle.text.replace(/[ \t]+$/gm, ''));

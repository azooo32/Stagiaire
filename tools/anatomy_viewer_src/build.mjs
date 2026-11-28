// Builds assets/anatomy_viewer/index.html (one file: HTML + CSS + JS inline).
import { build } from 'esbuild';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(here, '../../assets/anatomy_viewer/index.html');

const result = await build({
  entryPoints: [resolve(here, 'src/main.js')],
  bundle: true,
  format: 'iife',
  minify: true,
  target: ['es2019', 'safari14', 'chrome80'],
  legalComments: 'eof',
  write: false,
});
const js = result.outputFiles[0].text;
if (js.includes('</script')) throw new Error('bundle contains </script');
const html = readFileSync(resolve(here, 'src/template.html'), 'utf8')
  .replace('/*__BUNDLE__*/', () => js);
mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, html);
console.log(`wrote ${out} (${(html.length / 1024).toFixed(1)} KB)`);

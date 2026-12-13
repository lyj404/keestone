import {cp, mkdir} from 'node:fs/promises';

await mkdir('dist', {recursive: true});
await Promise.all(
  ['manifest.json', 'popup.html', 'popup.css', '_locales', 'icons'].map((path) =>
    cp(path, `dist/${path}`, {recursive: true}),
  ),
);

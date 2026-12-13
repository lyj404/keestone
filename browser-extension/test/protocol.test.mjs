import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';

import {httpsOrigin} from '../dist/js/protocol.js';

const read = (name) => readFileSync(new URL(`../${name}`, import.meta.url), 'utf8');

test('manifest is bound to the host allowlist and has scoped page access', () => {
  const manifest = JSON.parse(read('dist/manifest.json'));
  const prefix = createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex').slice(0, 32);
  const id = [...prefix].map((n) => String.fromCharCode(97 + Number.parseInt(n, 16))).join('');
  assert.equal(id, read('extension-id.txt').trim());
  assert.equal(manifest.manifest_version, 3);
  assert.equal(manifest.host_permissions, undefined);
  assert.equal(manifest.content_scripts, undefined);
  assert.equal(manifest.externally_connectable, undefined);
});

test('browser origin uses the browser-normalized HTTPS host and effective port', () => {
  assert.equal(httpsOrigin('https://Example.com/path?value=1#section'), 'https://example.com:443');
  assert.equal(httpsOrigin('https://example.com:8443'), 'https://example.com:8443');
  assert.equal(httpsOrigin('https://[::1]'), 'https://[::1]:443');
  assert.equal(httpsOrigin('http://example.com'), null);
  assert.equal(httpsOrigin('https://example.com:65536'), null);
  assert.equal(httpsOrigin('https://example.com@other.example/'), null);
  assert.equal(httpsOrigin('chrome://settings'), null);
});

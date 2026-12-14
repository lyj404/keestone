import { execFileSync } from 'node:child_process';
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { parseArgs } from 'node:util';

const hostName = 'com.keestone.browser';
const browsers = ['chrome', 'chromium'];
const isWindows = process.platform === 'win32';
const hostBinary = isWindows ? 'keestone-browser-host.exe' : 'keestone-browser-host';
const linuxDirs = { chrome: 'google-chrome', chromium: 'chromium' };
const macDirs = { chrome: join('Google', 'Chrome'), chromium: 'Chromium' };
const windowsKeys = { chrome: 'Google\\Chrome', chromium: 'Chromium' };
const usage = `Usage: node native/keestone-browser-host/native-host.mjs <install|uninstall>
  [--browser <all|chrome|chromium>] [--binary <path>] [--user-data-dir <path>]

Install requires --binary. A custom --user-data-dir requires a specific
browser and is available on Linux and macOS.`;

function manifestPath(browser, userDataDir) {
  let profile = userDataDir;
  if (profile === undefined) {
    if (isWindows) {
      const localAppData = process.env.LOCALAPPDATA;
      if (!localAppData) throw new Error('LOCALAPPDATA is unavailable');
      profile = join(localAppData, 'KeeStoneBrowser', browser);
    } else if (process.platform === 'darwin') {
      profile = join(homedir(), 'Library', 'Application Support', macDirs[browser]);
    } else {
      const config = process.env.CHROME_CONFIG_HOME || process.env.XDG_CONFIG_HOME ||
        join(homedir(), '.config');
      profile = join(config, linuxDirs[browser]);
    }
  }
  return resolve(profile, 'NativeMessagingHosts', `${hostName}.json`);
}

function updateWindowsRegistry(action, browser, manifest) {
  // Read and write Unicode paths through the registry API. Keep the default
  // value intact on uninstall if it points to a different installation.
  const script = `
    $ErrorActionPreference = 'Stop'
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
    $keyName = $env:KEESTONE_NATIVE_HOST_KEY
    $manifest = $env:KEESTONE_NATIVE_HOST_MANIFEST
    try {
      if ($env:KEESTONE_NATIVE_HOST_ACTION -eq 'install') {
        $key = $registry.CreateSubKey($keyName)
        try {
          $key.SetValue('', $manifest, [Microsoft.Win32.RegistryValueKind]::String)
        } finally {
          $key.Dispose()
        }
      } else {
        $key = $registry.OpenSubKey($keyName)
        if ($null -ne $key) {
          try {
            $registered = $key.GetValue('', $null, 'DoNotExpandEnvironmentNames')
          } finally {
            $key.Dispose()
          }
          if ($registered -eq $manifest) {
            $registry.DeleteSubKey($keyName, $false)
          }
        }
      }
    } finally {
      $registry.Dispose()
    }
  `;
  execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script], {
    env: {
      ...process.env,
      KEESTONE_NATIVE_HOST_ACTION: action,
      KEESTONE_NATIVE_HOST_KEY: `Software\\${windowsKeys[browser]}\\NativeMessagingHosts\\${hostName}`,
      KEESTONE_NATIVE_HOST_MANIFEST: manifest,
    },
    stdio: ['ignore', 'ignore', 'inherit'],
    windowsHide: true,
  });
}

function install(selectedBrowsers, binary, userDataDir) {
  const source = realpathSync(binary);
  const extensionId = readFileSync(new URL('./extension-id.txt', import.meta.url), 'utf8').trim();
  if (process.platform === 'darwin') {
    mkdirSync(join(homedir(), '.keestone-browser'), { recursive: true, mode: 0o700 });
  }
  for (const browser of selectedBrowsers) {
    const path = manifestPath(browser, userDataDir);
    const directory = dirname(path);
    const destination = join(directory, hostBinary);
    const manifest = {
      name: hostName,
      description: 'KeeStone desktop browser connection',
      path: destination,
      type: 'stdio',
      allowed_origins: [`chrome-extension://${extensionId}/`],
    };
    mkdirSync(directory, { recursive: true });
    const staging = mkdtempSync(join(directory, '.keestone-host-'));
    try {
      const stagedHost = join(staging, hostBinary);
      const stagedManifest = join(staging, `${hostName}.json`);
      copyFileSync(source, stagedHost);
      chmodSync(stagedHost, 0o700);
      writeFileSync(stagedManifest, `${JSON.stringify(manifest, null, 2)}\n`, { mode: 0o600 });
      renameSync(stagedHost, destination);
      renameSync(stagedManifest, path);
    } finally {
      rmSync(staging, { recursive: true, force: true });
    }
    if (isWindows) updateWindowsRegistry('install', browser, path);
    console.log(path);
  }
}

function uninstall(selectedBrowsers, userDataDir) {
  for (const browser of selectedBrowsers) {
    const path = manifestPath(browser, userDataDir);
    if (isWindows) updateWindowsRegistry('uninstall', browser, path);
    rmSync(path, { force: true });
    rmSync(join(dirname(path), hostBinary), { force: true });
  }
}

function main() {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      help: { type: 'boolean', short: 'h' },
      browser: { type: 'string', default: 'all' },
      binary: { type: 'string' },
      'user-data-dir': { type: 'string' },
    },
  });
  if (values.help) {
    console.log(usage);
    return;
  }
  const [action] = positionals;
  if (positionals.length !== 1 || (action !== 'install' && action !== 'uninstall')) {
    throw new Error('Specify either install or uninstall');
  }
  if (!['linux', 'darwin', 'win32'].includes(process.platform)) {
    throw new Error('Supported platforms are Windows, Linux, and macOS');
  }
  const { browser, binary, 'user-data-dir': userDataDir } = values;
  if (browser !== 'all' && !browsers.includes(browser)) {
    throw new Error('--browser must be all, chrome, or chromium');
  }
  if (userDataDir !== undefined && isWindows) {
    throw new Error('Windows registration applies to all browser profiles');
  }
  if (userDataDir !== undefined && browser === 'all') {
    throw new Error('--user-data-dir requires a specific --browser');
  }
  const selectedBrowsers = browser === 'all' ? browsers : [browser];
  if (action === 'install') {
    if (!binary) throw new Error('--binary is required for install');
    install(selectedBrowsers, binary, userDataDir);
  } else {
    uninstall(selectedBrowsers, userDataDir);
  }
}

try {
  main();
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

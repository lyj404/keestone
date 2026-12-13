#!/usr/bin/env python3
"""Register the development Native Messaging host for this Linux user."""

import argparse
import json
import os
from pathlib import Path
import shutil
import tempfile


HOST_NAME = 'com.keestone.browser'
BROWSER_DIRS = {'chrome': 'google-chrome', 'chromium': 'chromium'}
HOST_BINARY = 'keestone-browser-host'


def manifest_path(browser, user_data_dir):
    if user_data_dir is not None:
        return user_data_dir / 'NativeMessagingHosts' / f'{HOST_NAME}.json'
    config = Path(os.environ.get('CHROME_CONFIG_HOME') or
                  os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config')
    return config / BROWSER_DIRS[browser] / 'NativeMessagingHosts' / f'{HOST_NAME}.json'


def install(browsers, binary, user_data_dir):
    extension_dir = Path(__file__).resolve().parents[1]
    extension_id = (extension_dir / 'extension-id.txt').read_text().strip()
    source = binary.resolve(strict=True)
    for browser in browsers:
        path = manifest_path(browser, user_data_dir).absolute()
        path.parent.mkdir(parents=True, exist_ok=True)
        destination = path.with_name(HOST_BINARY)
        with tempfile.TemporaryDirectory(dir=path.parent) as staging:
            host = Path(staging) / HOST_BINARY
            shutil.copyfile(source, host)
            host.chmod(0o700)
            host.replace(destination)

        manifest = {
            'name': HOST_NAME,
            'description': 'KeeStone desktop browser connection',
            'path': str(destination),
            'type': 'stdio',
            'allowed_origins': [f'chrome-extension://{extension_id}/'],
        }
        with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as output:
            try:
                json.dump(manifest, output, indent=2)
                output.write('\n')
                output.close()
                Path(output.name).replace(path)
            finally:
                Path(output.name).unlink(missing_ok=True)
        print(path)


def uninstall(browsers, user_data_dir):
    for browser in browsers:
        path = manifest_path(browser, user_data_dir)
        path.unlink(missing_ok=True)
        path.with_name(HOST_BINARY).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('install', 'uninstall'))
    parser.add_argument('--browser', choices=('all', *BROWSER_DIRS), default='all')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--user-data-dir', type=Path)
    args = parser.parse_args()
    if args.user_data_dir is not None and args.browser == 'all':
        parser.error('--user-data-dir requires a specific --browser')
    browsers = list(BROWSER_DIRS) if args.browser == 'all' else [args.browser]
    if args.action == 'install':
        if args.binary is None:
            parser.error('--binary is required for install')
        install(browsers, args.binary, args.user_data_dir)
    else:
        uninstall(browsers, args.user_data_dir)


if __name__ == '__main__':
    main()

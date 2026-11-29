#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
output=${1:-"$root/build/harmonyos/croon-harmonyos-unsigned.hap"}
[[ $output = /* ]] || output="$root/$output"
if ! flutter build hap --help >/dev/null 2>&1; then
  echo 'HarmonyOS build requires Flutter OHOS 3.47.9 on PATH and the HarmonyOS SDK.' >&2
  exit 1
fi
work=$(mktemp -d)
trap 'python3 -c "import pathlib, shutil, sys; shutil.rmtree(pathlib.Path(sys.argv[1]))" "$work"' EXIT

rsync -a --exclude=.git --exclude=build --exclude=.dart_tool \
  --exclude=.flutter-plugins-dependencies --exclude=pubspec_overrides.yaml \
  "$root/" "$work/"
cd "$work"
python3 - <<'PY'
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import re
import subprocess

plugins = json.loads(Path('ohos/flutter_plugins.json').read_text())

def checkout(item):
    name, plugin = item
    dest = Path('.dart_tool/croon-ohos-plugins') / name
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run(['git', 'init', '-q', str(dest)], check=True, timeout=30)
    for attempt in range(2):
        try:
            subprocess.run(['git', '-C', str(dest), '-c', 'http.lowSpeedLimit=1024',
                            '-c', 'http.lowSpeedTime=20', 'fetch', '-q', '--depth=1',
                            plugin['url'], plugin['ref']], check=True, timeout=180)
            break
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if attempt == 1:
                raise
    subprocess.run(['git', '-C', str(dest), 'checkout', '-q', '--detach', 'FETCH_HEAD'],
                   check=True, timeout=30)

with ThreadPoolExecutor(max_workers=4) as pool:
    list(pool.map(checkout, (item for item in plugins.items() if not item[1].get('from'))))

paths = []
for name, plugin in plugins.items():
    package = Path('.dart_tool/croon-ohos-plugins') / plugin.get('from', name) / plugin.get('path', '')
    if not (package / 'pubspec.yaml').is_file():
        raise FileNotFoundError(package)
    paths.append((f"  {name}:\n    path: {package.as_posix()}\n", plugin['add']))
Path('pubspec_overrides.yaml').write_text(
    'dependency_overrides:\n' + ''.join(line for line, _ in paths)
)
spec = Path('pubspec.yaml')
spec.write_text(spec.read_text().replace(
    '\ndependencies:\n',
    '\ndependencies:\n' + ''.join(line for line, add in paths if add),
    1,
))
name, code = re.search(r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)$', spec.read_text(), re.M).groups()
manifest = Path('ohos/AppScope/app.json5')
data = json.loads(manifest.read_text())
data['app']['versionName'] = name
data['app']['versionCode'] = int(code)
manifest.write_text(json.dumps(data, indent=2) + '\n')
PY
flutter pub get
flutter analyze --no-pub lib
# An unsigned HAP is the portable artifact; signing is done by DevEco Studio or CI credentials.
flutter build hap --release --no-codesign --target-platform=ohos-arm64 --no-pub
hap=ohos/entry/build/default/outputs/default/entry-default-unsigned.hap
test -s "$hap"
unzip -tq "$hap"
mkdir -p "$(dirname "$output")"
cp "$hap" "$output"

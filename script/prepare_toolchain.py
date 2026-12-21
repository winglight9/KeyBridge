"""Work around stale files in mixed Command Line Tools, without editing the installation."""
from pathlib import Path
import json
import shutil
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
compiler = Path(subprocess.check_output(['xcrun', '--find', 'swiftc'], text=True).strip())
toolchain = compiler.parent.parent
pm = toolchain / 'lib/swift/pm/ManifestAPI'
destination = root / 'work/toolchain'
destination.mkdir(parents=True, exist_ok=True)
module = pm / 'PackageDescription.swiftmodule'
def compiler_version(path):
    return next((line for line in path.read_text().splitlines() if line.startswith('// swift-compiler-version:')), '')
def has_version_mismatch(mod_dir):
    if not mod_dir.exists():
        return False
    for public in sorted(mod_dir.glob('*-apple-macos.swiftinterface')):
        if public.name.endswith('.private.swiftinterface'):
            continue
        private = public.with_name(public.stem + '.private.swiftinterface')
        if private.exists() and compiler_version(public) != compiler_version(private):
            return True
    return False
local_pm = destination / 'ManifestAPI'
manifest_marker = destination / 'use-manifest-overlay'
if has_version_mismatch(module):
    if local_pm.exists():
        shutil.rmtree(local_pm)
    local_pm.mkdir(parents=True, exist_ok=True)
    dylib = pm / 'libPackageDescription.dylib'
    if dylib.exists():
        shutil.copy2(dylib, local_pm)
    for name in ['PackageDescription.swiftmodule', 'CompilerPluginSupport.swiftmodule']:
        src = pm / name
        if not src.exists():
            continue
        target = local_pm / name
        target.mkdir(exist_ok=True)
        for file in src.iterdir():
            if '.private.' not in file.name:
                shutil.copy2(file, target / file.name)
    manifest_marker.touch()
else:
    if manifest_marker.exists():
        manifest_marker.unlink()
    if local_pm.exists():
        shutil.rmtree(local_pm)

old_map = toolchain / 'include/swift/module.modulemap'
new_map = toolchain / 'include/swift/bridging.modulemap'
overlay_json = destination / 'overlay.json'
empty = destination / 'empty.modulemap'
if old_map.exists() and new_map.exists() and 'module SwiftBridging' in old_map.read_text() and 'module SwiftBridging' in new_map.read_text():
    empty.write_text('// Duplicate legacy module map hidden only for this build.\n')
    overlay_json.write_text(json.dumps({'version':0, 'roots':[
        {'type':'file', 'name':str(old_map), 'external-contents':str(empty)}
    ]}))
else:
    if overlay_json.exists():
        overlay_json.unlink()
    if empty.exists():
        empty.unlink()

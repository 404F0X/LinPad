#!/usr/bin/env python3
"""Derive a runtime app from LinPad's build graph, without building DesktopKit."""
import copy
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]


def identifier(name):
    return hashlib.sha256(('SillyTavernRuntime:' + name).encode()).hexdigest()[:24].upper()


def derive(source):
    project = copy.deepcopy(source)
    objects = project['objects']
    target_id, target = next((k, v) for k, v in objects.items()
                             if v.get('isa') == 'PBXNativeTarget' and v.get('name') == 'iSH-ARM64')
    target['packageProductDependencies'] = []
    # Remove the package from the project as well: Xcode should not resolve or build it.
    package_ids = {k for k, v in objects.items() if v.get('isa') == 'XCLocalSwiftPackageReference'
                   and v.get('relativePath') == 'desktop/DesktopKit'}
    root = objects[project['rootObject']]
    root['packageReferences'] = [k for k in root.get('packageReferences', []) if k not in package_ids]
    for phase_id in list(target['buildPhases']):
        phase = objects[phase_id]
        kind = phase['isa']
        if kind == 'PBXSourcesBuildPhase':
            phase['files'] = [k for k in phase['files']
                              if not objects[objects[k].get('fileRef', '')].get('path', '').endswith('.swift')]
            file_id = identifier('SillyTavernViewController.m')
            build_id = identifier('SillyTavernViewController.m:build')
            objects[file_id] = {'isa': 'PBXFileReference', 'lastKnownFileType': 'sourcecode.c.objc',
                                'path': 'app/SillyTavernViewController.m', 'sourceTree': 'SOURCE_ROOT'}
            objects[build_id] = {'isa': 'PBXBuildFile', 'fileRef': file_id}
            objects[root['mainGroup']]['children'].append(file_id)
            phase['files'].append(build_id)
        elif kind == 'PBXFrameworksBuildPhase':
            phase['files'] = [k for k in phase['files']
                              if objects.get(objects[k].get('productRef'), {}).get('productName') != 'DesktopKit']
        elif phase.get('name') == 'Download Root':
            phase['shellScript'] = ('set -eu\n'
                'source_image="$SRCROOT/runtime/sillytavern/out/root.tar.gz"\n'
                '[ -s "$source_image" ] || { echo "error: Run runtime/sillytavern/build-rootfs.sh first"; exit 1; }\n'
                'cp "$source_image" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/root.tar.gz"\n')
            phase['inputPaths'] = ['$(SRCROOT)/runtime/sillytavern/out/root.tar.gz']
        elif phase.get('name') == 'Bundle Repair Kit' or (kind == 'PBXCopyFilesBuildPhase' and str(phase.get('dstSubfolderSpec')) == '13'):
            # File-provider extensions and the GUI repair kit belong to the desktop app.
            target['buildPhases'].remove(phase_id)

    config_id = identifier('Runtime.xcconfig')
    objects[config_id] = {'isa': 'PBXFileReference', 'lastKnownFileType': 'text.xcconfig',
                          'path': 'runtime/sillytavern/Runtime.xcconfig', 'sourceTree': 'SOURCE_ROOT'}
    objects[root['mainGroup']]['children'].append(config_id)
    for key in objects[target['buildConfigurationList']]['buildConfigurations']:
        config = objects[key]
        config['baseConfigurationReference'] = config_id
        config['buildSettings'].update({'PRODUCT_NAME': 'LinPad Runtime',
                                       'SWIFT_OBJC_BRIDGING_HEADER': ''})
    objects[target['productReference']]['path'] = 'LinPad Runtime.app'
    products = {k for k, v in objects.items() if v.get('isa') == 'XCSwiftPackageProductDependency'
                and v.get('package') in package_ids}
    obsolete = package_ids | products | {
        k for k, v in objects.items() if v.get('isa') == 'PBXBuildFile' and v.get('productRef') in products
    }
    for key in obsolete:
        objects.pop(key)
    return project, target_id


def openstep(value, indent=0):
    pad = '\t' * indent
    if isinstance(value, dict):
        return '{\n' + ''.join('\t' * (indent + 1) + json.dumps(k) + ' = ' + openstep(v, indent + 1) + ';\n'
                              for k, v in value.items()) + pad + '}'
    if isinstance(value, list):
        return '(\n' + ''.join('\t' * (indent + 1) + openstep(v, indent + 1) + ',\n' for v in value) + pad + ')'
    return json.dumps(str(value), ensure_ascii=False)


def write_project(source):
    project, target_id = derive(source)
    output = ROOT / 'SillyTavernRuntime.xcodeproj'
    schemes = output / 'xcshareddata/xcschemes'
    schemes.mkdir(parents=True, exist_ok=True)
    (output / 'project.pbxproj').write_text('// !$*UTF8*$!\n' + openstep(project) + '\n')
    scheme = ET.Element('Scheme', LastUpgradeVersion='1600', version='1.3')
    build = ET.SubElement(scheme, 'BuildAction', parallelizeBuildables='YES', buildImplicitDependencies='YES')
    entries = ET.SubElement(build, 'BuildActionEntries')
    entry = ET.SubElement(entries, 'BuildActionEntry', buildForTesting='YES', buildForRunning='YES',
                          buildForProfiling='YES', buildForArchiving='YES', buildForAnalyzing='YES')
    reference = dict(BuildableIdentifier='primary', BlueprintIdentifier=target_id,
                     BuildableName='LinPad Runtime.app', BlueprintName='iSH-ARM64',
                     ReferencedContainer='container:SillyTavernRuntime.xcodeproj')
    ET.SubElement(entry, 'BuildableReference', **reference)
    launch = ET.SubElement(scheme, 'LaunchAction', buildConfiguration='Release',
                           selectedDebuggerIdentifier='Xcode.DebuggerFoundation.Debugger.LLDB',
                           selectedLauncherIdentifier='Xcode.IDEFoundation.Launcher.LLDB')
    runnable = ET.SubElement(launch, 'BuildableProductRunnable', runnableDebuggingMode='0')
    ET.SubElement(runnable, 'BuildableReference', **reference)
    ET.SubElement(scheme, 'ArchiveAction', buildConfiguration='Release', revealArchiveInOrganizer='YES')
    ET.ElementTree(scheme).write(schemes / 'SillyTavernRuntime.xcscheme', encoding='utf-8', xml_declaration=True)

    with (ROOT / 'app/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'] = False
    for configurations in info['UIApplicationSceneManifest']['UISceneConfigurations'].values():
        for config in configurations:
            config.pop('UISceneStoryboardFile', None)
    info.pop('UIMainStoryboardFile', None)
    info.pop('fuc', None)  # The original app's preprocessor-only alternate-icons placeholder.
    info['UIBackgroundModes'] = []
    out = ROOT / 'runtime/sillytavern/out'
    out.mkdir(parents=True, exist_ok=True)
    with (out / 'Info.plist').open('wb') as stream:
        plistlib.dump(info, stream)
    print(output)


if __name__ == '__main__':
    # plutil is included with macOS; no Python packages are required on the build Mac.
    raw = subprocess.check_output(['plutil', '-convert', 'json', '-o', '-',
                                    str(ROOT / 'iSH.xcodeproj/project.pbxproj')])
    write_project(json.loads(raw))

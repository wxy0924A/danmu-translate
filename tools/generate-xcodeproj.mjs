// Generates a deterministic, dependency-free Xcode project for DanmuTranslate.
// Usage: node tools/generate-xcodeproj.mjs
// Run from anywhere; paths are resolved relative to the repository root.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const projectDir = path.join(root, 'DanmuTranslate.xcodeproj');

const id = (key) => crypto.createHash('md5').update(key).digest('hex').slice(0, 24).toUpperCase();
const q = (s) => `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;

const appSources = [
  ['App', 'KeychainStore.swift'],
  ['App', 'AppSettings.swift'],
  ['App', 'DanmuTranslateApp.swift'],
  ['Pipeline', 'TranslationContract.swift'],
  ['Pipeline', 'TranslationValidator.swift'],
  ['Pipeline', 'SubtitleStore.swift'],
  ['Pipeline', 'LanguageHeuristic.swift'],
  ['Pipeline', 'TextTracker.swift'],
  ['Pipeline', 'OCRService.swift'],
  ['Pipeline', 'DeepSeekClient.swift'],
  ['Pipeline', 'PipelineController.swift'],
  ['PiP', 'SubtitlePiPPictureView.swift'],
  ['PiP', 'SubtitlePiPController.swift'],
  ['Views', 'Theme.swift'],
  ['Views', 'ROIEditorSheet.swift'],
  ['Views', 'HomeView.swift'],
  ['Views', 'SettingsView.swift'],
  ['Views', 'SystemBroadcastPicker.swift'],
];
const sharedSources = ['SharedConstants.swift', 'ROIConfig.swift', 'FrameRing.swift'];
const extensionSources = [['', 'SampleHandler.swift']];

const APP = id('target:app');
const EXT = id('target:ext');
const PROJECT = id('project');
const APP_PRODUCT = id('product:app');
const EXT_PRODUCT = id('product:ext');
const MAIN_GROUP = id('group:main');
const PRODUCTS_GROUP = id('group:products');

const objects = [];

// PBXBuildFile helpers
const appSourceBuildFiles = [];
const extSourceBuildFiles = [];
for (const [dir, file] of appSources) {
  const refKey = `fileref:app:${dir}/${file}`;
  appSourceBuildFiles.push({ key: `buildfile:app:${dir}/${file}`, ref: id(refKey), label: `${dir}/${file}` });
}
for (const file of sharedSources) {
  appSourceBuildFiles.push({ key: `buildfile:app:Shared/${file}`, ref: id(`fileref:shared:${file}`), label: `Shared/${file}` });
}
for (const [dir, file] of extensionSources) {
  extSourceBuildFiles.push({ key: `buildfile:ext:${dir ? dir + '/' : ''}${file}`, ref: id(`fileref:ext:${dir ? dir + '/' : ''}${file}`), label: `${dir ? dir + '/' : ''}${file}` });
}
for (const file of sharedSources) {
  extSourceBuildFiles.push({ key: `buildfile:ext:Shared/${file}`, ref: id(`fileref:shared:${file}`), label: `Shared/${file}` });
}
const APP_ASSET_BUILD = id('buildfile:app:assets');
const EMBED_BUILD = id('buildfile:embed:ext');

for (const b of [...appSourceBuildFiles, ...extSourceBuildFiles]) {
  objects.push(`${id(b.key)} /* ${b.label} in Sources */ = {isa = PBXBuildFile; fileRef = ${b.ref} /* ${b.label} */; };`);
}
objects.push(`${APP_ASSET_BUILD} /* Assets.xcassets in Resources */ = {isa = PBXBuildFile; fileRef = ${id('fileref:app:assets')} /* Assets.xcassets */; };`);
objects.push(`${EMBED_BUILD} /* DanmuBroadcast.appex in Embed App Extensions */ = {isa = PBXBuildFile; fileRef = ${EXT_PRODUCT} /* DanmuBroadcast.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };`);

// PBXFileReference objects
objects.push(`${id('fileref:app:DanmuTranslate/Info.plist')} /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; };`);
objects.push(`${id('fileref:app:DanmuTranslate/DanmuTranslate.entitlements')} /* DanmuTranslate.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = DanmuTranslate.entitlements; sourceTree = "<group>"; };`);
objects.push(`${id('fileref:app:assets')} /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>"; };`);
for (const [dir, file] of appSources) {
  objects.push(`${id(`fileref:app:${dir}/${file}`)} /* ${file} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ${q(file)}; sourceTree = "<group>"; };`);
}
objects.push(`${id('fileref:ext:SampleHandler.swift')} /* SampleHandler.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SampleHandler.swift; sourceTree = "<group>"; };`);
objects.push(`${id('fileref:ext:Info.plist')} /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; };`);
objects.push(`${id('fileref:ext:DanmuBroadcast.entitlements')} /* DanmuBroadcast.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = DanmuBroadcast.entitlements; sourceTree = "<group>"; };`);
for (const file of sharedSources) {
  objects.push(`${id(`fileref:shared:${file}`)} /* ${file} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ${q(file)}; sourceTree = "<group>"; };`);
}
objects.push(`${APP_PRODUCT} /* DanmuTranslate.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = DanmuTranslate.app; sourceTree = BUILT_PRODUCTS_DIR; };`);
objects.push(`${EXT_PRODUCT} /* DanmuBroadcast.appex */ = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = DanmuBroadcast.appex; sourceTree = BUILT_PRODUCTS_DIR; };`);

// PBXGroup objects
const groupKey = (g) => id(`group:${g}`);
function group(key, name, children, p) {
  const lines = children.map((c) => c).join(',\n\t\t\t\t');
  const pathLine = p ? ` path = ${q(p)};` : '';
  objects.push(`${groupKey(key)} /* ${name || p || key} */ = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t\t${lines}\n\t\t\t);\n\t\t\t${name ? `name = ${q(name)};` : ''}${pathLine}\n\t\t\tsourceTree = "<group>";\n\t\t};`);
}
const appSubGroups = [];
for (const dir of ['App', 'Pipeline', 'PiP', 'Views']) {
  const children = appSources.filter(([d]) => d === dir).map(([d, f]) => `${id(`fileref:app:${d}/${f}`)} /* ${f} */`);
  group(`app:${dir}`, dir, children, dir);
  appSubGroups.push({ id: groupKey(`app:${dir}`), label: dir });
}
group('app', null, [
  ...appSubGroups.map((g) => `${g.id} /* ${g.label} */`),
  `${id('fileref:app:assets')} /* Assets.xcassets */`,
  `${id('fileref:app:DanmuTranslate/Info.plist')} /* Info.plist */`,
  `${id('fileref:app:DanmuTranslate/DanmuTranslate.entitlements')} /* DanmuTranslate.entitlements */`,
], 'DanmuTranslate');
group('ext', null, [
  `${id('fileref:ext:SampleHandler.swift')} /* SampleHandler.swift */`,
  `${id('fileref:ext:Info.plist')} /* Info.plist */`,
  `${id('fileref:ext:DanmuBroadcast.entitlements')} /* DanmuBroadcast.entitlements */`,
], 'DanmuBroadcast');
group('shared', null, sharedSources.map((f) => `${id(`fileref:shared:${f}`)} /* ${f} */`), 'Shared');
group('products', 'Products', [`${APP_PRODUCT} /* DanmuTranslate.app */`, `${EXT_PRODUCT} /* DanmuBroadcast.appex */`], null);
group('main', null, [
  `${groupKey('app')} /* DanmuTranslate */`,
  `${groupKey('ext')} /* DanmuBroadcast */`,
  `${groupKey('shared')} /* Shared */`,
  `${PRODUCTS_GROUP} /* Products */`,
], null);

// Target dependency objects for embedding the broadcast extension.
const APP_DEP = id('dependency:app->ext');
const APP_PROXY = id('proxy:app->ext');
objects.push(`${APP_PROXY} /* PBXContainerItemProxy */ = {\n\t\t\tisa = PBXContainerItemProxy;\n\t\t\tcontainerPortal = ${PROJECT} /* Project object */;\n\t\t\tproxyType = 1;\n\t\t\tremoteGlobalIDString = ${EXT};\n\t\t\tremoteInfo = DanmuBroadcast;\n\t\t};`);
objects.push(`${APP_DEP} /* PBXTargetDependency */ = {\n\t\t\tisa = PBXTargetDependency;\n\t\t\ttarget = ${EXT} /* DanmuBroadcast */;\n\t\t\ttargetProxy = ${APP_PROXY} /* PBXContainerItemProxy */;\n\t\t};`);

// Build phases
const phase = (name, isa, files, extra = '') => {
  const idv = id(`phase:${name}`);
  const fileLines = files.map((f) => `\t\t\t\t${f.id} /* ${f.label} */,`).join('\n');
  objects.push(`${idv} /* ${name} */ = {\n\t\t\tisa = ${isa};\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n${fileLines}${fileLines ? '\n' : ''}\t\t\t);\n${extra || ''}\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};`);
  return idv;
};
const APP_SOURCES_PHASE = phase('App Sources', 'PBXSourcesBuildPhase', appSourceBuildFiles.map((b) => ({ id: id(b.key), label: b.label })));
const APP_FRAMEWORKS_PHASE = phase('App Frameworks', 'PBXFrameworksBuildPhase', []);
const APP_RESOURCES_PHASE = phase('App Resources', 'PBXResourcesBuildPhase', [{ id: APP_ASSET_BUILD, label: 'Assets.xcassets' }]);
const APP_EMBED_PHASE = phase('Embed App Extensions', 'PBXCopyFilesBuildPhase', [{ id: EMBED_BUILD, label: 'DanmuBroadcast.appex' }], '\t\t\tdstPath = "";\n\t\t\tdstSubfolderSpec = 13;\n\t\t\tname = "Embed App Extensions";\n');
const EXT_SOURCES_PHASE = phase('Ext Sources', 'PBXSourcesBuildPhase', extSourceBuildFiles.map((b) => ({ id: id(b.key), label: b.label })));
const EXT_FRAMEWORKS_PHASE = phase('Ext Frameworks', 'PBXFrameworksBuildPhase', []);
const EXT_RESOURCES_PHASE = phase('Ext Resources', 'PBXResourcesBuildPhase', []);

// Build configurations
const projectCommon = {
  ALWAYS_SEARCH_USER_PATHS: 'NO',
  CLANG_ANALYZER_NONNULL: 'YES',
  CLANG_ANALYZER_NUMBER_OBJECT_CONVERSION: 'YES_AGGRESSIVE',
  CLANG_CXX_LANGUAGE_STANDARD: 'gnu++20',
  CLANG_ENABLE_MODULES: 'YES',
  CLANG_ENABLE_OBJC_ARC: 'YES',
  CLANG_ENABLE_OBJC_WEAK: 'YES',
  CLANG_WARN_BLOCK_CAPTURE_AUTORELEASING: 'YES',
  CLANG_WARN_BOOL_CONVERSION: 'YES',
  CLANG_WARN_COMMA: 'YES',
  CLANG_WARN_CONSTANT_CONVERSION: 'YES',
  CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS: 'YES',
  CLANG_WARN_DIRECT_OBJC_ISA_USAGE: 'YES_ERROR',
  CLANG_WARN_DOCUMENTATION_COMMENTS: 'YES',
  CLANG_WARN_EMPTY_BODY: 'YES',
  CLANG_WARN_ENUM_CONVERSION: 'YES',
  CLANG_WARN_INFINITE_RECURSION: 'YES',
  CLANG_WARN_INT_CONVERSION: 'YES',
  CLANG_WARN_NON_LITERAL_NULL_CONVERSION: 'YES',
  CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF: 'YES',
  CLANG_WARN_OBJC_LITERAL_CONVERSION: 'YES',
  CLANG_WARN_OBJC_ROOT_CLASS: 'YES_ERROR',
  CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER: 'YES',
  CLANG_WARN_RANGE_LOOP_ANALYSIS: 'YES',
  CLANG_WARN_STRICT_PROTOTYPES: 'YES',
  CLANG_WARN_SUSPICIOUS_MOVE: 'YES',
  CLANG_WARN_UNGUARDED_AVAILABILITY: 'YES_AGGRESSIVE',
  CLANG_WARN_UNREACHABLE_CODE: 'YES',
  CLANG_WARN__DUPLICATE_METHOD_MATCH: 'YES',
  CODE_SIGN_STYLE: 'Automatic',
  COPY_PHASE_STRIP: 'NO',
  CURRENT_PROJECT_VERSION: '1',
  DEVELOPMENT_LANGUAGE: 'zh-Hans',
  ENABLE_USER_SCRIPT_SANDBOXING: 'YES',
  ENABLE_STRICT_OBJC_MSGSEND: 'YES',
  GCC_C_LANGUAGE_STANDARD: 'gnu17',
  GCC_NO_COMMON_BLOCKS: 'YES',
  GCC_WARN_64_TO_32_BIT_CONVERSION: 'YES',
  GCC_WARN_ABOUT_RETURN_TYPE: 'YES_ERROR',
  GCC_WARN_UNDECLARED_SELECTOR: 'YES',
  GCC_WARN_UNINITIALIZED_AUTOS: 'YES_AGGRESSIVE',
  GCC_WARN_UNUSED_FUNCTION: 'YES',
  GCC_WARN_UNUSED_VARIABLE: 'YES',
  IPHONEOS_DEPLOYMENT_TARGET: '17.0',
  MARKETING_VERSION: '1.0',
  MTL_FAST_MATH: 'YES',
  SDKROOT: 'iphoneos',
  SUPPORTS_MACCATALYST: 'NO',
  SWIFT_VERSION: '5.0',
  TARGETED_DEVICE_FAMILY: '1',
};
const projectDebug = {
  ...projectCommon,
  DEBUG_INFORMATION_FORMAT: 'dwarf',
  ENABLE_TESTABILITY: 'YES',
  GCC_DYNAMIC_NO_PIC: 'NO',
  GCC_OPTIMIZATION_LEVEL: '0',
  GCC_PREPROCESSOR_DEFINITIONS: ['DEBUG=1', '$(inherited)'],
  MTL_ENABLE_DEBUG_INFO: 'INCLUDE_SOURCE',
  ONLY_ACTIVE_ARCH: 'YES',
  SWIFT_ACTIVE_COMPILATION_CONDITIONS: ['DEBUG', '$(inherited)'],
  SWIFT_OPTIMIZATION_LEVEL: '-Onone',
};
const projectRelease = {
  ...projectCommon,
  DEBUG_INFORMATION_FORMAT: 'dwarf-with-dsym',
  ENABLE_NS_ASSERTIONS: 'NO',
  SWIFT_COMPILATION_MODE: 'wholemodule',
  SWIFT_OPTIMIZATION_LEVEL: '-O',
  VALIDATE_PRODUCT: 'YES',
};
const appSettings = {
  ASSETCATALOG_COMPILER_APPICON_NAME: 'AppIcon',
  ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: 'AccentColor',
  CODE_SIGN_ENTITLEMENTS: 'DanmuTranslate/DanmuTranslate.entitlements',
  GENERATE_INFOPLIST_FILE: 'NO',
  INFOPLIST_FILE: 'DanmuTranslate/Info.plist',
  LD_RUNPATH_SEARCH_PATHS: ['$(inherited)', '@executable_path/Frameworks'],
  PRODUCT_BUNDLE_IDENTIFIER: 'com.wxy2004.danmu',
  PRODUCT_NAME: 'DanmuTranslate',
  SWIFT_EMIT_LOC_STRINGS: 'YES',
  SWIFT_STRICT_CONCURRENCY: 'minimal',
};
const extSettings = {
  APPLICATION_EXTENSION_API_ONLY: 'YES',
  CODE_SIGN_ENTITLEMENTS: 'DanmuBroadcast/DanmuBroadcast.entitlements',
  GENERATE_INFOPLIST_FILE: 'NO',
  INFOPLIST_FILE: 'DanmuBroadcast/Info.plist',
  LD_RUNPATH_SEARCH_PATHS: ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'],
  PRODUCT_BUNDLE_IDENTIFIER: 'com.wxy2004.danmu.broadcast',
  PRODUCT_NAME: 'DanmuBroadcast',
  SKIP_INSTALL: 'YES',
  SWIFT_EMIT_LOC_STRINGS: 'YES',
  SWIFT_STRICT_CONCURRENCY: 'minimal',
};
function settingsText(settings) {
  return Object.entries(settings).map(([k, v]) => {
    const value = Array.isArray(v) ? `(\n${v.map((x) => `\t\t\t\t\t${q(x)},`).join('\n')}\n\t\t\t\t)` : q(v);
    return `\t\t\t\t${k} = ${value};`;
  }).join('\n');
}
function config(key, name, settings) {
  objects.push(`${id(key)} /* ${name} */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n${settingsText(settings)}\n\t\t\t};\n\t\t\tname = ${name};\n\t\t};`);
}
config('config:project:Debug', 'Debug', projectDebug);
config('config:project:Release', 'Release', projectRelease);
config('config:app:Debug', 'Debug', appSettings);
config('config:app:Release', 'Release', appSettings);
config('config:ext:Debug', 'Debug', extSettings);
config('config:ext:Release', 'Release', extSettings);
function configList(key, debug, release) {
  objects.push(`${id(key)} /* Build configuration list for ${key.split(':')[0]} */ = {\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n\t\t\t\t${id(debug)} /* Debug */,\n\t\t\t\t${id(release)} /* Release */,\n\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n\t\t\tdefaultConfigurationName = Release;\n\t\t};`);
}
configList('configlist:project', 'config:project:Debug', 'config:project:Release');
configList('configlist:app', 'config:app:Debug', 'config:app:Release');
configList('configlist:ext', 'config:ext:Debug', 'config:ext:Release');

// Native targets
objects.push(`${APP} /* DanmuTranslate */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = ${id('configlist:app')} /* Build configuration list for PBXNativeTarget "DanmuTranslate" */;\n\t\t\tbuildPhases = (\n\t\t\t\t${APP_SOURCES_PHASE} /* App Sources */,\n\t\t\t\t${APP_FRAMEWORKS_PHASE} /* App Frameworks */,\n\t\t\t\t${APP_RESOURCES_PHASE} /* App Resources */,\n\t\t\t\t${APP_EMBED_PHASE} /* Embed App Extensions */,\n\t\t\t);\n\t\t\tbuildRules = (\n\t\t\t);\n\t\t\tdependencies = (\n\t\t\t\t${APP_DEP} /* PBXTargetDependency */,\n\t\t\t);\n\t\t\tname = DanmuTranslate;\n\t\t\tproductName = DanmuTranslate;\n\t\t\tproductReference = ${APP_PRODUCT} /* DanmuTranslate.app */;\n\t\t\tproductType = "com.apple.product-type.application";\n\t\t};`);
objects.push(`${EXT} /* DanmuBroadcast */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = ${id('configlist:ext')} /* Build configuration list for PBXNativeTarget "DanmuBroadcast" */;\n\t\t\tbuildPhases = (\n\t\t\t\t${EXT_SOURCES_PHASE} /* Ext Sources */,\n\t\t\t\t${EXT_FRAMEWORKS_PHASE} /* Ext Frameworks */,\n\t\t\t\t${EXT_RESOURCES_PHASE} /* Ext Resources */,\n\t\t\t);\n\t\t\tbuildRules = (\n\t\t\t);\n\t\t\tdependencies = (\n\t\t\t);\n\t\t\tname = DanmuBroadcast;\n\t\t\tproductName = DanmuBroadcast;\n\t\t\tproductReference = ${EXT_PRODUCT} /* DanmuBroadcast.appex */;\n\t\t\tproductType = "com.apple.product-type.app-extension";\n\t\t};`);

objects.push(`${PROJECT} /* Project object */ = {\n\t\t\tisa = PBXProject;\n\t\t\tattributes = {\n\t\t\t\tBuildIndependentTargetsInParallel = 1;\n\t\t\t\tLastSwiftUpdateCheck = 1500;\n\t\t\t\tLastUpgradeCheck = 1500;\n\t\t\t\tTargetAttributes = {\n\t\t\t\t\t${APP} = {\n\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;\n\t\t\t\t\t};\n\t\t\t\t\t${EXT} = {\n\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;\n\t\t\t\t\t};\n\t\t\t\t};\n\t\t\t};\n\t\t\tbuildConfigurationList = ${id('configlist:project')} /* Build configuration list for PBXProject "DanmuTranslate" */;\n\t\t\tcompatibilityVersion = "Xcode 14.0";\n\t\t\tdevelopmentRegion = "zh-Hans";\n\t\t\thasScannedForEncodings = 0;\n\t\t\tknownRegions = (\n\t\t\t\t"zh-Hans",\n\t\t\t\tBase,\n\t\t\t\ten,\n\t\t\t);\n\t\t\tmainGroup = ${MAIN_GROUP} /* Main */;\n\t\t\tproductRefGroup = ${PRODUCTS_GROUP} /* Products */;\n\t\t\tprojectDirPath = "";\n\t\t\tprojectRoot = "";\n\t\t\ttargets = (\n\t\t\t\t${APP} /* DanmuTranslate */,\n\t\t\t\t${EXT} /* DanmuBroadcast */,\n\t\t\t);\n\t\t};`);

// Group objects into the standard `/* Begin ... section */` blocks. Xcode itself
// parses flat objects too, but common tooling (and Xcode's own writer) expects
// sections grouped by isa, so emitting them keeps the generated project portable.
const sectionOrder = [
  'PBXBuildFile',
  'PBXContainerItemProxy',
  'PBXCopyFilesBuildPhase',
  'PBXFileReference',
  'PBXFrameworksBuildPhase',
  'PBXGroup',
  'PBXNativeTarget',
  'PBXProject',
  'PBXResourcesBuildPhase',
  'PBXSourcesBuildPhase',
  'PBXTargetDependency',
  'XCBuildConfiguration',
  'XCConfigurationList',
];
const sections = new Map();
for (const object of objects) {
  const match = object.match(/isa = ([A-Za-z0-9_]+);/);
  if (!match) throw new Error(`Cannot determine isa for object: ${object.slice(0, 80)}`);
  const isa = match[1];
  if (!sections.has(isa)) sections.set(isa, []);
  sections.get(isa).push(object);
}
const sortedSections = [...sections.entries()].sort((a, b) => {
  const ai = sectionOrder.indexOf(a[0]);
  const bi = sectionOrder.indexOf(b[0]);
  if (ai !== -1 && bi !== -1) return ai - bi;
  if (ai !== -1) return -1;
  if (bi !== -1) return 1;
  return a[0].localeCompare(b[0]);
});
const sectionText = sortedSections
  .map(([isa, items]) => `/* Begin ${isa} section */\n${items.map((o) => `\t\t${o}`).join('\n\n')}\n/* End ${isa} section */`)
  .join('\n\n');
const pbx = `// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 56;\n\tobjects = {\n\n${sectionText}\n\n\t};\n\trootObject = ${PROJECT} /* Project object */;\n}\n`;

fs.mkdirSync(projectDir, { recursive: true });
fs.writeFileSync(path.join(projectDir, 'project.pbxproj'), pbx.replace(/\n\t\t\tisa/g, '\n\t\tisa').replace(/^\t\t\t/gm, '\t\t'), 'utf8');

const workspaceDir = path.join(projectDir, 'project.xcworkspace');
fs.mkdirSync(path.join(workspaceDir, 'xcshareddata'), { recursive: true });
fs.writeFileSync(path.join(workspaceDir, 'contents.xcworkspacedata'), `<?xml version="1.0" encoding="UTF-8"?>\n<Workspace version = "1.0">\n   <FileRef location = "self:"></FileRef>\n</Workspace>\n`, 'utf8');
const schemeDir = path.join(projectDir, 'xcshareddata', 'xcschemes');
fs.mkdirSync(schemeDir, { recursive: true });
const scheme = `<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "${APP}" BuildableName = "DanmuTranslate.app" BlueprintName = "DanmuTranslate" ReferencedContainer = "container:DanmuTranslate.xcodeproj"></BuildableReference>
         </BuildActionEntry>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "${EXT}" BuildableName = "DanmuBroadcast.appex" BlueprintName = "DanmuBroadcast" ReferencedContainer = "container:DanmuTranslate.xcodeproj"></BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "${APP}" BuildableName = "DanmuTranslate.app" BlueprintName = "DanmuTranslate" ReferencedContainer = "container:DanmuTranslate.xcodeproj"></BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "${APP}" BuildableName = "DanmuTranslate.app" BlueprintName = "DanmuTranslate" ReferencedContainer = "container:DanmuTranslate.xcodeproj"></BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
`;
fs.writeFileSync(path.join(schemeDir, 'DanmuTranslate.xcscheme'), scheme, 'utf8');

console.log(`Generated ${path.relative(root, path.join(projectDir, 'project.pbxproj'))} with ${objects.length} objects, ${appSourceBuildFiles.length} app source files, ${extSourceBuildFiles.length} extension source files.`);

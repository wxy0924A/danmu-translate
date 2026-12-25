// One-time identity setup for this project.
// Usage: node tools/set-identity.mjs com.yourname.danmu
//
// It updates both bundle identifiers, the shared App Group, the generator,
// and then regenerates DanmuTranslate.xcodeproj.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const raw = (process.argv[2] || '').trim().toLowerCase();
const usage = '用法: node tools/set-identity.mjs com.yourname.danmu';

if (!raw) {
  console.error(usage);
  process.exit(1);
}

// Reverse-DNS style prefix. Keep it lowercase; this value must be globally unique.
if (!/^[a-z][a-z0-9]*(\.[a-z0-9][a-z0-9-]*)+$/.test(raw)) {
  console.error(`无效前缀: ${raw}`);
  console.error('需要是类似 com.yourname.danmu 的小写反向域名，只能包含字母、数字、点和连字符。');
  process.exit(1);
}
if (raw.endsWith('.broadcast')) {
  console.error('前缀不需要包含 .broadcast，脚本会自动加上。');
  process.exit(1);
}

const appID = raw;
const extID = `${raw}.broadcast`;
const groupID = `group.${raw}`;

const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const write = (rel, text) => fs.writeFileSync(path.join(root, rel), text, 'utf8');

function updateBundleIDs(rel) {
  let count = 0;
  const text = read(rel).replace(
    /(PRODUCT_BUNDLE_IDENTIFIER:\s*)(['"]?)([A-Za-z0-9.-]+)(\2)/g,
    (match, prefix, quote, _value, closing) => {
      const value = count === 0 ? appID : extID;
      count += 1;
      return `${prefix}${quote}${value}${closing}`;
    }
  );
  if (count !== 2) {
    throw new Error(`${rel}: 预期找到 2 个 PRODUCT_BUNDLE_IDENTIFIER，实际 ${count} 个`);
  }
  write(rel, text);
}

updateBundleIDs('project.yml');
updateBundleIDs('tools/generate-xcodeproj.mjs');

{
  const rel = 'Shared/SharedConstants.swift';
  const before = read(rel);
  const after = before.replace(/(static let appGroupID = ")[^"]+(")/, `$1${groupID}$2`);
  if (after === before) throw new Error(`${rel}: 未找到 appGroupID`);
  write(rel, after);
}

for (const rel of [
  'DanmuTranslate/DanmuTranslate.entitlements',
  'DanmuBroadcast/DanmuBroadcast.entitlements',
]) {
  const before = read(rel);
  const after = before.replace(/<string>group\.[^<]+<\/string>/, `<string>${groupID}</string>`);
  if (after === before) throw new Error(`${rel}: 未找到 App Group 字符串`);
  write(rel, after);
}

console.log('App Bundle ID:       ', appID);
console.log('Extension Bundle ID: ', extID);
console.log('App Group:           ', groupID);
console.log('正在重新生成 Xcode 工程...');
await import(new URL('./generate-xcodeproj.mjs', import.meta.url));
console.log('完成。接下来把整个工程（包含更新后的 DanmuTranslate.xcodeproj）提交到 GitHub。');

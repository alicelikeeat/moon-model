// 用 Khronos 官方 glTF Validator 检查导出的 GLB：有错误就让 CI 失败。
import fs from 'node:fs';
import path from 'node:path';
import validator from 'gltf-validator';

const files = process.argv.slice(2);
if (files.length === 0) { console.error('no files'); process.exit(1); }
let failed = false;
for (const file of files) {
  const report = await validator.validateBytes(new Uint8Array(fs.readFileSync(file)), {
    uri: path.basename(file),
    maxIssues: 50,
    externalResourceFunction: () => Promise.reject(new Error('external resources not allowed')),
  });
  const { numErrors, numWarnings, messages } = report.issues;
  const info = report.info || {};
  console.log(`VALIDATE ${path.basename(file)} errors=${numErrors} warnings=${numWarnings} ` +
    `meshes=${info.meshCount ?? '-'} materials=${info.materialCount ?? '-'} animations=${info.animationCount ?? '-'} skins=${info.hasSkins ?? '-'} tris=${info.totalTriangleCount ?? '-'}`);
  for (const m of messages.filter(m => m.severity <= 1).slice(0, 25)) {
    console.log(`  ${m.severity === 0 ? 'ERROR' : 'WARN '} ${m.code} ${m.pointer ?? ''} ${m.message}`);
  }
  if (numErrors > 0) failed = true;
}
process.exit(failed ? 1 : 0);

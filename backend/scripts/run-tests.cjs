const { globSync } = require('node:fs');
const { resolve } = require('node:path');
const { spawnSync } = require('node:child_process');

// Expand globs in Node so Bash, sh and PowerShell discover the same files.
process.chdir(resolve(__dirname, '..'));
const http = process.argv[2] === 'http';
const pattern = http ? 'src/**/*.http.integration.test.ts' : 'src/**/*.test.ts';
const files = globSync(pattern, {
  // Keep the existing platform integration suite in npm test; module-specific
  // integrations have separate database/Flutter requirements and entrypoints.
  exclude: http ? [] : ['src/modules/**/*.integration.test.ts'],
}).sort();

if (files.length === 0) {
  console.error(`No test files matched ${pattern}`);
  process.exit(1);
}

console.log(`Running ${files.length} test files sequentially; use an isolated test database.`);
const result = spawnSync(process.execPath, [
  '--import', 'tsx', '--test', '--test-concurrency=1', ...files,
], { stdio: 'inherit', env: process.env });
if (result.error) console.error(result.error.message);
process.exit(result.status ?? 1);

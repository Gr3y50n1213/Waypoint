// Prints the libraries built into waypoint-server for one target, with their licence files, for
// the Windows kit (make-kit.sh). Fails if a library has neither a licence name nor a file.
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const target = process.argv[2];
if (!target) throw new Error('usage: node third-party.js <target>');
const cargo = (args) =>
  execFileSync('cargo', args, { encoding: 'utf8', maxBuffer: 1 << 28 });

const used = new Set(
  cargo([
    'tree', '--locked', '-p', 'waypoint-server', '--target', target,
    '-e', 'normal', '--prefix', 'none', '--format', '{p}',
  ])
    .split('\n')
    .map((l) => l.trim().split(' '))
    .filter((w) => w.length >= 2)
    .map(([name, version]) => `${name} ${version.replace(/^v/, '')}`),
);
const meta = JSON.parse(cargo(['metadata', '--locked', '--format-version', '1']));
const crates = meta.packages
  .filter((p) => p.source && used.has(`${p.name} ${p.version}`))
  .sort((a, b) => `${a.name} ${a.version}`.localeCompare(`${b.name} ${b.version}`));
if (crates.length < 100) throw new Error(`only ${crates.length} libraries found`);

console.log('Libraries built into this program, each with the licence files it came with.');
const texts = new Map(); // licence file text -> the libraries that carry it
const bare = [];
for (const p of crates) {
  const id = `${p.name} ${p.version}`;
  const dir = path.dirname(p.manifest_path);
  const files = fs
    .readdirSync(dir)
    .filter((f) => /^(licen[cs]e|copying|notice|unlicense)/i.test(f))
    .filter((f) => fs.statSync(path.join(dir, f)).isFile());
  if (!p.license && !p.license_file && files.length === 0) {
    throw new Error(`${id}: no licence`);
  }
  console.log(`  ${id} (${p.license || 'see its licence file below'})`);
  if (files.length === 0) bare.push(`${id}: ${(p.authors || []).join(', ')}`);
  for (const f of files) {
    const text = fs.readFileSync(path.join(dir, f), 'utf8').replace(/\r\n/g, '\n').trim();
    texts.set(text, [...(texts.get(text) || []), `${id} (${f})`]);
  }
}
if (bare.length) {
  console.log('\nThese came with no licence file; their authors, as their packages name them:');
  for (const b of bare) console.log(`  ${b}`);
}
for (const [text, from] of texts) {
  console.log(`\n${'-'.repeat(80)}\n${from.join('\n')}\n${'-'.repeat(80)}\n${text}`);
}

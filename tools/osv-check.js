// Checks every locked dependency (Rust crates, Dart packages, Android libraries) against the OSV
// vulnerability database (osv.dev, which includes RustSec and GitHub advisories). Sends only
// package names and versions.
const fs = require('fs');
process.chdir(require('path').join(__dirname, '..'));
// Run from anywhere: node tools/osv-check.js
const pkgs = [];
// Cargo.lock: crates from crates.io only.
const cargo = fs.readFileSync('Cargo.lock', 'utf8');
for (const m of cargo.matchAll(/\[\[package\]\]\nname = "([^"]+)"\nversion = "([^"]+)"\nsource = "registry\+https:\/\/github.com\/rust-lang\/crates.io-index"/g)) {
  pkgs.push({ ecosystem: 'crates.io', name: m[1], version: m[2] });
}
// pubspec.lock: hosted packages.
const pub = fs.readFileSync('app/pubspec.lock', 'utf8');
for (const m of pub.matchAll(/\n  ([a-z0-9_]+):\n(?:    .*\n)*?    source: hosted\n    version: "([^"]+)"/g)) {
  pkgs.push({ ecosystem: 'Pub', name: m[1], version: m[2] });
}
// Android: libraries named in the Gradle build file.
const gradle = fs.readFileSync('app/android/app/build.gradle.kts', 'utf8');
for (const m of gradle.matchAll(/implementation\("([a-zA-Z0-9_.-]+):([a-zA-Z0-9_.-]+):([0-9][^"]*)"\)/g)) {
  pkgs.push({ ecosystem: 'Maven', name: `${m[1]}:${m[2]}`, version: m[3] });
}
const counts = pkgs.reduce((a, p) => ((a[p.ecosystem] = (a[p.ecosystem] || 0) + 1), a), {});
console.log('checking', JSON.stringify(counts));
(async () => {
  const hits = [];
  for (let i = 0; i < pkgs.length; i += 500) {
    const chunk = pkgs.slice(i, i + 500);
    const r = await fetch('https://api.osv.dev/v1/querybatch', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ queries: chunk.map(p => ({ package: { ecosystem: p.ecosystem, name: p.name }, version: p.version })) }),
    });
    if (!r.ok) { console.log('OSV answered', r.status); process.exit(1); }
    const j = await r.json();
    j.results.forEach((res, k) => { for (const v of res.vulns || []) hits.push({ ...chunk[k], id: v.id }); });
  }
  if (!hits.length) { console.log('no known vulnerabilities'); return; }
  // Details for each advisory.
  for (const h of hits) {
    const r = await fetch('https://api.osv.dev/v1/vulns/' + h.id);
    const v = r.ok ? await r.json() : {};
    const fixed = (v.affected || []).flatMap(a => (a.ranges || []).flatMap(rg => (rg.events || []).filter(e => e.fixed).map(e => e.fixed))).join(',');
    const kind = (v.database_specific && v.database_specific.informational) || '';
    console.log(`${h.ecosystem} ${h.name} ${h.version}: ${h.id} ${kind ? '[' + kind + '] ' : ''}${(v.summary || '').slice(0, 110)} (fixed: ${fixed || 'none'})`);
  }
})();

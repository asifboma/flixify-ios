// Builds the catalogue snapshot bundled with the app from the PC app's data folder:
//   seed-index.json.gz   titles on the servers (no viewing history)
//   seed-meta.json.gz    IMDb id, rating, votes, genres per title
//   seed-posters.json.gz poster images found on the servers
// Usage: node tools/make-seed.js <path to flixify-tv>
const fs = require('fs'), path = require('path'), zlib = require('zlib');
const root = process.argv[2];
const N = require(path.join(root, 'lib/names.js'));
const lib = require(path.join(root, 'lib/library.js'));
const out = path.join(__dirname, '..', 'App', 'Resources');
const idx = lib.index;
const type = c => (lib.catById[c] || {}).type || 'movie';
const items = idx.items.map(i => ({ u: i.u, n: i.n, y: i.y || '', q: i.q || '', c: i.c, g: i.g || '', t: i.t || 0, ...(i.a ? { a: i.a } : {}), k: i.k, tg: i.tg || [] }));
const index = { built: idx.built, scanned: idx.scanned || idx.built, groups: idx.groups, items };
const m = JSON.parse(fs.readFileSync(path.join(root, 'data/imdb/matches.json'), 'utf8')).meta;
const meta = {};
for (const i of idx.items) { const x = m[i.u]; if (!x) continue; const key = i.k + '|' + (i.y || '') + '|' + type(i.c); meta[key] = { id: x.id, ...(x.r ? { r: x.r } : {}), ...(x.v ? { v: x.v } : {}), ...(x.g && x.g.length ? { g: x.g } : {}), ...(x.rt ? { rt: x.rt } : {}) }; }
const p = JSON.parse(fs.readFileSync(path.join(root, 'data/posters.json'), 'utf8'));
const posters = {}; for (const [k, v] of Object.entries(p)) if (!k.startsWith('@') && v) posters[k] = v;
const w = (name, obj) => { const b = zlib.gzipSync(JSON.stringify(obj), { level: 9 }); fs.writeFileSync(path.join(out, name), b); console.log(name, (b.length / 1048576).toFixed(2) + ' MB'); };
w('seed-index.json.gz', index); w('seed-meta.json.gz', meta); w('seed-posters.json.gz', posters);
console.log('items', items.length, 'meta', Object.keys(meta).length, 'posters', Object.keys(posters).length);
process.exit(0);

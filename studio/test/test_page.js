// Runs the page's script in Node against a stubbed DOM, to check that it
// executes end to end on real data. It cannot judge how the page looks.
//
//     node studio/test/test_page.js studio/sample/flowmotion-map.html
const fs = require('fs');
const html = fs.readFileSync(process.argv[2], 'utf8');
const data = html.match(/<script id="data" type="application\/json">([\s\S]*?)<\/script>/)[1];
const code = html.match(/<script>([\s\S]*?)<\/script>/)[1];

let badNumbers = 0, drawCalls = 0;
const labels = new Set();
const ctx = new Proxy({}, {
  get: (_, name) => (...args) => {
    drawCalls++;
    if (args.some(v => typeof v === 'number' && !Number.isFinite(v))) badNumbers++;
    if (name === 'fillText') labels.add(args[0]);
  },
  set: () => true,
});
const els = {};
const make = (id) => ({
  id, textContent: id === 'data' ? data : '', innerHTML: '', style: {}, children: [], value: '',
  checked: false, dataset: {}, classList: { toggle() {}, add() {}, remove() {} },
  appendChild(c) { this.children.push(c); }, addEventListener() {},
  getBoundingClientRect() { return { left: 0, top: 0, width: 1100, height: 760 }; },
  querySelectorAll() { return []; }, getContext() { return ctx; }, toBlob(cb) { cb(null); },
  parentElement: null,
});
global.document = {
  getElementById(id) { return els[id] || (els[id] = make(id)); },
  createElement() { return make('x'); }, addEventListener() {},
};
els.c = make('c'); els.c.parentElement = make('p');
global.window = { addEventListener() {}, devicePixelRatio: 2 };
global.requestAnimationFrame = () => {};
global.URL = { createObjectURL() { return ''; }, revokeObjectURL() {} };
eval(code);

let failed = 0;
const check = (name, ok) => { console.log((ok ? 'PASS ' : 'FAIL ') + name); if (!ok) failed++; };
const model = JSON.parse(data);
check('start-here list is built', /data-i=/.test(els.start.innerHTML));
check('module names are drawn', model.nodes.some(n => labels.has(n.module)));
check('no NaN or Infinity in any drawing call after layout', badNumbers === 0);

const target = model.nodes[0].id;
els.q.value = target; els.q.onkeydown({ key: 'Enter' });
check('search opens a type', els.detail.innerHTML.includes(target));
els.bFocus.onclick(); els.bLayers.onclick(); els.bFit.onclick();
els.structural.onchange({ target: { checked: true } });
els.bFocus.onclick(); els.bLayers.onclick();
check('Focus, Layers, Fit and the structural filter run', true);
check('still no NaN after toggling everything', badNumbers === 0);
console.log(`(${drawCalls} drawing calls, ${model.nodes.length} types, ${model.edges.length} links)`);
process.exit(failed ? 1 : 0);

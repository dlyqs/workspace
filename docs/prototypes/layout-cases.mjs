// 运行：node docs/prototypes/layout-cases.mjs
// 用已确认的界面稿执行一组操作并记录每一步结果，供 Swift 布局测试逐项比对。界面稿规则改变后重新生成。
import { readFileSync, writeFileSync } from 'node:fs';
import vm from 'node:vm';

const html = readFileSync(new URL('./window-redesign.html', import.meta.url), 'utf8');
const C = vm.runInThisContext(html.match(/<script id="core">([\s\S]*?)<\/script>/)[1] + ';Core');
let seed = 20261223;
let next = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
const rnd = n => Math.floor(next() * n), pick = l => l[rnd(l.length)];
const round = x => Math.round(x * 1e6) / 1e6, edges = ['left', 'right', 'top', 'bottom'];
const tree = n => !n ? null : n.t === 'p' ? n.id : [n.axis, n.fr.map(round), n.kids.map(tree)];
const state = s => ({ tabs: s.tabs.map(t => [tree(t.root), t.focus, t.zoom]), active: s.tabs.findIndex(t => t.id === s.active) });
const splits = n => !n || n.t === 'p' ? [] : [n, ...n.kids.flatMap(splits)];
/** 分隔层没有稳定标识，用它包含的首个和最后一个窗口指代。 */
const name = n => { const l = C.leaves(n); return [l[0], l.at(-1), n.axis]; };

const rounds = [];
for (let r = 0; r < 12; r++) {
  const s = C.scene('one'); s.size = { w: 500 + rnd(1700), h: 320 + rnd(1000) };
  const steps = [], start = { size: [s.size.w, s.size.h], ...state(s) };
  for (let i = 0; i < 90; i++) {
    const t = C.cur(s), all = s.tabs.flatMap(x => C.leaves(x.root)), here = C.leaves(t.root), id = all.length ? pick(all) : null;
    let k = rnd(15), step = null;
    if (!id || k < 3) { const old = new Set(all), newTab = rnd(5) === 0; C.act(s, 'open', 'terminal', { newTab }); step = ['open', s.tabs.flatMap(x => C.leaves(x.root)).find(x => !old.has(x)), newTab]; }
    else if (k === 3) { const to = pick(all), done = C.move(s, id, { type: 'swap', target: to }); step = ['swap', id, to, done]; }
    else if (k === 4 || k === 5) { const to = pick(all), edge = pick(edges), done = C.move(s, id, { type: 'edge', target: to, edge }); step = ['edge', id, to, edge, done]; }
    else if (k === 6) { const n = rnd(s.tabs.length), edge = pick(edges), done = C.move(s, id, { type: 'outer', tab: s.tabs[n].id, edge }); step = ['outer', id, n, edge, done]; }
    else if (k === 7 || k === 8) {
      if (t.zoom) continue;
      const near = rnd(3) === 0, x = near ? pick([3, s.size.w - 4]) : rnd(s.size.w), y = rnd(s.size.h), d = C.dropAt(s, id, x, y);
      step = ['drop', id, x, y, d && [d.type, d.target ?? null, d.edge ?? null, [d.box.x, d.box.y, d.box.w, d.box.h].map(round)]];
      if (d) C.move(s, id, d);
    }
    else if (k === 9) { C.act(s, 'zoom', id); step = ['zoom', id]; }
    else if (k === 10) { const n = rnd(s.tabs.length); C.act(s, 'tab', s.tabs[n].id); step = ['tab', n]; }
    else if (k === 11) { C.act(s, 'close', id); if (s.dlg) C.act(s, 'confirmClose'); step = ['close', id]; }
    else if (k === 12) { if (!here.length) continue; const f = pick(here), e = pick(edges); C.act(s, 'focus', f); C.act(s, 'go', e); step = ['go', f, e]; }
    else if (k === 13) { const l = splits(t.root); if (!l.length) continue; const n = pick(l), at = rnd(n.kids.length - 1), delta = rnd(900) - 450; step = ['resize', name(n), at, delta]; C.resize(s, n.id, at, delta); }
    else { const l = splits(t.root); if (l.length && rnd(2)) { const n = pick(l); step = ['equal', name(n)]; C.act(s, 'equal', n.id); } else { const from = rnd(s.tabs.length), to = rnd(s.tabs.length); C.act(s, 'sortTab', s.tabs[from].id + ':' + to); step = ['sort', from, to]; } }
    steps.push([step, state(s)]);
  }
  rounds.push({ start, steps });
}
const file = new URL('../../Packages/WorkspaceKit/Tests/Fixtures/layout-cases.json', import.meta.url);
writeFileSync(file, '[\n' + rounds.map(r => `{"start":${JSON.stringify(r.start)},"steps":[\n${r.steps.map(x => JSON.stringify(x)).join(',\n')}\n]}`).join(',\n') + '\n]\n');
const kinds = {}; rounds.forEach(r => r.steps.forEach(([x]) => { kinds[x[0]] = (kinds[x[0]] || 0) + 1; }));
console.log(JSON.stringify(kinds), Math.max(...rounds.flatMap(r => r.steps.map(x => x[1].tabs.length))));

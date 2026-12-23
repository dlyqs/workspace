// 运行：node docs/prototypes/window-redesign.test.mjs
// 直接执行界面稿里的逻辑脚本，不打开浏览器。Phase 3 的布局测试以这里的操作为准。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const html = readFileSync(new URL('./window-redesign.html', import.meta.url), 'utf8');
const script = id => html.match(new RegExp(`<script id="${id}">([\\s\\S]*?)</script>`))[1];
new vm.Script(script('view'));
const C = vm.runInThisContext(script('core') + ';Core');
let count = 0;
const test = (name, body) => { try { body(); count++; } catch (e) { console.error('✘ ' + name); throw e; } };
const near = (a, b, m) => assert.ok(Math.abs(a - b) < .01, m || `${a} ≠ ${b}`);
const R = { x: 0, y: 0, w: 1200, h: 700 };
const row = (...ids) => C.norm(C.split('h', ids.map(C.leaf), ids.map(() => 1)));
const ids = s => s.tabs.flatMap(t => C.leaves(t.root));
const pid = s => Object.fromEntries(Object.values(s.panes).filter(p => p.proc).map(p => [p.id, p.proc.pid]));
const only = s => C.leaves(C.cur(s).root);

function valid(s) {
  const all = ids(s);
  assert.equal(new Set(all).size, all.length, '窗口重复');
  assert.deepEqual([...all].sort(), Object.keys(s.panes).sort(), '窗口丢失');
  assert.ok(C.cur(s), '没有当前标签页');
  const walk = n => { if (n.t === 'p') return; assert.ok(n.kids.length > 1); near(n.fr.reduce((a, b) => a + b, 0), 1); n.fr.forEach(f => assert.ok(f > 0 && Number.isFinite(f))); n.kids.forEach(k => { assert.ok(k.t === 'p' || k.axis !== n.axis, '同向嵌套'); walk(k); }); };
  for (const t of s.tabs) if (t.root) { walk(t.root); assert.ok(C.has(t.root, t.focus), '焦点失效'); if (t.zoom) assert.ok(C.has(t.root, t.zoom)); }
}

test('自动选位沿长边，放不下时改分最大的窗口，再不行新建标签页', () => {
  assert.deepEqual(C.choose(C.leaf('a'), 'a', R), { target: 'a', edge: 'right' });
  assert.deepEqual(C.choose(C.leaf('a'), 'a', { ...R, w: 600, h: 900 }), { target: 'a', edge: 'bottom' });
  let t = C.insert(row('a', 'b'), 'c', 'bottom', 'b');
  assert.deepEqual(C.choose(t, 'c', R), { target: 'a', edge: 'bottom' });
  assert.equal(C.choose(C.leaf('a'), 'a', { ...R, w: 700, h: 400 }), null);
  const s = C.scene('one'); s.size = { w: 1200, h: 700 };
  for (let i = 0; i < 4; i++) C.act(s, 'open', 'terminal');
  assert.equal(only(s).length, 1); assert.equal(s.tabs.length, 2); assert.equal(C.leaves(s.tabs[0].root).length, 4); valid(s);
});
test('分屏只平分目标，其他窗口不动', () => {
  const t = C.insert(row('a', 'b'), 'c', 'left', 'b');
  assert.deepEqual(C.leaves(t), ['a', 'c', 'b']); t.fr.forEach((f, i) => near(f, [.5, .25, .25][i]));
});
test('占整列与已有的列均分，占整行包住全部内容', () => {
  const t = C.insertOuter(row('a', 'b'), 'c', 'left');
  assert.deepEqual(C.leaves(t), ['c', 'a', 'b']); t.fr.forEach(f => near(f, 1 / 3));
  const m = C.measure(C.insertOuter(row('a', 'b'), 'c', 'bottom'), R).panes; near(m.c.w, 1200); near(m.c.h, 347);
});
test('关闭后由相邻窗口补位并获得焦点', () => {
  const s = C.scene('team'); const [a, b, c] = only(s), old = C.measure(C.cur(s).root, R).panes;
  C.act(s, 'focus', c); C.act(s, 'close', c); assert.ok(s.dlg); assert.equal(only(s).length, 3, '确认前不能关闭');
  C.act(s, 'confirmClose'); const now = C.measure(C.cur(s).root, R).panes;
  assert.equal(C.cur(s).focus, b); assert.deepEqual(now[a], old[a]); near(now[b].h, 700); valid(s);
});
test('互换只交换位置，跨标签页也成立', () => {
  const s = C.scene('team'), [a, b, c] = only(s), before = C.measure(C.cur(s).root, R).panes, p = pid(s);
  assert.ok(C.move(s, a, { type: 'swap', target: c })); const after = C.measure(C.cur(s).root, R).panes;
  assert.deepEqual(after[a], before[c]); assert.deepEqual(after[c], before[a]); assert.deepEqual(after[b], before[b]);
  const other = C.leaves(s.tabs[1].root)[0]; C.move(s, a, { type: 'swap', target: other });
  assert.equal(s.active, s.tabs[1].id); assert.ok(C.has(s.tabs[0].root, other)); assert.deepEqual(pid(s), { ...pid(s), ...p }); valid(s);
});
test('跨标签页移动最后一个窗口时，原标签页关闭', () => {
  const s = C.scene('team'), x = C.leaves(s.tabs[1].root)[0], a = only(s)[0];
  C.move(s, x, { type: 'edge', target: a, edge: 'left' }); assert.equal(s.tabs.length, 1); assert.equal(only(s)[0], x); valid(s);
});
test('落点：四边、中央、最外缘、自身', () => {
  const s = C.scene('team'); s.size = { w: 1200, h: 700 }; const [a, b, c] = only(s);
  const at = (x, y, id = a) => { const d = C.dropAt(s, id, x, y); return d && [d.type, d.target || d.edge, d.edge]; };
  assert.deepEqual(at(900, 170), ['swap', b, undefined]); assert.deepEqual(at(650, 170), ['edge', b, 'left']); assert.deepEqual(at(900, 660), ['edge', c, 'bottom']);
  assert.deepEqual(at(5, 300), ['outer', 'left', 'left']); assert.deepEqual(at(600, 695), ['outer', 'bottom', 'bottom']);
  assert.equal(at(300, 300), null); assert.equal(at(-5, 10), null);
  const d = C.dropAt(s, a, 600, 695); C.move(s, a, d); const f = C.measure(C.cur(s).root, R).panes[a];
  for (const k of ['x', 'y', 'w', 'h']) near(d.box[k], f[k], '预览与结果不一致');
});
test('切换视图、放大、移动后进程不变', () => {
  const s = C.scene('team'), a = only(s)[0], p = pid(s), n = s.panes[a].proc.lines.length;
  for (const v of ['files', 'git', 'term', 'git']) { C.act(s, 'view', a + ':' + v); C.tick(s); }
  C.act(s, 'zoom', a); assert.equal(C.cur(s).zoom, a); C.act(s, 'zoom', a); assert.equal(C.cur(s).zoom, null);
  C.act(s, 'tab', s.tabs[1].id); C.act(s, 'tab', s.tabs[0].id);
  for (const id in p) assert.equal(s.panes[id].proc.pid, p[id]);
  assert.equal(s.panes[a].proc.lines.length, n + 4);
  C.act(s, 'close', a); assert.match(s.dlg.list[0], /未显示/);
});
test('视图由对象决定，固定后不能切换，git init 后出现 Git', () => {
  const s = C.scene('team'), [a, b] = only(s), f = C.leaves(s.tabs[1].root)[0], v = id => C.views(s, s.panes[id]);
  assert.deepEqual(v(a), ['term', 'files', 'git']); assert.deepEqual(v(b), ['term']); assert.deepEqual(v(f), ['term', 'files']);
  C.act(s, 'gitInit', f); assert.equal(v(f).length, 3);
  C.act(s, 'pin', a); C.act(s, 'view', a + ':git'); assert.equal(s.panes[a].view, 'term'); assert.doesNotMatch(C.paneHTML(s, a, 900), /class="seg"/);
});
test('分屏沿用对象', () => {
  const s = C.scene('team'), [a, b] = only(s);
  C.act(s, 'split', 'right'); let p = C.focused(s); assert.equal(p.kind, 'terminal'); assert.equal(p.dir, '~/code/atlas');
  C.act(s, 'focus', b); C.act(s, 'split', 'down'); p = C.focused(s); assert.equal(p.kind, 'server'); assert.equal(p.ref, 'web'); assert.notEqual(p.proc.pid, s.panes[b].proc.pid); valid(s);
});
test('账号只有一个，已打开的项目可切换过去或再开一个', () => {
  const s = C.scene('six'), n = Object.keys(s.panes).length; C.act(s, 'newTab'); C.act(s, 'open', 'accounts');
  assert.equal(Object.keys(s.panes).length, n); assert.equal(C.focused(s).kind, 'accounts');
  assert.deepEqual([...C.items(s, 'atlas')].map(x => x.act), ['reveal', 'open']); assert.equal(C.items(s, '法兰')[0].arg, 'server:db');
});
test('同项目的两个窗口共用 Git 状态，视图互不影响', () => {
  const s = C.scene('six'), [a, d] = Object.values(s.panes).filter(p => p.ref === 'atlas');
  d.msg = '提交'; C.act(s, 'commit', d.id); assert.equal(a.view, 'files'); assert.equal(s.projects.atlas.changes.length, 1);
  a.view = 'git'; for (const p of [a, d]) assert.match(C.paneHTML(s, p.id, 900), /↑3/);
});
test('重启还原布局、视图与固定状态，服务器不自动连接', () => {
  const s = C.scene('six'), root = JSON.stringify(s.tabs), view = Object.values(s.panes).map(p => [p.view, p.pinned]);
  C.act(s, 'restart'); assert.equal(JSON.stringify(s.tabs), root); assert.deepEqual(Object.values(s.panes).map(p => [p.view, p.pinned]), view);
  for (const p of Object.values(s.panes)) if (p.kind === 'server') assert.match(C.paneHTML(s, p.id, 600), /data-act="connect"/);
});
test('后台断线时标签页显示标记，切换后清除', () => {
  const s = C.scene('team'), id = s.tabs[0].id; C.act(s, 'newTab'); C.act(s, 'drop'); assert.ok(s.tabs[0].mark); C.act(s, 'tab', id); assert.ok(!s.tabs[0].mark);
});
test('标题栏按顺序收起，关闭按钮始终存在', () => {
  const s = C.scene('team'), a = only(s)[0], h = w => C.paneHTML(s, a, w).split('<div class="body">')[0];
  assert.match(h(700), /feat\/tiling/); assert.doesNotMatch(h(500), /feat\/tiling/); assert.match(h(500), /class="seg"/); assert.match(h(380), /views:/); assert.doesNotMatch(h(380), /class="seg"/);
  for (let w = 120; w < 900; w += 20) assert.match(h(w), /aria-label="关闭窗口"/);
});
test('间隙拖动有下限，双击均等', () => {
  const s = C.scene('team'), t = C.cur(s), id = t.root.id; C.resize(s, id, 0, -5000); near(C.measure(t.root, { ...R, ...s.size }).panes[only(s)[0]].w, 150);
  C.act(s, 'equal', id); near(t.root.fr[0], .5);
});
test('焦点按方向移动', () => { const s = C.scene('team'), [a, b, c] = only(s); C.act(s, 'go', 'right'); assert.equal(C.cur(s).focus, b); C.act(s, 'go', 'bottom'); assert.equal(C.cur(s).focus, c); C.act(s, 'go', 'left'); assert.equal(C.cur(s).focus, a); });
test('服务器校验、保存、删除，输入内容会转义', () => {
  const s = C.scene('team'); C.act(s, 'editServer', ''); C.act(s, 'saveServer', { name: '', host: '-x' }); assert.ok(s.dlg.error);
  C.act(s, 'saveServer', { name: '<img src=x>', host: 'h' }); assert.equal(s.dlg, null); assert.doesNotMatch(C.itemsHTML(s, '', 0, true), /<img/);
  const v = s.servers.at(-1); C.act(s, 'open', 'server:' + v.id); C.act(s, 'askDelete', v.id); C.act(s, 'deleteServer'); assert.match(C.paneHTML(s, C.focused(s).id, 800), /&lt;img/);
});
test('随机操作 40000 次后窗口不丢失、不重复，保留的进程不变', () => {
  let seed = 7; const rnd = n => (seed = (seed * 1103515245 + 12345) % 2147483648) % n, pick = l => l[rnd(l.length)];
  for (let round = 0; round < 20; round++) {
    const s = C.scene(pick(Object.keys(C.SCENES))); s.size = { w: 400 + rnd(1600), h: 300 + rnd(900) };
    for (let i = 0; i < 2000; i++) {
      const before = pid(s), all = ids(s), id = all.length ? pick(all) : null, k = rnd(9);
      if (k < 2 || !id) C.act(s, 'open', pick(['terminal', 'project:atlas', 'server:web', 'accounts']), { newTab: rnd(5) === 0 });
      else if (k === 2) C.move(s, id, { type: 'swap', target: pick(all) });
      else if (k === 3) C.move(s, id, { type: 'edge', target: pick(all), edge: pick(['left', 'right', 'top', 'bottom']) });
      else if (k === 4) C.move(s, id, { type: 'outer', tab: pick(s.tabs).id, edge: pick(['left', 'right', 'top', 'bottom']) });
      else if (k === 5) { const d = C.dropAt(s, id, rnd(s.size.w), rnd(s.size.h)); if (d) C.move(s, id, d); }
      else if (k === 6) C.act(s, 'zoom', id);
      else if (k === 7) C.act(s, 'tab', pick(s.tabs).id);
      else { C.act(s, 'close', id); if (s.dlg) C.act(s, 'confirmClose'); }
      valid(s); const now = pid(s); for (const p in before) if (now[p]) assert.equal(now[p], before[p]);
    }
  }
});
test('各场景与宽度下的页面文本完整，操作名和元素都存在', () => {
  let out = '';
  for (const k in C.SCENES) {
    const s = C.scene(k);
    for (const p of Object.values(s.panes)) for (const v of C.views(s, p)) for (const w of [150, 300, 420, 519, 700]) for (const git of ['changes', 'log']) for (const list of [true, false]) { Object.assign(p, { view: v, git, list }); out += C.paneHTML(s, p.id, w); }
    out += C.tabsHTML(s) + C.toolsHTML() + C.homeHTML(s) + C.guideHTML(s);
    const id = Object.keys(s.panes)[0], pr = Object.values(s.panes).find(p => p.kind === 'project');
    for (const m of ['plus:', 'server:web', 'pane:' + id, ...(pr ? ['views:' + pr.id, 'branch:' + pr.id, 'sync:' + pr.id] : [])]) { C.act(s, 'menu', m, { x: 0, y: 0 }); out += C.menuHTML(s); }
    C.act(s, 'palette'); out += C.palHTML(s); C.act(s, 'rename', s.tabs[0].id); out += C.dlgHTML(s); C.act(s, 'editServer', 'web'); out += C.dlgHTML(s); C.act(s, 'askDelete', 'web'); out += C.dlgHTML(s);
  }
  const src = out + script('view');
  for (const [, a] of src.matchAll(/data-(?:act|form)="([a-zA-Z]+)"/g)) assert.ok(C.ACTS[a], '未知操作 ' + a);
  for (const t of ['div', 'button', 'span', 'form', 'ul', 'table', 'svg', 'pre']) assert.equal(out.split(new RegExp(`<${t}[ >]`)).length, out.split(`</${t}>`).length, t + ' 未闭合');
  assert.doesNotMatch(out, /undefined|NaN|\[object/);
  for (const [, id] of script('view').matchAll(/\$\('#([a-z]+)'\)/g)) assert.ok((html + out).includes(`id="${id}"`), '缺少元素 ' + id);
  for (const [, a] of script('view').matchAll(/run\('([a-zA-Z]+)'/g)) assert.ok(C.ACTS[a], a);
});
test('不联网', () => assert.doesNotMatch(html, /(src|href)=|https?:|@import|fetch\(/));
console.log(`通过 ${count} 项`);

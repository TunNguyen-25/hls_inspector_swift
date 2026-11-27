// HLS Inspector dashboard. Everything comes from the debug API (HLSInspectorAPI.swift), polled every 2 s.
// ponytail: whole table re-rendered when the JSON changes; virtualize if 3000-row sessions feel slow.

const API = '/__inspector';
const $ = id => document.getElementById(id);
const state = {
  session: null, record: null, sessions: [], records: [], recordsJSON: '', sessionsJSON: '',
  detailFinished: true, detailText: null, connected: null, lan: [], kind: 'all', tab: 'overview', lang: 'vi',
};

// ---- i18n (strings live in i18n.js)
const t = (key, ...args) => (I18N[state.lang][key] ?? key).replace(/\{(\d)\}/g, (_, i) => args[i]);
const store = {
  get(k) { try { return localStorage.getItem(k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch { /* private mode */ } },
};

function applyI18n() {
  document.documentElement.lang = state.lang;
  document.querySelectorAll('[data-i18n]').forEach(el => { el.textContent = t(el.dataset.i18n); });
  document.querySelectorAll('[data-i18n-placeholder]').forEach(el => { el.placeholder = t(el.dataset.i18nPlaceholder); });
  document.querySelectorAll('#lang button').forEach(b => b.classList.toggle('on', b.dataset.lang === state.lang));
  setConn(state.connected); renderLAN(); renderSessions(); renderSessionBar(); renderRecords(); renderDetail(state.detailText);
}
$('lang').onclick = e => {
  const lang = e.target.dataset.lang; if (!lang) return;
  state.lang = lang; store.set('hlsi_lang', lang); applyI18n();
};

// ---- hash
function readHash() {
  const h = new URLSearchParams(location.hash.slice(1));
  state.session = h.has('s') ? +h.get('s') : null;
  state.record = h.has('r') ? +h.get('r') : null;
}
function writeHash() {
  const h = new URLSearchParams();
  if (state.session != null) h.set('s', state.session);
  if (state.record != null) h.set('r', state.record);
  history.replaceState(null, '', '#' + h);
}

// ---- helpers
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const time = iso => new Date(iso).toLocaleTimeString(state.lang === 'vi' ? 'vi-VN' : 'en-GB');
function size(b) {
  if (b < 1024) return b + ' B';
  if (b < 1048576) return (b / 1024).toFixed(1) + ' KB';
  return (b / 1048576).toFixed(1) + ' MB';
}
const isFailed = r => r.error != null || (r.status ?? 0) >= 400;
const kindGroup = k => (k === 'master' || k.includes('playlist')) ? 'playlist' : k;
function statusPill(r) {
  if (r.error != null) return `<span class="status serr">${r.status ?? 'ERR'}</span>`; // incl. a response cut off mid-body
  if (r.status != null) return `<span class="status s${String(r.status)[0]}">${r.status}</span>`;
  return r.finished ? '<span class="status serr">ERR</span>' : '<span class="status spend"><span class="spin"></span></span>';
}
const kindBadge = k => `<span class="kind k-${esc(kindGroup(k))}">${esc(k)}</span>`;
const empty = msg => `<div class="empty">${esc(msg)}</div>`;

async function get(path, asText) {
  const res = await fetch(API + path, { cache: 'no-store' });
  if (!res.ok) throw new Error(res.status);
  return asText ? res.text() : res.json();
}

function toast(msg) {
  const el = $('toast'); el.textContent = msg; el.classList.add('show');
  clearTimeout(toast.timer); toast.timer = setTimeout(() => el.classList.remove('show'), 1500);
}
// navigator.clipboard needs a secure context (localhost ok, LAN IP not), so fall back to execCommand.
async function copy(text, label) {
  try { await navigator.clipboard.writeText(text); }
  catch {
    const ta = document.createElement('textarea'); ta.value = text; document.body.appendChild(ta);
    ta.select(); document.execCommand('copy'); ta.remove();
  }
  toast(t('copied', label));
}
async function copyPath(path, label) {
  try { await copy(await get(path, true), label); } catch (e) { toast(t('error', e.message)); }
}

function setConn(ok) {
  state.connected = ok;
  const el = $('conn');
  el.className = 'pill' + (ok === true ? ' ok' : ok === false ? ' bad' : '');
  el.title = ok === false ? t('disconnectedHint') : '';
  el.innerHTML = `<span class="dot${ok ? ' on' : ''}"></span> ${esc(ok == null ? t('connecting') : ok ? t('connected') : t('disconnected'))}`;
}

// ---- sessions
function renderSessions() {
  const box = $('sessions');
  if (!state.sessions.length) { box.innerHTML = empty(t('noSessions')); return; }
  box.innerHTML = state.sessions.map(s => `
    <div class="session${s.id === state.session ? ' sel' : ''}${s.active ? ' active' : ''}${s.failed ? ' bad' : ''}" data-id="${s.id}">
      <div class="top"><span class="dot${s.active ? ' on pulse' : ''}"></span>${esc(s.active ? t('playing') : t('stopped'))}
        <span class="spacer"></span>${time(s.startedAt)}</div>
      <div class="name">${esc(s.name)}</div>
      <div class="url">${esc(s.url)}</div>
      <div class="chips"><span class="chip">#${s.id}</span><span class="chip">${esc(t('nRequests', s.requests))}</span>${
        s.failed ? `<span class="chip err">${esc(t('nFailed', s.failed))}</span>` : ''}</div>
    </div>`).join('');
}
$('sessions').onclick = e => {
  const el = e.target.closest('.session'); if (!el) return;
  selectSession(+el.dataset.id);
};
function selectSession(id) {
  state.session = id; state.record = null; state.recordsJSON = '';
  writeHash(); renderSessions(); renderSessionBar(); renderDetail(null); refresh();
}

function renderSessionBar() {
  const s = state.sessions.find(s => s.id === state.session);
  $('sessionBar').innerHTML = s ? `
    <strong class="title" title="${esc(s.url)}">${esc(s.name)}</strong><span class="spacer"></span>
    <button data-act="url">${esc(t('copyUrl'))}</button>
    <button data-act="log">${esc(t('copyLog'))}</button>
    <a class="btn" href="${API}/sessions/${s.id}/log" download="hls-session-${s.id}.txt">${esc(t('downloadLog'))}</a>
    <button class="danger" data-act="del">${esc(t('del'))}</button>` : `<strong>${esc(t('pickSession'))}</strong>`;
}
$('sessionBar').onclick = async e => {
  const act = e.target.dataset.act; const s = state.sessions.find(s => s.id === state.session);
  if (!act || !s) return;
  if (act === 'url') copy(s.url, 'URL');
  if (act === 'log') copyPath(`/sessions/${s.id}/log`, 'log');
  if (act === 'del') {
    await fetch(`${API}/sessions/${s.id}`, { method: 'DELETE' });
    state.session = null; state.record = null; writeHash(); renderDetail(null); refresh();
  }
};
$('clearAll').onclick = async () => {
  if (!confirm(t('confirmClear'))) return;
  await fetch(API, { method: 'DELETE' });
  state.session = null; state.record = null; writeHash(); renderDetail(null); refresh();
};

// ---- records
function renderStats() {
  const rs = state.records, done = rs.filter(r => r.finished && r.error == null);
  if (state.session == null || !rs.length) { $('stats').innerHTML = ''; return; }
  const failed = rs.filter(isFailed).length;
  const bytes = done.reduce((a, r) => a + (r.wireBytes ?? r.bytes), 0); // on the network, before gzip decoding
  const avg = done.length ? Math.round(done.reduce((a, r) => a + r.ms, 0) / done.length) : 0;
  const max = done.reduce((a, r) => Math.max(a, r.ms), 0);
  // download time / segment duration: >= 1 means the segment took longer to fetch than to play
  const ratios = done.filter(r => r.duration > 0).map(r => r.ms / 1000 / r.duration);
  const maxRatio = ratios.length ? Math.max(...ratios) : null;
  const stat = (label, value, cls = '') => `<div class="stat ${cls}"><span>${esc(label)}</span><b>${esc(value)}</b></div>`;
  $('stats').innerHTML = stat(t('statRequests'), rs.length) + stat(t('statFailed'), failed, failed ? 'err' : '') +
    stat(t('statBytes'), size(bytes)) + stat(t('statAvg'), avg + ' ms') + stat(t('statMax'), max + ' ms') +
    (maxRatio == null ? '' : stat(t('statLoad'), maxRatio.toFixed(2) + '×', maxRatio >= 1 ? 'err' : ''));
}

function renderRecords() {
  renderStats();
  const box = $('records');
  if (state.session == null) { box.innerHTML = empty(t('pickSession')); return; }
  const q = $('filter').value.toLowerCase(), onlyErr = $('onlyErr').checked;
  const rows = state.records.filter(r => (!q || r.url.toLowerCase().includes(q)) && (!onlyErr || isFailed(r)) &&
    (state.kind === 'all' || kindGroup(r.kind) === state.kind));
  if (!rows.length) { box.innerHTML = empty(t('noRequests')); return; }
  const maxMs = Math.max(1, ...rows.map(r => r.ms || 0));
  box.innerHTML = `<table><thead><tr><th>#</th><th>${t('colStatus')}</th><th>${t('colKind')}</th><th>${t('colName')}</th>
    <th class="num">${t('colSize')}</th><th class="num">${t('colMs')}</th><th>${t('colTime')}</th></tr></thead><tbody>` +
    rows.map(r => `<tr data-id="${r.id}" class="${r.id === state.record ? 'sel' : ''}${isFailed(r) ? ' failed' : ''}" title="${esc(r.error || r.url)}">
      <td class="mono dim">${r.id}</td><td>${statusPill(r)}${r.method === 'GET' ? '' : ` <span class="mono">${esc(r.method)}</span>`}</td>
      <td>${kindBadge(r.kind)}</td><td class="name">${esc(r.name)}</td>
      <td class="num">${r.finished ? size(r.bytes) : ''}</td>
      <td class="num ms">${r.finished ? `${r.ms}<i style="width:${Math.round(100 * r.ms / maxMs)}%"></i>` : ''}</td>
      <td class="dim">${time(r.startedAt)}</td></tr>`).join('') + '</tbody></table>';
}
$('records').onclick = e => {
  const tr = e.target.closest('tr[data-id]'); if (!tr) return;
  state.record = +tr.dataset.id; writeHash(); renderRecords(); loadDetail();
};
$('filter').oninput = renderRecords;
$('onlyErr').onchange = renderRecords;
$('kinds').onclick = e => {
  const kind = e.target.dataset.kind; if (!kind) return;
  state.kind = kind; renderKinds(); renderRecords();
};
const renderKinds = () => document.querySelectorAll('#kinds button').forEach(b => b.classList.toggle('on', b.dataset.kind === state.kind));

// ---- detail: parse the HLSLogger.format block ("┌─ head", "│ <label 9 cols><value>", "└─", then optional playlist body)
function parseLog(text) {
  const lines = text.split('\n');
  const end = lines.indexOf('└─');
  if (!lines[0]?.startsWith('┌─') || end < 0) return null;
  const rows = {}; let label = null;
  for (const line of lines.slice(1, end)) {
    if (!line.startsWith('│ ')) return null;
    label = line.slice(2, 11).trim() || label;
    if (!label) return null;
    (rows[label] ??= []).push(line.slice(11));
  }
  const body = lines[end + 2] === 'Playlist body:' ? lines.slice(end + 3).join('\n') : null;
  return { rows, body };
}
const splitPair = (s, sep) => { const i = s.indexOf(sep); return i < 0 ? [s, ''] : [s.slice(0, i), s.slice(i + sep.length)]; };
const kvTable = (pairs, cls = '') => `<table class="kv ${cls}">${pairs.map(([k, v]) =>
  `<tr><th>${esc(k)}</th><td>${esc(v)}</td></tr>`).join('')}</table>`;
const section = (title, inner, open = true, count = '') =>
  `<details class="card"${open ? ' open' : ''}><summary>${esc(title)}${count !== '' ? ` <span class="count">${count}</span>` : ''}</summary>${inner}</details>`;

function timingBar(line) {
  const v = {};
  for (const part of line.split(' · ')) { const m = part.match(/^(\w+) (\d+)ms$/); if (m) v[m[1]] = +m[2]; }
  if (v.total == null) return '';
  // URLSession's connect interval includes TLS, so split it out.
  const parts = [['dns', v.dns], ['connect', v.connect != null ? v.connect - (v.tls ?? 0) : null], ['tls', v.tls],
    ['ttfb', v.ttfb], ['download', v.download]].filter(([, ms]) => ms > 0);
  const used = parts.reduce((a, [, ms]) => a + ms, 0);
  if (v.total > used) parts.push(['other', v.total - used]);
  const scale = Math.max(v.total, used, 1);
  return `<div class="waterfall">${parts.map(([k, ms]) =>
    `<span class="t-${k}" style="flex:${ms / scale}" title="${esc(t('t_' + k))} ${ms}ms"></span>`).join('')}</div>
    <div class="legend">${parts.map(([k, ms]) => `<span><i class="t-${k}"></i>${esc(t('t_' + k))} <b>${ms}ms</b></span>`).join('')}
      <span class="total">${esc(t('t_total'))} <b>${v.total}ms</b></span></div>`;
}

function highlightPlaylist(body) {
  return body.split('\n').map(line => {
    const e = esc(line);
    if (line.startsWith('#EXT')) {
      const [tag, rest] = splitPair(e, ':');
      return `<span class="tag">${tag}</span>${line.includes(':') ? ':' : ''}${rest.replace(/(^|,)([A-Z0-9-]+)=/g, '$1<span class="attr">$2</span>=')}`;
    }
    if (line.startsWith('#')) return `<span class="dim">${e}</span>`;
    return line.trim() ? `<span class="uri">${e}</span>` : e;
  }).join('\n');
}

function renderOverview(r, log) {
  const rows = log.rows, out = [];
  out.push(`<div class="head">
    <div class="line">${statusPill(r)}<span class="method">${esc(r.method)}</span>${kindBadge(r.kind)}<span class="name">${esc(r.name)}</span></div>
    <div class="url mono">${esc(rows.URL?.[0] ?? r.url)}</div></div>`);
  if (!r.finished) out.push(`<div class="callout"><span class="spin"></span> ${esc(t('pending'))}</div>`);
  if (rows.Error) out.push(`<div class="callout err"><b>${esc(t('Error'))}</b>${esc(rows.Error.join('\n'))}</div>`);
  if (rows.Redirect) out.push(`<div class="callout warn"><b>${esc(t('Redirect'))}</b><span class="mono">${esc(rows.Redirect[0])}</span></div>`);
  if (rows.Time && r.finished) out.push(section(t('timing'), timingBar(rows.Time[0])));
  const info = ['Size', 'Speed', 'Segment', 'Conn'].filter(k => rows[k]).map(k => [t(k), rows[k].join(' ')]);
  if (info.length) out.push(`<div class="card grid">${info.map(([k, v]) => `<div><span>${esc(k)}</span><b>${esc(v)}</b></div>`).join('')}</div>`);
  if (rows.Playlist) out.push(section(t('Playlist'), `<ul class="summary">${rows.Playlist.map(l => `<li class="mono">${esc(l)}</li>`).join('')}</ul>`));
  if (log.body != null) {
    const n = log.body.split('\n').length;
    out.push(section(t('playlistBody'), `<pre class="code">${highlightPlaylist(log.body)}</pre>`, n <= 200, n));
  }
  if (rows.Query) out.push(section(t('Query'), kvTable(rows.Query.map(q => splitPair(q, '='))), true, rows.Query.length));
  if (rows.Response) out.push(section(t('Response'), kvTable(rows.Response.map(h => splitPair(h, ': '))), true, rows.Response.length));
  if (rows.Request) out.push(section(t('Request'), kvTable(rows.Request.map(h => splitPair(h, ': '))), false, rows.Request.length));
  return `<div class="overview">${out.join('')}</div>`;
}

function renderDetail(text) {
  state.detailText = text;
  const r = state.records.find(r => r.id === state.record);
  const log = text != null && r ? parseLog(text) : null;
  const tab = log ? state.tab : 'raw';
  $('tabs').hidden = !log;
  document.querySelectorAll('#tabs button').forEach(b => b.classList.toggle('on', b.dataset.tab === tab));
  $('detail').innerHTML = text == null ? empty(t('pickRequest'))
    : tab === 'overview' ? renderOverview(r, log) : `<pre class="raw">${esc(text)}</pre>`;
  $('detailActions').innerHTML = r ? `<strong>#${r.id}</strong><span class="spacer"></span>
    <button data-act="log">${esc(t('copyRequest'))}</button>
    <button data-act="url">${esc(t('copyUrl'))}</button>
    <button data-act="curl">${esc(t('copyCurl'))}</button>
    ${r.hasPlaylist ? `<button data-act="playlist">${esc(t('copyPlaylist'))}</button>` : ''}` : `<strong>${esc(t('detail'))}</strong>`;
}
$('tabs').onclick = e => {
  const tab = e.target.dataset.tab; if (!tab) return;
  state.tab = tab; store.set('hlsi_tab', tab); renderDetail(state.detailText);
};
$('detailActions').onclick = e => {
  const act = e.target.dataset.act; const r = state.records.find(r => r.id === state.record);
  if (!act || !r) return;
  if (act === 'log') copy(state.detailText ?? '', 'request');
  if (act === 'url') copy(r.url, 'URL');
  if (act === 'curl') copyPath(`/records/${r.id}/curl`, 'cURL');
  if (act === 'playlist') copyPath(`/records/${r.id}/playlist`, 'playlist');
};
async function loadDetail() {
  if (state.record == null) return renderDetail(null);
  try {
    const text = await get(`/records/${state.record}`, true);
    const r = state.records.find(r => r.id === state.record);
    state.detailFinished = !r || r.finished;
    renderDetail(text);
  } catch { renderDetail(t('recordGone')); }
}

// ---- LAN link (other machines on the same Wi-Fi; the link carries the token)
function renderLAN() {
  const box = $('lan'), urls = state.lan;
  box.hidden = !urls.length;
  if (!urls.length) return;
  const host = new URL(urls[0]).host;
  box.innerHTML = `${esc(t('lanLabel'))} <a href="${esc(urls[0])}" title="${esc(urls.join('\n'))}">${esc(host)}</a>
    <button id="copyLAN">${esc(t('copyLan'))}</button>`;
  $('copyLAN').onclick = () => copy(urls.join('\n'), t('lanLink'));
}
async function loadLAN() {
  try { state.lan = (await get('/info')).lan; renderLAN(); }
  catch { /* old app build or offline: just hide */ }
}

// ---- polling
async function refresh() {
  try {
    const sessions = await get('');
    setConn(true);
    const json = JSON.stringify(sessions);
    if (json !== state.sessionsJSON) { state.sessionsJSON = json; state.sessions = sessions; renderSessions(); renderSessionBar(); }
    if (state.session != null) {
      try {
        const detail = await get(`/sessions/${state.session}`);
        const rj = JSON.stringify(detail.records);
        if (rj !== state.recordsJSON) { state.recordsJSON = rj; state.records = detail.records; renderRecords(); }
      } catch { state.records = []; state.recordsJSON = ''; renderRecords(); }
      if (state.record != null && !state.detailFinished) loadDetail();
    } else { state.records = []; renderRecords(); }
  } catch { setConn(false); }
}

$('lang').innerHTML = Object.keys(I18N).map(l => `<button data-lang="${l}">${l.toUpperCase()}</button>`).join('');
const savedLang = store.get('hlsi_lang');
state.lang = I18N[savedLang] ? savedLang : (navigator.language || '').toLowerCase().startsWith('vi') ? 'vi' : 'en';
state.tab = store.get('hlsi_tab') === 'raw' ? 'raw' : 'overview';
readHash(); renderKinds(); applyI18n();
refresh().then(() => { if (state.record != null) loadDetail(); });
setInterval(refresh, 2000);
loadLAN();
setInterval(loadLAN, 15000); // the Wi-Fi address can change

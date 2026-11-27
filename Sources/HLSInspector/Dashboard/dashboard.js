// HLS Inspector dashboard. Everything comes from the debug API (HLSInspectorAPI.swift), polled every 2 s.
// ponytail: whole table re-rendered when the JSON changes; virtualize if 3000-row sessions feel slow.

const API = '/__inspector';
const $ = id => document.getElementById(id);
const state = { session: null, record: null, sessions: [], records: [], recordsJSON: '', sessionsJSON: '', detailFinished: true };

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

const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const time = iso => new Date(iso).toLocaleTimeString('vi-VN');
function size(b) {
  if (b < 1024) return b + ' B';
  if (b < 1048576) return (b / 1024).toFixed(1) + ' KB';
  return (b / 1048576).toFixed(1) + ' MB';
}
function statusCell(r) {
  if (r.status != null) return `<span class="s${String(r.status)[0]}">${r.status}</span>`;
  return r.finished ? '<span class="serr">ERR</span>' : '<span class="spend">…</span>';
}
const isFailed = r => r.error != null || (r.status ?? 0) >= 400;

async function get(path, asText) {
  const res = await fetch(API + path, { cache: 'no-store' });
  if (!res.ok) throw new Error(res.status);
  return asText ? res.text() : res.json();
}

function toast(msg) {
  const t = $('toast'); t.textContent = msg; t.classList.add('show');
  clearTimeout(toast.timer); toast.timer = setTimeout(() => t.classList.remove('show'), 1500);
}
// navigator.clipboard needs a secure context (localhost ok, LAN IP not), so fall back to execCommand.
async function copy(text, label) {
  try { await navigator.clipboard.writeText(text); }
  catch {
    const ta = document.createElement('textarea'); ta.value = text; document.body.appendChild(ta);
    ta.select(); document.execCommand('copy'); ta.remove();
  }
  toast('Đã copy ' + label);
}
async function copyPath(path, label) {
  try { await copy(await get(path, true), label); } catch (e) { toast('Lỗi: ' + e.message); }
}

function setConn(ok) {
  $('conn').innerHTML = ok ? '<span class="dot on"></span> đã kết nối'
                           : '<span class="dot"></span> mất kết nối (app tắt hoặc đang ở background?)';
}

// ---- sessions
function renderSessions() {
  const box = $('sessions');
  if (!state.sessions.length) { box.innerHTML = '<div class="empty">Chưa có URL nào được phát</div>'; return; }
  box.innerHTML = state.sessions.map(s => `
    <div class="session${s.id === state.session ? ' sel' : ''}" data-id="${s.id}">
      <div class="top"><span class="dot${s.active ? ' on' : ''}"></span>${s.active ? 'Đang phát' : 'Đã dừng'}
        <span class="spacer"></span>${time(s.startedAt)}</div>
      <div class="name">${esc(s.name)}</div>
      <div class="url">${esc(s.url)}</div>
      <div class="meta${s.failed ? ' bad' : ''}">#${s.id} · ${s.requests} requests${s.failed ? ` · ${s.failed} lỗi` : ''}</div>
    </div>`).join('');
}
$('sessions').onclick = e => {
  const el = e.target.closest('.session'); if (!el) return;
  selectSession(+el.dataset.id);
};
function selectSession(id) {
  state.session = id; state.record = null; state.recordsJSON = '';
  writeHash(); renderSessions(); renderDetail(null); refresh();
}

function renderSessionActions() {
  const s = state.sessions.find(s => s.id === state.session);
  $('sessionActions').innerHTML = s ? `
    <button data-act="url">Copy URL</button>
    <button data-act="log">Copy toàn bộ log</button>
    <a class="btn" href="${API}/sessions/${s.id}/log" download="hls-session-${s.id}.txt">Tải log</a>
    <button class="danger" data-act="del">Xoá</button>` : '';
}
$('sessionActions').onclick = async e => {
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
  if (!confirm('Xoá toàn bộ log?')) return;
  await fetch(API, { method: 'DELETE' });
  state.session = null; state.record = null; writeHash(); renderDetail(null); refresh();
};

// ---- records
function renderRecords() {
  const box = $('records');
  if (state.session == null) { box.innerHTML = '<div class="empty">Chọn một URL bên trái</div>'; return; }
  const q = $('filter').value.toLowerCase(), onlyErr = $('onlyErr').checked;
  const rows = state.records.filter(r => (!q || r.url.toLowerCase().includes(q)) && (!onlyErr || isFailed(r)));
  if (!rows.length) { box.innerHTML = '<div class="empty">Không có request</div>'; return; }
  box.innerHTML = `<table><thead><tr><th>#</th><th>Status</th><th>Loại</th><th>Tên</th>
    <th class="num">Size</th><th class="num">ms</th><th>Giờ</th></tr></thead><tbody>` +
    rows.map(r => `<tr data-id="${r.id}" class="${r.id === state.record ? 'sel' : ''}" title="${esc(r.error || r.url)}">
      <td class="mono">${r.id}</td><td class="mono">${statusCell(r)} ${r.method === 'GET' ? '' : esc(r.method)}</td>
      <td>${esc(r.kind)}</td><td class="name">${esc(r.name)}</td>
      <td class="num">${r.finished ? size(r.bytes) : ''}</td><td class="num">${r.finished ? r.ms : ''}</td>
      <td>${time(r.startedAt)}</td></tr>`).join('') + '</tbody></table>';
}
$('records').onclick = e => {
  const tr = e.target.closest('tr[data-id]'); if (!tr) return;
  state.record = +tr.dataset.id; writeHash(); renderRecords(); loadDetail();
};
$('filter').oninput = renderRecords;
$('onlyErr').onchange = renderRecords;

// ---- detail
function renderDetail(text) {
  const r = state.records.find(r => r.id === state.record);
  $('detail').textContent = text ?? 'Chọn một request';
  $('detail').className = text == null ? 'empty' : '';
  $('detailActions').innerHTML = r ? `<strong>#${r.id}</strong>
    <button data-act="log">Copy request</button>
    <button data-act="url">Copy URL</button>
    <button data-act="curl">Copy cURL</button>
    ${r.hasPlaylist ? '<button data-act="playlist">Copy playlist</button>' : ''}` : '<strong>Chi tiết request</strong>';
}
$('detailActions').onclick = e => {
  const act = e.target.dataset.act; const r = state.records.find(r => r.id === state.record);
  if (!act || !r) return;
  if (act === 'log') copy($('detail').textContent, 'request');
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
  } catch { renderDetail('Request đã bị xoá'); }
}

// ---- LAN link (other machines on the same Wi-Fi; the link carries the token)
async function loadLAN() {
  try {
    const urls = (await get('/info')).lan;
    const box = $('lan');
    box.hidden = !urls.length;
    if (!urls.length) return;
    const host = new URL(urls[0]).host;
    box.innerHTML = `Máy khác cùng Wi-Fi: <a href="${esc(urls[0])}" title="${esc(urls.join('\n'))}">${esc(host)}</a>
      <button id="copyLAN">Copy link LAN</button>`;
    $('copyLAN').onclick = () => copy(urls.join('\n'), 'link LAN');
  } catch { /* old app build or offline: just hide */ }
}

// ---- polling
async function refresh() {
  try {
    const sessions = await get('');
    setConn(true);
    const json = JSON.stringify(sessions);
    if (json !== state.sessionsJSON) { state.sessionsJSON = json; state.sessions = sessions; renderSessions(); }
    renderSessionActions();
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

readHash();
refresh().then(() => { if (state.record != null) loadDetail(); });
setInterval(refresh, 2000);
loadLAN();
setInterval(loadLAN, 15000); // the Wi-Fi address can change

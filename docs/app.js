/* 맞땀 앱 — 규칙은 서버(supabase/schema.sql)가 강제하고, 이 파일은 화면만 담당합니다. */
(() => {
'use strict';
const cfg = window.MATTTAM_CONFIG || {};
const $ = s => document.querySelector(s);
const show = (el, on) => { el.hidden = !on; };
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

if (!cfg.url || !cfg.anonKey || !window.supabase) { show($('#noConfig'), true); return; }
const sb = window.supabase.createClient(cfg.url, cfg.anonKey);

const SITE = location.origin + location.pathname;
const MAX_FILE = 20 * 1024 * 1024;
const MAX_VIDEO_SEC = 30;
const COLORS = ['#ff4d2e', '#1f9d6a', '#7a4cff', '#e0a100', '#1b7fd1', '#d6336c'];

let me = null;
let EX = {}, EX_ORDER = [];
let status = { entered: false, rested: false, passes_left: 2, points: 0, today: {} };
let posts = [], comments = {}, sentMap = {}, inbox = [];
let myEntry = {}, duels = [], legend = null, bet = null;
let cheers = [], battle = null, following = [], msgs = { unread: 0, items: [] }, feedTab = 'all';
const openMsg = new Set();
let badges = null, buddy = null, crew = undefined, cond = null;
const urls = {};
const avatars = {}, avUrls = {}; // 사용자 id → 프로필 사진 경로 / 경로 → 임시 주소
const openCmt = new Set();
let loading = false, pending = false;

/* ---------- 도우미 ---------- */
const num = a => Number(a);
const fmt = (a, ex) => { const e = EX[ex]; if (!e) return String(a); const n = num(a); return (e.unit === 'km' ? String(Math.round(n * 10) / 10) : String(Math.round(n))) + e.unit; };
const exName = ex => EX[ex]?.name || ex;
const color = s => COLORS[[...String(s)].reduce((a, c) => a + c.charCodeAt(0), 0) % COLORS.length];
function ago(ts) {
  const m = Math.floor((Date.now() - new Date(ts).getTime()) / 60000);
  if (m < 1) return '방금';
  if (m < 60) return `${m}분 전`;
  if (m < 1440) return `${Math.floor(m / 60)}시간 전`;
  const d = new Date(ts); return `${d.getMonth() + 1}월 ${d.getDate()}일`;
}
function left(dl) {
  const m = Math.max(0, Math.floor((new Date(dl).getTime() - Date.now()) / 60000));
  return m ? `${Math.floor(m / 60)}시간 ${m % 60}분 남음` : '시간 종료';
}
function toast(t, bad) {
  const e = $('#toast'); e.textContent = t; e.classList.toggle('bad', !!bad); e.classList.add('show');
  clearTimeout(toast.h); toast.h = setTimeout(() => e.classList.remove('show'), 3500);
}
function friendly(e) {
  const m = (e && (e.message || e.error_description)) || String(e);
  const map = [
    ['row-level security', '아직 할 수 없어요. 같은 운동을 같은 양 이상 오늘 인증해야 해요.'],
    ['duplicate key', '이미 처리됐어요.'],
    ['Invalid login credentials', '이메일 또는 비밀번호가 맞지 않아요.'],
    ['User already registered', '이미 가입된 이메일이에요. 로그인해 주세요.'],
    ['Email not confirmed', '가입 확인 메일의 링크를 먼저 눌러 주세요.'],
    ['Password should be', '비밀번호는 6자 이상이어야 해요.'],
    ['rate limit', '요청이 많아요. 잠시 후 다시 시도해 주세요.'],
    ['Failed to fetch', '인터넷 연결을 확인해 주세요.'],
    ['NetworkError', '인터넷 연결을 확인해 주세요.'],
    ['exceeded the maximum allowed size', '파일이 너무 커요 (최대 20MB).'],
    ['mime type', '사진(jpg·png·webp)이나 영상(mp4·mov·webm)만 올릴 수 있어요.']
  ];
  for (const [k, v] of map) if (m.toLowerCase().includes(k.toLowerCase())) return v;
  return m;
}
const unwrap = r => { if (r.error) throw r.error; return r.data; };

/* ---------- 로그인 / 가입 ---------- */
let mode = 'login';
for (const b of document.querySelectorAll('.tabs button')) {
  b.addEventListener('click', () => {
    mode = b.dataset.tab;
    for (const x of document.querySelectorAll('.tabs button')) x.classList.toggle('on', x === b);
    show($('#nickRow'), mode === 'signup');
    $('#authBtn').textContent = mode === 'signup' ? '가입하기' : '로그인';
    $('#pw').autocomplete = mode === 'signup' ? 'new-password' : 'current-password';
    $('#authErr').textContent = '';
  });
}
const NICK_RE = /^[0-9A-Za-z가-힣_]{2,12}$/;
let nickTimer;
$('#nick').addEventListener('input', () => {
  clearTimeout(nickTimer);
  const n = $('#nick').value.trim(), msg = $('#nickMsg');
  msg.className = 'msg';
  if (!n) { msg.textContent = ''; return; }
  if (!NICK_RE.test(n)) { msg.textContent = '2~12자, 한글·영문·숫자·밑줄(_)만 쓸 수 있어요'; msg.classList.add('bad'); return; }
  nickTimer = setTimeout(async () => {
    const { data, error } = await sb.rpc('nickname_available', { n });
    if (error) { msg.textContent = ''; return; }
    msg.textContent = data ? '사용할 수 있어요' : '이미 있는 닉네임이에요';
    msg.classList.add(data ? 'ok' : 'bad');
  }, 350);
});
$('#authForm').addEventListener('submit', async e => {
  e.preventDefault();
  const err = $('#authErr'); err.style.color = ''; err.textContent = '';
  const email = $('#email').value.trim(), password = $('#pw').value;
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) { err.textContent = '이메일을 확인해 주세요.'; return; }
  if (password.length < 6) { err.textContent = '비밀번호는 6자 이상이어야 해요.'; return; }
  const btn = $('#authBtn'); btn.disabled = true;
  try {
    if (mode === 'signup') {
      const nickname = $('#nick').value.trim();
      if (!NICK_RE.test(nickname)) throw new Error('닉네임은 2~12자, 한글·영문·숫자·밑줄(_)만 쓸 수 있어요.');
      if (!unwrap(await sb.rpc('nickname_available', { n: nickname }))) throw new Error('이미 있는 닉네임이에요.');
      const data = unwrap(await sb.auth.signUp({ email, password, options: { data: { nickname }, emailRedirectTo: SITE } }));
      if (!data.session) { err.style.color = 'var(--ok)'; err.textContent = '가입 확인 메일을 보냈어요. 메일의 링크를 누른 뒤 로그인해 주세요.'; }
    } else {
      unwrap(await sb.auth.signInWithPassword({ email, password }));
    }
  } catch (x) { err.textContent = friendly(x); }
  btn.disabled = false;
});
$('#logout').addEventListener('click', () => sb.auth.signOut());

sb.auth.onAuthStateChange((_ev, session) => { setTimeout(() => onSession(session), 0); });

async function onSession(session) {
  if (!session) {
    me = null; $('#pw').value = ''; document.querySelector('[data-tab="login"]').click(); show($('#authBox'), true); show($('#main'), false); show($('#who'), false); show($('#openBtn'), false); show($('#tabbar'), false); setView('home');
    return;
  }
  if (me && me.id === session.user.id) return;
  me = { id: session.user.id, nickname: '' };
  show($('#authBox'), false); show($('#main'), true); show($('#who'), true); show($('#openBtn'), true); show($('#tabbar'), true);
  try {
    if (!EX_ORDER.length) await loadExercises();
    const p = unwrap(await sb.from('profiles').select('nickname').eq('id', me.id).single());
    me.nickname = p.nickname; $('#meName').textContent = p.nickname;
  } catch (x) { toast(friendly(x), true); }
  await loadAll();
  await handleCrewInvite();
}

/* ---------- 휴대폰 알림 ---------- */
const PUSH_HIDE = 'matttam_push_hide';
const isIOS = () => /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const isStandalone = () => window.matchMedia?.('(display-mode: standalone)').matches || navigator.standalone === true;
const pushOK = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
let pushSubbed = false, lastFlush = 0;
if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('sw.js').then(async reg => {
    try { pushSubbed = !!(await reg.pushManager?.getSubscription()); } catch (_) {}
    renderPushBar();
  }).catch(() => {});
}
function renderPushBar() {
  const el = $('#pushBar'); if (!el) return;
  let hidden = false; try { hidden = localStorage.getItem(PUSH_HIDE) === '1'; } catch (_) {}
  if (!me || hidden || pushSubbed) { el.innerHTML = ''; return; }
  if (pushOK() && Notification.permission !== 'denied') {
    el.innerHTML = `<div class="pbar"><p><b>🔔 알림 켜기</b><small>땀 메시지 · 도전장 · "오늘 연속 끊겨요" 경고를 휴대폰으로 받아요</small></p><button class="go sm" id="pushOn">켜기</button><button class="link" id="pushX" aria-label="알림 안내 닫기">✕</button></div>`;
  } else if (isIOS() && !isStandalone()) {
    el.innerHTML = `<div class="pbar"><p><b>🔔 아이폰은 알림을 받으려면</b><small>Safari 아래 공유 버튼 → "홈 화면에 추가" → 홈 화면의 맞땀 아이콘으로 열고 여기서 알림을 켜 주세요</small></p><button class="link" id="pushX" aria-label="알림 안내 닫기">✕</button></div>`;
  } else if (pushOK() && Notification.permission === 'denied') {
    el.innerHTML = `<div class="pbar"><p><b>🔕 알림이 꺼져 있어요</b><small>휴대폰 설정에서 이 앱(또는 브라우저)의 알림을 허용하면 받을 수 있어요</small></p><button class="link" id="pushX" aria-label="알림 안내 닫기">✕</button></div>`;
  } else el.innerHTML = '';
}
const urlB64 = s => { const t = s.replace(/-/g, '+').replace(/_/g, '/'); return Uint8Array.from(atob(t + '='.repeat((4 - t.length % 4) % 4)), c => c.charCodeAt(0)); };
async function enablePush() {
  const perm = await Notification.requestPermission();
  if (perm !== 'granted') { toast('알림을 허용해야 받을 수 있어요', true); renderPushBar(); return; }
  const reg = await navigator.serviceWorker.ready;
  let key = unwrap(await sb.rpc('push_public_key'));
  if (!key) key = unwrap(await sb.functions.invoke('push', { body: { action: 'key' } }))?.publicKey;
  if (!key) throw new Error('알림 준비가 아직 안 됐어요. 잠시 후 다시 눌러 주세요');
  const sub = (await reg.pushManager.getSubscription()) || await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: urlB64(key) });
  const j = sub.toJSON();
  unwrap(await sb.rpc('save_push_sub', { p_endpoint: j.endpoint, p_p256dh: j.keys.p256dh, p_auth: j.keys.auth }));
  pushSubbed = true; renderPushBar();
  toast('알림을 켰어요! 땀 메시지와 도전장이 오면 알려 드릴게요');
}
// 쌓인 알림 보내기 (앱이 열리거나 새로고침될 때, 15초에 한 번까지)
function flushPush() {
  if (!sb.functions || Date.now() - lastFlush < 15000) return;
  lastFlush = Date.now();
  sb.functions.invoke('push', { body: {} }).catch(() => {});
}
document.addEventListener('click', async e => {
  if (e.target.closest('#pushX')) { try { localStorage.setItem(PUSH_HIDE, '1'); } catch (_) {} renderPushBar(); return; }
  const b = e.target.closest('#pushOn'); if (!b) return;
  b.disabled = true;
  try { await enablePush(); } catch (x) { toast(friendly(x), true); b.disabled = false; }
});
/* ---------- 공지 ---------- */
// 새 공지는 맨 위에 추가하고 id를 1씩 올리면 됨 (안 읽은 공지가 있으면 빨간 점 + 위쪽 안내 줄)
const NOTICES = [
  { id: 2, date: '2026-12-10', title: '🔔 휴대폰 알림이 생겼어요', items: [
    '화면 위 <b>"🔔 알림 켜기"</b>를 누르면 휴대폰으로 알림을 받아요.',
    '받는 알림: 땀 메시지·답장, 내 인증에 달린 댓글과 응원, 같이하자 초대, 1:1·크루 대결 도전장과 수락.',
    '매일 밤 9시, 오늘 아직 인증을 안 해서 연속 기록이나 연속 내기가 끊기기 직전이면 한 번 알려 드려요.',
    '<b>아이폰</b>은 Safari 공유 버튼 → "홈 화면에 추가" → 홈 화면의 맞땀 아이콘으로 열어야 알림을 켤 수 있어요 (iOS 16.4 이상).',
    '알림을 끄고 싶으면 휴대폰 설정에서 맞땀(또는 브라우저) 알림을 끄면 돼요.' ] },
  { id: 1, date: '2026-12-10', title: '✨ 그동안 새로 생긴 기능', items: [
    '<b>팔로우</b> · 마음에 드는 사람을 팔로우하고, 피드의 "팔로잉" 탭에서 그 사람 운동만 모아 봐요.',
    '<b>땀 메시지</b> · 같은 운동을 같은 양 이상 해낸 사람만 보낼 수 있는 응원 메시지. 답장은 한 번.',
    '<b>입장 난이도</b> · 기본은 가장 쉬운 단계. 종목마다 내 기준을 자유롭게 올릴 수 있어요.',
    '<b>1:1 대결</b> · 친구와 3일 합계 승부. 진 사람은 2일 벌칙 운동, 안 하면 이긴 사람이 2일 동안 칭호를 붙여요.',
    '<b>크루 대결</b> · 3일 동안 1인당 평균으로 승부, 종목은 도전한 크루가 골라요. 진 크루가 벌칙을 안 하면 2일 동안 크루 이름이 바뀌어요.',
    '<b>땀 레전드 👑</b> · 종목마다 최근 90일 동안 운동한 날이 가장 많은 사람이 왕관을 써요.',
    '<b>연속 내기</b> · 7일 연속에 0·10·30·50P를 걸고, 성공하면 2배에 보너스 10P.',
    '<b>프로필</b> · 내 운동 한 줄 소개, 주력 운동, 최고 기록 하이라이트가 보여요.',
    '<b>축하 카드</b> · 친구가 기록을 세우면 피드에 축하 카드가 떠요.' ] },
];
const NEWS_SEEN = 'matttam_news_seen';
let newsAuto = false;
const newsSeen = () => { try { return +localStorage.getItem(NEWS_SEEN) || 0; } catch (_) { return 0; } };
function renderNews() {
  const unread = NOTICES.filter(n => n.id > newsSeen());
  const dot = $('#newsDot'); if (dot) dot.hidden = !unread.length;
  const bar = $('#newsBar'); if (!bar) return;
  bar.innerHTML = me && unread.length
    ? `<button type="button" class="pbar nbar" id="newsOpen"><p><b>📢 새 소식 · ${esc(unread[0].title)}</b><small>눌러서 자세히 보기${unread.length > 1 ? ` (새 공지 ${unread.length}개)` : ''}</small></p></button>`
    : '';
  // 안 읽은 공지는 앱을 열 때 한 번 팝업으로 (다른 창이 열려 있으면 다음 기회에)
  if (me && unread.length && !newsAuto && !document.querySelector('.sheet.open')) { newsAuto = true; openNews(); }
}
function openNews() {
  const seen = newsSeen();
  $('#nlist').innerHTML = NOTICES.map(n => `<div class="nitem"><h3>${esc(n.title)}${n.id > seen ? '<span class="nnew">NEW</span>' : ''}</h3><time>${n.date}</time><ul>${n.items.map(i => `<li>${i}</li>`).join('')}</ul></div>`).join('');
  try { localStorage.setItem(NEWS_SEEN, String(Math.max(...NOTICES.map(n => n.id)))); } catch (_) {}
  $('#nsheet').classList.add('open');
  renderNews();
}
document.addEventListener('click', e => {
  if (e.target.closest('#newsBtn, #newsOpen')) { openNews(); return; }
  if (e.target.id === 'nsheet' || e.target.closest('#nclose')) $('#nsheet').classList.remove('open');
});
/* ---------- 내 입장 난이도 ---------- */
const entryOf = code => Math.max(EX[code]?.min ?? 0, num(myEntry[code] || 0));
function renderGateList() {
  if (!EX_ORDER.length) return;
  const up = EX_ORDER.some(k => entryOf(k) > EX[k].min);
  $('#gateList').innerHTML = EX_ORDER.map(k => `<li>${esc(EX[k].name)} ${esc(fmt(entryOf(k), k))}${entryOf(k) > EX[k].min ? ' <small class="upm">내 기준</small>' : ''}</li>`).join('')
    + '<li>직접 만든 종목: 10회 · 5분 · 60초 · 1km</li>';
  $('#diffBtn').textContent = up ? '🔥 내 입장 난이도 바꾸기 (올려 둠)' : '🔥 내 입장 난이도 올리기 · 더 세게 도전';
}
const ENTRY_CAP = { '회': 1000, 'km': 50, '분': 300, '초': 3600 };
function openDiff() {
  $('#dlist').innerHTML = EX_ORDER.map(k => `<label class="drow"><span>${esc(EX[k].name)}<small>기본 ${esc(fmt(EX[k].min, k))}</small></span>
    <input type="number" inputmode="decimal" min="${EX[k].min}" max="${ENTRY_CAP[EX[k].unit] || 1000}" step="${EX[k].unit === 'km' ? '0.1' : '1'}" value="${entryOf(k)}" data-dex="${esc(k)}" aria-label="${esc(EX[k].name)} 입장 기준"><b>${esc(EX[k].unit)}</b></label>`).join('');
  $('#derr').textContent = '';
  $('#dsheet').classList.add('open');
}
$('#diffBtn').addEventListener('click', openDiff);
$('#dclose').addEventListener('click', () => $('#dsheet').classList.remove('open'));
$('#dsheet').addEventListener('click', async e => {
  if (e.target.id === 'dsheet') { $('#dsheet').classList.remove('open'); return; }
  const m = e.target.closest('[data-mult]'); if (!m) return;
  const x = Number(m.dataset.mult);
  for (const inp of $('#dlist').querySelectorAll('[data-dex]')) {
    const k = inp.dataset.dex, cap = ENTRY_CAP[EX[k].unit] || 1000;
    inp.value = Math.min(cap, Math.round(EX[k].min * x * 10) / 10);
  }
});
$('#dsave').addEventListener('click', async () => {
  const btn = $('#dsave'), err = $('#derr'); err.textContent = '';
  const changes = [];
  for (const inp of $('#dlist').querySelectorAll('[data-dex]')) {
    const k = inp.dataset.dex, v = Number(inp.value), cap = ENTRY_CAP[EX[k].unit] || 1000;
    if (!(v > 0)) { err.textContent = `${EX[k].name} 기준을 넣어 주세요.`; return; }
    if (v < EX[k].min) { err.textContent = `${EX[k].name}은(는) 기본 ${fmt(EX[k].min, k)}보다 낮출 수 없어요.`; return; }
    if (v > cap) { err.textContent = `${EX[k].name}은(는) ${fmt(cap, k)}까지 정할 수 있어요.`; return; }
    if (v !== entryOf(k)) changes.push([k, v]);
  }
  if (!changes.length) { $('#dsheet').classList.remove('open'); return; }
  btn.disabled = true;
  try {
    for (const [k, v] of changes) unwrap(await sb.rpc('set_my_entry', { p_exercise: k, p_amount: v }));
    $('#dsheet').classList.remove('open');
    const wasIn = status.entered;
    await loadAll();
    toast(wasIn && !status.entered ? '입장 난이도를 올렸어요. 새 기준만큼 인증하면 오늘 피드가 다시 열려요' : '입장 난이도를 저장했어요');
  } catch (x) { err.textContent = friendly(x); }
  btn.disabled = false;
});

/* ---------- 데이터 불러오기 ---------- */
async function loadExercises() {
  const rows = unwrap(await sb.from('exercises').select('*'));
  const order = ['push', 'squat', 'pull', 'rope', 'run', 'bike'];
  const pre = rows.filter(r => r.is_preset).sort((a, b) => order.indexOf(a.code) - order.indexOf(b.code));
  const custom = rows.filter(r => !r.is_preset).sort((a, b) => a.name.localeCompare(b.name, 'ko'));
  EX = {}; EX_ORDER = pre.map(r => r.code);
  for (const r of rows) EX[r.code] = { name: r.name, unit: r.unit, min: num(r.entry_min), track: r.unit === 'km', preset: !!r.is_preset };
  renderGateList();
  $('#exBtns').innerHTML = pre.map(r => `<button type="button" data-ex="${esc(r.code)}">${esc(r.name)}</button>`).join('') + '<button type="button" data-ex="__custom">직접 입력</button>';
  $('#exList').innerHTML = custom.map(r => `<option value="${esc(r.name)}">${esc(r.unit)}</option>`).join('');
}

async function loadAll() {
  if (!me) return;
  if (loading) { pending = true; while (loading) await new Promise(r => setTimeout(r, 50)); return; }
  loading = true;
  do {
  pending = false;
  try {
    const [st, inv, fd, bd, bu, cw, cd, ch, bt, fw, mg, en, du, lg, bb] = await Promise.all([
      sb.rpc('my_status'), sb.rpc('my_invites'),
      sb.from('feed').select('*').order('created_at', { ascending: false }).limit(60),
      sb.rpc('my_badges'), sb.rpc('my_buddy'), sb.rpc('my_crew'), sb.rpc('my_condition'), sb.rpc('recent_highlights'), sb.rpc('my_battle'), sb.rpc('my_following'), sb.rpc('my_messages'), sb.rpc('my_entry'), sb.rpc('my_duels'), sb.rpc('legends'), sb.rpc('my_bet')
    ]);
    status = unwrap(st); inbox = unwrap(inv) || []; posts = unwrap(fd) || [];
    if (!bd.error) badges = bd.data;
    if (!bu.error) buddy = bu.data;
    if (!cw.error) crew = cw.data;
    if (!cd.error) cond = cd.data;
    cheers = ch.error ? [] : ch.data || [];
    if (!bt.error) battle = bt.data;
    if (!fw.error) following = fw.data || [];
    if (!mg.error) msgs = mg.data || { unread: 0, items: [] };
    if (!en.error) { myEntry = en.data || {}; renderGateList(); }
    if (!du.error) duels = du.data || [];
    if (!lg.error) { legend = lg.data; crownNews(); }
    if (!bb.error) bet = bb.data;
    if ([...posts, ...inbox].some(p => !EX[p.exercise]) || Object.keys(status.today || {}).some(k => !EX[k])) await loadExercises();
    const ids = posts.map(p => p.id), mine = posts.filter(p => p.user_id === me.id).map(p => p.id);
    const [cm, si] = await Promise.all([
      ids.length ? sb.from('comments').select('id,workout_id,body,created_at,user_id,profiles(nickname)').in('workout_id', ids).order('created_at') : { data: [] },
      mine.length ? sb.rpc('sent_invites', { wids: mine }) : { data: [] }
    ]);
    comments = {}; for (const c of unwrap(cm) || []) (comments[c.workout_id] ||= []).push(c);
    sentMap = {}; for (const s of unwrap(si) || []) (sentMap[s.workout_id] ||= []).push(s);
    const need = [...new Set(posts.map(p => p.media_path))].filter(p => !urls[p] || urls[p].exp < Date.now());
    if (need.length) {
      const signed = unwrap(await sb.storage.from('proofs').createSignedUrls(need, 3600)) || [];
      for (const s of signed) if (s.signedUrl && s.path) urls[s.path] = { url: s.signedUrl, exp: Date.now() + 50 * 60000 };
    }
    try {
      const names = (crew && crew.members || []).map(m => m.nickname);
      if (names.length) {
        const cr = await sb.from('profiles').select('id,nickname').in('nickname', names);
        if (!cr.error) { crewIdOf = {}; for (const x of cr.data || []) crewIdOf[x.nickname] = x.id; crewIds = Object.values(crewIdOf); }
      } else { crewIds = []; crewIdOf = {}; }
    } catch (_) {}
    try { await loadAvatars([me.id, ...posts.map(p => p.user_id), ...crewIds]); } catch (_) { /* 사진 없이 */ }
    try { const mr = await sb.from('feed').select('exercise').eq('user_id', me.id).order('created_at', { ascending: false }).limit(30); if (!mr.error) myRecent = mr.data || []; } catch (_) {}
  } catch (x) { toast(friendly(x), true); }
  try { render(); } catch (x) { console.error(x); }
  try { renderNews(); renderPushBar(); flushPush(); } catch (_) {}
  } while (pending && me);
  loading = false;
}

/* ---------- 프로필 사진 ---------- */
async function loadAvatars(uids) {
  uids = [...new Set(uids.filter(Boolean))]; if (!uids.length) return;
  const r = await sb.from('profiles').select('id,avatar_path,outfit').in('id', uids);
  if (r.error) return;
  for (const x of r.data || []) { avatars[x.id] = x.avatar_path || null; outfits[x.id] = x.outfit || {}; }
  const need = [...new Set(uids.map(u => avatars[u]).filter(Boolean))].filter(p => !avUrls[p] || avUrls[p].exp < Date.now());
  if (!need.length) return;
  const signed = await sb.storage.from('avatars').createSignedUrls(need, 3600);
  for (const x of signed.data || []) if (x.signedUrl && x.path) avUrls[x.path] = { url: x.signedUrl, exp: Date.now() + 50 * 60000 };
}
const avSrc = uid => { const p = avatars[uid]; return p && avUrls[p] ? avUrls[p].url : null; };
function avHtml(uid, nick) {
  const src = avSrc(uid);
  return src ? `<div class="av avp"><img src="${esc(src)}" alt=""></div>` : `<div class="av" style="background:${color(nick)}">${esc([...nick][0])}</div>`;
}
// 사진을 가운데 정사각형으로 잘라 작게 줄임 (그림 기능이 없는 브라우저면 원본 그대로, 2MB 이하만)
async function squareJpeg(f) {
  let bmp = null;
  try { bmp = await createImageBitmap(f); } catch (_) {}
  const c = document.createElement('canvas'); c.width = c.height = 320;
  const g = bmp && c.getContext && c.getContext('2d');
  if (!g) {
    if (!/^image\/(jpeg|png|webp)$/.test(f.type)) throw new Error('JPG·PNG 사진만 올릴 수 있어요');
    if (f.size > 2 * 1024 * 1024) throw new Error('사진이 너무 커요 (2MB 이하)');
    return { blob: f, type: f.type, ext: f.type.split('/')[1].replace('jpeg', 'jpg') };
  }
  const k = Math.min(bmp.width, bmp.height);
  g.drawImage(bmp, (bmp.width - k) / 2, (bmp.height - k) / 2, k, k, 0, 0, 320, 320);
  const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.86));
  if (!blob) throw new Error('사진을 줄이지 못했어요');
  return { blob, type: 'image/jpeg', ext: 'jpg' };
}
async function setMyAvatar(f) {
  const up = await squareJpeg(f);
  const path = `${me.id}/a-${Date.now()}.${up.ext}`;
  unwrap(await sb.storage.from('avatars').upload(path, up.blob, { contentType: up.type, upsert: false }));
  let old;
  try { old = unwrap(await sb.rpc('set_avatar', { p_path: path })); }
  catch (x) { await sb.storage.from('avatars').remove([path]); throw x; }
  if (old && old !== path) await sb.storage.from('avatars').remove([old]);
  avatars[me.id] = path;
}
async function clearMyAvatar() {
  const old = unwrap(await sb.rpc('set_avatar', { p_path: null }));
  if (old) await sb.storage.from('avatars').remove([old]);
  avatars[me.id] = null;
}

/* ---------- 화면 색 (다크 · 라이트 · 휴대폰 설정 따라가기) ---------- */
const THEME_KEY = 'matttam_theme', THEMES = ['dark', 'light', 'auto'];
const THEME_LABEL = { dark: '🌙 다크', light: '☀️ 라이트', auto: '🌓 자동' };
function getTheme() { try { const t = localStorage.getItem(THEME_KEY); return THEMES.includes(t) ? t : 'dark'; } catch (_) { return 'dark'; } }
function applyTheme(t) {
  document.documentElement.style.colorScheme = t === 'auto' ? '' : t;
  const dark = t === 'dark' || (t === 'auto' && window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', dark ? '#0b0d12' : '#f5f6f8');
  const b = $('#themeBtn'); if (b) { b.textContent = THEME_LABEL[t]; b.setAttribute('aria-label', `화면 색: ${THEME_LABEL[t].slice(3)} (눌러서 바꾸기)`); }
}
applyTheme(getTheme());
$('#themeBtn').addEventListener('click', () => {
  const t = THEMES[(THEMES.indexOf(getTheme()) + 1) % THEMES.length];
  try { localStorage.setItem(THEME_KEY, t); } catch (_) {}
  applyTheme(t); toast(`화면 색: ${THEME_LABEL[t].slice(3)}`);
});

/* ---------- 그리기 ---------- */
function render() { renderMsgBtn(); renderMine(); renderInbox(); renderGate(); renderFeed(); if (profOpen()) loadProfile(); }

/* ---------- 배지 (기준은 시험용, 친구들과 써 보고 조정) ---------- */
const TOTAL_TIERS = { '회': [1000, 10000, 100000], 'km': [100, 500, 1000], '분': [600, 3000, 6000], '초': [3600, 36000, 360000] };
const DAY_TIERS = [30, 100, 365], STREAK_TIERS = [7, 30, 100], SPREAD_TIERS = [10, 50, 100];
const SPREAD_NAMES = ['땀 씨앗', '땀 바람', '땀 태풍'];
function bigNum(n) {
  if (n >= 10000 && n % 10000 === 0) return (n / 10000) + '만';
  if (n >= 1000 && n % 1000 === 0) return (n / 1000) + '천';
  return n.toLocaleString('ko-KR');
}
function tierLabel(v, unit) {
  if (unit === '분') return (v / 60) + '시간';
  if (unit === '초') return (v / 3600) + '시간';
  if (unit === 'km') return v.toLocaleString('ko-KR') + 'km';
  if (unit === '일') return v + '일';
  if (unit === '명') return v + '명';
  return bigNum(v) + '회';
}
function badgeRows() {
  if (!badges) return [];
  const rows = [];
  for (const t of badges.totals || []) {
    const tiers = TOTAL_TIERS[t.unit]; if (!tiers) continue;
    rows.push({ grp: '누적', name: '누적 ' + t.name, val: num(t.total), unit: t.unit, tiers });
  }
  rows.push({ grp: '꾸준함', name: '운동한 날', val: badges.days || 0, unit: '일', tiers: DAY_TIERS });
  rows.push({ grp: '꾸준함', name: '연속 기록', val: badges.streak || 0, unit: '일', tiers: STREAK_TIERS, note: '휴식일 패스를 쓴 날도 이어져요' });
  rows.push({ grp: '전파', name: '물들인 사람', val: badges.spread || 0, unit: '명', tiers: SPREAD_TIERS, names: SPREAD_NAMES, note: '내 인증을 보고 같은 운동을 같은 양 이상 해낸 사람' });
  for (const r of rows) r.got = r.tiers.filter(x => r.val >= x).length;
  return rows;
}
function earnedList() {
  const out = [];
  for (const r of badgeRows()) for (let i = 0; i < r.got; i++) out.push(r.names ? r.names[i] : `${r.name} ${tierLabel(r.tiers[i], r.unit)}`);
  return out;
}
function fmtVal(v, unit) {
  if (unit === '분') return Math.round(v) + '분';
  if (unit === '초') return Math.round(v) + '초';
  if (unit === 'km') return (Math.round(v * 10) / 10) + 'km';
  if (unit === '일' || unit === '명') return v + unit;
  return Math.round(v).toLocaleString('ko-KR') + '회';
}
function renderBadges() {
  const rows = badgeRows();
  const n = earnedList().length;
  $('#badgeBtn').textContent = n ? `내 배지 ${n}개 보기` : '내 배지 보기';
  let grp = '', html = '';
  for (const r of rows) {
    if (r.grp !== grp) { grp = r.grp; html += `<div class="bgrp">${esc(grp)}</div>`; }
    const next = r.tiers[r.got], prev = r.got ? r.tiers[r.got - 1] : 0;
    const pct = next ? Math.max(0, Math.min(100, ((r.val - prev) / (next - prev)) * 100)) : 100;
    html += `<div class="brow ${r.got ? 'got' : ''}">
      <div class="btop"><b>${esc(r.name)}</b><span>${esc(fmtVal(r.val, r.unit))}</span></div>
      <div class="bar"><i style="width:${pct.toFixed(1)}%"></i></div>
      <div class="bnext">${next ? `다음 배지까지 ${esc(fmtVal(next - r.val, r.unit))}` : '모든 단계를 받았어요'}${r.note ? ' · ' + esc(r.note) : ''}</div>
      <div class="tiers">${r.tiers.map((x, i) => `<em class="${i < r.got ? 'on' : ''}">${esc(r.names ? r.names[i] : tierLabel(x, r.unit))}</em>`).join('')}</div>
    </div>`;
  }
  $('#blist').innerHTML = html || '<p class="hint">불러오는 중…</p>';
}
$('#badgeBtn').addEventListener('click', () => { renderBadges(); $('#bsheet').classList.add('open'); });
$('#bclose').addEventListener('click', () => $('#bsheet').classList.remove('open'));
$('#bsheet').addEventListener('click', e => { if (e.target.id === 'bsheet') $('#bsheet').classList.remove('open'); });

/* ---------- 연속 기록 ---------- */
const MILESTONES = [3, 7, 14, 30, 50, 100, 200, 365];
const doneToday = () => Object.keys(status.today || {}).length > 0 || !!status.rested;
function renderStreak() {
  const s = badges ? (badges.streak || 0) : 0;
  $('#streak').innerHTML = s
    ? (doneToday() ? `<span>연속 </span><b class="sn">${s}</b><span>일째</span>` : `<span>연속 </span><b class="sn">${s}</b><span>일</span><small>오늘 인증하면 ${s + 1}일째</small>`)
    : '<small>오늘 인증하면 연속 1일째 시작</small>';
}
function celebrate(n) {
  $('#cT').textContent = `${n}일 연속!`;
  $('#cmsg').textContent = n >= 7 ? `${n}일 동안 하루도 빠지지 않았어요. 이 땀이 주변으로 번지고 있어요.` : `${n}일째 이어지고 있어요. 일주일까지 가 봐요!`;
  $('#csheet').classList.add('open');
}
$('#cclose').addEventListener('click', () => $('#csheet').classList.remove('open'));

/* ---------- 내 캐릭터 ---------- */
const STAGES = Char.STAGES, stageOf = Char.stageOf;
const outfits = {}; // 사용자 id → 입은 아이템
let crewIds = [], crewIdOf = {}; // 크루원 닉네임 → id
let myRecent = [];  // 내 최근 인증 (체형 계산용)
const exList = ps => (ps || []).map(p => ({ exercise: p.exercise, name: EX[p.exercise]?.name }));
const charSvg = (uid, score, list) => Char.svg({ stage: stageOf(score), build: Char.buildOf(exList(list)), outfit: outfits[uid] });
function renderChar() {
  const el = $('#char');
  if (!cond) { el.innerHTML = ''; return; }
  const s = cond.score, i = stageOf(s), st = STAGES[i], next = STAGES[i + 1];
  const bd = Char.BUILDS[Char.buildOf(exList(myRecent))];
  let hint;
  if (cond.today) hint = '오늘 인증 완료! 컨디션이 올라갔어요.';
  else if (cond.rested) hint = '오늘은 휴식일 패스로 쉬어요. 점수는 그대로예요.';
  else if (cond.miss >= 1) hint = `오늘 인증하면 ${Math.min(100, s + 10)}점. 오늘도 쉬면 내일 −15점이에요.`;
  else hint = `오늘 인증하면 ${Math.min(100, s + 10)}점. 이틀 쉬면 −15점이에요.`;
  el.innerHTML = `<div class="bud chr">
    <div class="chimg">${charSvg(me.id, s, myRecent)}</div>
    <div class="chtxt">
      <h3>내 캐릭터 · ${i + 1}단계 ${esc(st.name)} <span>${s}점</span></h3>
      <p class="chline">${esc(st.line)}</p>
      <p class="chbuild">체형: <b>${esc(bd.name)}</b> · ${esc(bd.line)}</p>
      <div class="bar"><i style="width:${s}%"></i></div>
      <p>${next ? `${i + 2}단계 ${esc(next.name)}까지 ${(i + 1) * 10 - s}점` : '최고 단계예요!'} · ${esc(hint)}</p>
      <button type="button" class="no chwbtn" data-wardrobe="1">👕 꾸미기</button>
    </div>
  </div>`;
}

/* ---------- 캐릭터 꾸미기 ---------- */
const SLOT_NAME = { head: '머리', top: '옷', shoes: '신발', fx: '효과' };
let wDraft = null;
function unlockStats() {
  return {
    stage: cond ? stageOf(cond.score) : 0, streak: badges ? badges.streak || 0 : 0, points: status.points || 0,
    crowns: legend && legend.mine ? legend.mine.length : 0,
    km: (badges && badges.totals || []).filter(t => t.code === 'run' || t.code === 'bike').reduce((a, t) => a + num(t.total), 0)
  };
}
function renderWardrobe() {
  const st = unlockStats();
  $('#drPrev').innerHTML = Char.svg({ stage: st.stage, build: Char.buildOf(exList(myRecent)), outfit: wDraft });
  $('#drBody').innerHTML = Object.keys(Char.ITEMS).map(k => `<h3 class="drh">${SLOT_NAME[k]}</h3><div class="drrow">${Char.ITEMS[k].map(it => {
    const ok = it.ok(st);
    return `<button type="button" class="drit${wDraft[k] === it.id ? ' on' : ''}" data-wslot="${k}" data-wit="${it.id}"${ok ? '' : ' disabled'}><b>${ok ? '' : '🔒 '}${esc(it.name)}</b><small>${esc(it.need)}</small></button>`;
  }).join('')}</div>`).join('');
}
function openWardrobe() { wDraft = Char.cleanOutfit(outfits[me.id]); renderWardrobe(); $('#drsheet').classList.add('open'); }
$('#char').addEventListener('click', e => { if (e.target.closest('[data-wardrobe]')) openWardrobe(); });
$('#drBody').addEventListener('click', e => {
  const b = e.target.closest('[data-wit]'); if (!b || b.disabled) return;
  wDraft[b.dataset.wslot] = b.dataset.wit; renderWardrobe();
});
$('#drClose').addEventListener('click', () => $('#drsheet').classList.remove('open'));
$('#drSave').addEventListener('click', async () => {
  const b = $('#drSave'); b.disabled = true;
  try {
    outfits[me.id] = unwrap(await sb.rpc('set_outfit', { p: wDraft }));
    $('#drsheet').classList.remove('open'); renderChar(); if (profOpen()) renderProfile();
    toast('캐릭터를 꾸몄어요');
  } catch (x) { toast(/outfit locked/.test(x && x.message || '') ? '아직 열리지 않은 아이템이 있어요' : friendly(x), true); }
  b.disabled = false;
});

/* ---------- 땀 레전드 (90일 동안 가장 꾸준한 사람의 왕관) ---------- */
const CROWN_KEY = 'matttam_crowns';
function crownNews() {
  if (!legend || !me) return;
  const now = legend.mine || [];
  let before = null;
  try { before = JSON.parse(localStorage.getItem(CROWN_KEY + ':' + me.id) || 'null'); } catch (_) {}
  try { localStorage.setItem(CROWN_KEY + ':' + me.id, JSON.stringify(now)); } catch (_) {}
  if (!before) return;
  const lost = before.filter(x => !now.includes(x)), got = now.filter(x => !before.includes(x));
  if (lost.length) {
    const it = (legend.items || []).find(i => i.exercise === lost[0]);
    toast(`${exName(lost[0])} 왕관을 ${it ? it.nickname + '님에게 ' : ''}빼앗겼어요!${it ? ` ${it.need}일 더 하면 되찾아요` : ''}`, true);
  } else if (got.length) toast(`👑 ${exName(got[0])} 땀 레전드가 됐어요!`);
}
function renderLegend() {
  const el = $('#legend');
  if (!legend || legend.locked) { el.innerHTML = ''; return; }
  const it = (legend.items || []).slice(0, 5);
  if (!it.length) { el.innerHTML = `<div class="bud empty-start"><h3>땀 레전드 👑</h3><p>종목마다 최근 90일 동안 가장 꾸준히 운동한 사람이 왕관을 써요. 아직 왕관 주인이 없어요. 오늘 인증하면 첫 레전드가 될 수 있어요.</p><button class="go wide" data-click="openBtn">지금 인증하기</button></div>`; return; }
  el.innerHTML = `<div class="bud"><h3>땀 레전드 👑</h3><p class="hint">종목마다 최근 90일 동안 운동한 날이 가장 많은 사람이 왕관을 써요. 빠른 사람이 아니라 꾸준한 사람이 이겨요.</p>
    ${it.map(i => `<div class="lgr${i.me ? ' mine' : ''}"><span class="lgx">${esc(exName(i.exercise))}</span>
      <span class="lgw">${i.me ? '👑 내가 레전드' : `👑 ${esc(i.nickname)}`} <small>${i.days}일</small></span>
      <span class="lgn">${i.me ? '지키는 중' : i.my_days ? `나 ${i.my_days}일 · <b>${i.need}일 더</b>` : `<b>${i.need}일</b> 하면 왕관`}</span></div>`).join('')}</div>`;
}
/* ---------- 연속 내기 ---------- */
function renderBet() {
  const el = $('#bet'), b = bet; if (!b) { el.innerHTML = ''; return; }
  const pts = b.points ?? 0;
  if (!b.status || b.status !== 'active') {
    const res = b.status === 'won' ? `<p class="betok">🎉 7일 연속 성공! +${b.reward}P 받았어요</p>` : b.status === 'lost' ? '<p class="betno">하루가 비어서 지난 내기는 실패했어요. 다시 도전해요!</p>' : '';
    el.innerHTML = `<div class="bud"><h3>연속 내기</h3>${res}
      <p>오늘부터 7일 연속 하겠다고 땀 포인트를 걸어요. 성공하면 <b>건 포인트 2배 + 10P</b>, 하루라도 빠지면 건 포인트를 잃어요. (휴식일 패스 날도 인정)</p>
      <div class="rnp">${[0, 10, 30, 50].map(v => `<button class="chip" data-bet="${v}" ${v > pts ? 'disabled' : ''}>${v ? v + 'P 걸기' : '포인트 없이 약속'}</button>`).join('')}</div>
      <p class="hint">지금 내 땀 포인트 ${pts}P</p></div>`;
    return;
  }
  const done = (b.days || []).filter(d => d.done).length, todayDone = (b.days || []).some(d => d.day === b.today && d.done);
  el.innerHTML = `<div class="bud both"><h3>연속 내기 · ${done}/7일</h3>
    <div class="dots">${(b.days || []).map(d => `<i class="${d.done ? 'on' : d.day < b.today ? 'miss' : d.day === b.today ? 'now' : ''}" title="${esc(mdOf(d.day))}"></i>`).join('')}</div>
    <p>${esc(mdOf(b.end_day))}까지 매일 하면 <b>+${b.reward}P</b>${b.stake ? ` (건 포인트 ${b.stake}P)` : ''}</p>
    ${todayDone ? '<p class="hint">오늘 칸 채웠어요 ✓</p>' : '<p class="betno">오늘 아직 안 했어요. 오늘이 지나면 내기 실패예요!</p>'}</div>`;
}
$('#bet').addEventListener('click', async e => {
  const t = e.target.closest('[data-bet]'); if (!t || t.disabled) return;
  const v = +t.dataset.bet;
  if (!window.confirm(v ? `${v}P를 걸고 오늘부터 7일 연속 약속할까요? 하루라도 빠지면 ${v}P를 잃어요.` : '오늘부터 7일 연속 약속할까요? 성공하면 10P를 받아요.')) return;
  t.disabled = true;
  try { unwrap(await sb.rpc('bet_start', { p_stake: v })); toast('약속했어요! 7일 동안 매일 땀 흘려요'); await loadAll(); }
  catch (x) { toast(friendly(x), true); t.disabled = false; }
});
/* ---------- 1:1 대결 ---------- */
const DUEL_RULE = '수락한 날부터 3일, 그 종목 합계가 많은 사람이 이겨요. 진 사람은 이긴 사람이 정한 운동을 2일 동안 해야 하고, 못 하면 이긴 사람이 2일 동안 칭호를 붙일 수 있어요.';
function duelHtml(d) {
  const ex = d.exercise, them = esc(d.them);
  if (d.status === 'declined') return `<div class="bat"><p>${them}님이 1:1 대결을 거절했어요.</p></div>`;
  if (d.status === 'pending') {
    return d.incoming
      ? `<div class="bat hot"><b>🥊 ${them}님의 1:1 도전장</b><p>${esc(exName(ex))} 대결 · 수락하면 오늘부터 3일 합계로 겨뤄요.</p><p class="hint">${DUEL_RULE}</p>
          <div class="crow"><button class="go" data-dacc="${d.id}">수락</button><button class="no" data-ddec="${d.id}">거절</button></div></div>`
      : `<div class="bat"><b>🥊 ${them}님에게 ${esc(exName(ex))} 대결 신청</b><p>수락을 기다리는 중이에요. (2일 안에 수락이 없으면 취소돼요)</p><button class="link" data-dcan="${d.id}">도전 취소</button></div>`;
  }
  const ua = num(d.my_total), ta = num(d.their_total), max = Math.max(ua, ta, 1);
  const board = `<div class="vs"><div><span>나</span><i style="width:${Math.round(ua / max * 100)}%"></i><b>${avgOf(ua, ex)}</b></div>
      <div class="them"><span>${them}</span><i style="width:${Math.round(ta / max * 100)}%"></i><b>${avgOf(ta, ex)}</b></div></div>`;
  if (d.status === 'active') {
    const left = Math.round((Date.parse(d.end_day) - Date.parse(d.today)) / 86400000);
    return `<div class="bat hot"><b>🥊 ${them}님과 ${esc(exName(ex))} 대결 · ${left ? `${left}일 남음` : '오늘 마지막 날'}</b><p class="hint">${esc(mdOf(d.end_day))}까지 · 3일 합계</p>${board}
      <div class="crow"><button class="go wide" data-dup="${esc(ex)}">${esc(exName(ex))} 인증해서 앞서기</button></div></div>`;
  }
  const head = d.result === 'win' ? `🏆 ${them}님을 이겼어요!` : d.result === 'lose' ? `${them}님에게 졌어요` : `${them}님과 무승부!`;
  let body = '';
  if (d.status === 'closed') {
    body = d.result === 'draw' ? '<p>벌칙 없이 끝났어요.</p>'
      : d.titled ? (d.result === 'win' ? `<p>${them}님에게 2일 동안 칭호를 붙였어요.</p>` : '<p>벌칙을 못 해서 2일 동안 칭호가 붙었어요. 다음엔 꼭 이겨요!</p>')
      : d.pen_met ? `<p>${d.result === 'win' ? them + '님이' : '내가'} 벌칙을 끝까지 해냈어요. 대결 끝!</p>` : '<p>대결이 끝났어요.</p>';
    return `<div class="bat"><b>${head}</b>${board}${body}</div>`;
  }
  if (!d.pen_ex) {
    body = d.result === 'win'
      ? `<p>${esc(mdOf(d.pen_deadline))}까지 ${them}님이 2일 동안 할 벌칙 운동을 정해 주세요.</p>
         <div class="crow"><select id="dpEx${d.id}" aria-label="벌칙 종목">${exOptions(ex)}</select><input id="dpAmt${d.id}" type="number" inputmode="decimal" min="1" placeholder="하루 양" aria-label="벌칙 하루 양"><button class="go" data-dpen="${d.id}">정하기</button></div>
         <p class="hint">하루 최대 회 200 · km 10 · 분 60 · 초 600</p>`
      : `<p>${them}님이 벌칙 운동을 정하고 있어요. (${esc(mdOf(d.pen_deadline))}까지 안 정하면 벌칙 없음)</p>`;
  } else if (d.pen_met === false) {
    const presets = [`${me.nickname}의 제자`, '운동 쉬는 중', `${me.nickname} 팬클럽`].filter(x => x.length <= 12);
    body = d.result === 'win'
      ? `<p>${them}님이 벌칙을 못 했어요! ${esc(mdOf(d.title_deadline))}까지 ${them}님 이름 옆에 2일 동안 칭호를 붙일 수 있어요.</p>
         <div class="rnp">${presets.map(x => `<button class="chip" data-dtp="${d.id}" data-v="${esc(x)}">${esc(x)}</button>`).join('')}</div>
         <div class="crow"><input id="dtName${d.id}" type="text" maxlength="12" placeholder="칭호 (12자, 욕설 금지)" aria-label="칭호"><button class="go" data-dtt="${d.id}">붙이기</button></div>`
      : `<p>벌칙을 끝까지 못 했어요. ${them}님이 ${esc(mdOf(d.title_deadline))}까지 내 이름 옆에 2일 동안 칭호를 붙일 수 있어요.</p>`;
  } else {
    const pen = `${esc(exName(d.pen_ex))} 하루 ${esc(fmt(d.pen_amount, d.pen_ex))}`;
    const inPen = d.today >= d.pen_start && d.today <= d.pen_end;
    const prog = inPen ? `<p>오늘 ${d.pen_done_today ? '완료 ✓' : '아직'}${d.pen_done_first != null ? ` · 첫날 ${d.pen_done_first ? '완료 ✓' : '못 함'}` : ''}</p>` : `<p class="hint">${esc(mdOf(d.pen_start))}부터 시작해요.</p>`;
    body = d.result === 'lose'
      ? `<p>벌칙: ${esc(mdOf(d.pen_start))}~${esc(mdOf(d.pen_end))} 매일 <b>${pen}</b></p>${prog}${inPen && !d.pen_done_today ? `<div class="crow"><button class="go wide" data-dpenup="${d.id}">벌칙 인증하기</button></div>` : ''}`
      : `<p>${them}님 벌칙: ${esc(mdOf(d.pen_start))}~${esc(mdOf(d.pen_end))} 매일 ${pen}</p>${prog}`;
  }
  return `<div class="bat hot"><b>${head}</b>${board}${body}</div>`;
}
function renderDuels() {
  const el = $('#duels');
  el.innerHTML = duels.length ? `<div class="bud"><h3>1:1 대결</h3>${duels.map(duelHtml).join('')}</div>`
    : `<div class="bud empty-start"><h3>1:1 대결</h3><p>친구와 같은 운동으로 며칠간 겨뤄요. 진 사람은 정해진 벌칙을 받아요.</p><button class="go wide" data-startduel="1">도전할 친구 찾기</button></div>`;
}
$('#duels').addEventListener('click', async e => {
  const t = e.target.closest('button'); if (!t) return;
  if (t.dataset.startduel) { openProfile(me.id); prof.list = 'following'; loadProfile(); toast('팔로잉에서 친구를 고르고 "1:1 대결"을 눌러요'); return; }
  const find = id => duels.find(x => String(x.id) === String(id));
  try {
    if (t.dataset.dacc || t.dataset.ddec) {
      const acc = !!t.dataset.dacc;
      if (acc && !window.confirm('1:1 대결을 수락할까요? 오늘부터 3일 동안 겨뤄요.')) return;
      t.disabled = true; unwrap(await sb.rpc('duel_respond', { p_id: +(t.dataset.dacc || t.dataset.ddec), p_accept: acc }));
      toast(acc ? '대결 시작! 3일 동안 힘내요' : '도전을 거절했어요');
    } else if (t.dataset.dcan) {
      t.disabled = true; unwrap(await sb.rpc('duel_cancel', { p_id: +t.dataset.dcan })); toast('도전을 취소했어요');
    } else if (t.dataset.dup) {
      openSheet(t.dataset.dup, null, '1:1 대결 합계에 들어가요. 오늘도 앞서 나가 보세요!'); return;
    } else if (t.dataset.dpenup) {
      const d = find(t.dataset.dpenup);
      openSheet(d.pen_ex, d.pen_amount, `벌칙 운동이에요. 오늘 하루 ${exName(d.pen_ex)} ${fmt(d.pen_amount, d.pen_ex)} 이상 (나눠 올려도 합쳐져요)`); return;
    } else if (t.dataset.dpen) {
      const id = t.dataset.dpen, ex = $(`#dpEx${id}`).value, a = Number($(`#dpAmt${id}`).value);
      if (!(a > 0)) { toast('벌칙 하루 양을 넣어 주세요', true); return; }
      if (!window.confirm(`상대가 2일 동안 매일 ${exName(ex)} ${fmt(a, ex)}를 해야 해요. 정할까요?`)) return;
      t.disabled = true; unwrap(await sb.rpc('duel_penalty', { p_id: +id, p_exercise: ex, p_amount: a }));
      toast('벌칙을 정했어요. 내일부터 2일이에요');
    } else if (t.dataset.dtp) {
      $(`#dtName${t.dataset.dtp}`).value = t.dataset.v; return;
    } else if (t.dataset.dtt) {
      const id = t.dataset.dtt, n = $(`#dtName${id}`).value.trim().replace(/\s+/g, ' ');
      if (!/^[0-9A-Za-z가-힣 ]{1,12}$/.test(n)) { toast('칭호는 12자 이내 한글·영문·숫자로 써 주세요', true); return; }
      if (!window.confirm(`2일 동안 "${n}" 칭호를 붙일까요? 한 번만 할 수 있어요.`)) return;
      t.disabled = true; unwrap(await sb.rpc('duel_title', { p_id: +id, p_title: n }));
      toast('칭호를 붙였어요. 2일 뒤 사라져요');
    } else return;
    await loadAll();
  } catch (x) { toast(friendly(x), true); t.disabled = false; }
});
/* ---------- 땀 크루 ---------- */
const crewLink = c => `${SITE}?crew=${encodeURIComponent(c)}`;
/* ---------- 크루 대결 ---------- */
const mdOf = s => { const [, m, d] = String(s).split('-'); return `${+m}/${+d}`; };
const avgOf = (a, ex) => { const e = EX[ex], n = num(a); return (Math.round(n * 10) / 10) + (e ? e.unit : ''); };
const BATTLE_RULE = '3일 동안 1인당 평균으로 겨뤄요. 진 크루는 이긴 크루가 정한 운동을 2일 동안 해야 하고, 멤버 절반 이상이 못 하면 크루 이름이 2일 동안 바뀌어요.';
function exOptions(sel) { return EX_ORDER.map(k => `<option value="${esc(k)}"${k === sel ? ' selected' : ''}>${esc(exName(k))}</option>`).join(''); }
function challengeForm(title) {
  return `<div class="bat"><b>${title}</b><p class="hint">${BATTLE_RULE}</p>
    <div class="crow"><input id="batCode" type="text" maxlength="6" placeholder="상대 크루 초대 코드" aria-label="상대 크루 초대 코드" autocapitalize="characters"><select id="batEx" aria-label="대결 종목">${exOptions('push')}</select></div>
    <div class="crow"><button class="go wide" id="batGo">도전하기</button></div></div>`;
}
function battleHtml() {
  const b = battle;
  if (!b) return challengeForm('다른 크루와 대결');
  const ex = b.exercise, them = esc(b.them.name), us = esc(b.us.name);
  if (b.status === 'declined') return `<div class="bat"><p>${them} 크루가 도전을 거절했어요.</p></div>` + challengeForm('다른 크루에 도전');
  if (b.status === 'pending') {
    return b.incoming
      ? `<div class="bat hot"><b>⚔️ ${them} 크루의 도전장</b><p>${esc(exName(ex))} 대결 · 수락하면 오늘부터 3일, 1인당 평균으로 겨뤄요.</p><p class="hint">${BATTLE_RULE}</p>
          <div class="crow"><button class="go" data-bacc="${b.id}">수락</button><button class="no" data-bdec="${b.id}">거절</button></div></div>`
      : `<div class="bat"><b>⚔️ ${them} 크루에 ${esc(exName(ex))} 대결 신청</b><p>상대 크루가 수락하기를 기다리는 중이에요. (2일 안에 수락이 없으면 취소돼요)</p>
          <button class="link" data-bcan="${b.id}">도전 취소</button></div>`;
  }
  const ua = num(b.us.avg), ta = num(b.them.avg), max = Math.max(ua, ta, 1);
  const board = `<div class="vs"><div><span>${us} (${b.us.n}명)</span><i style="width:${Math.round(ua / max * 100)}%"></i><b>${avgOf(ua, ex)}</b></div>
      <div class="them"><span>${them} (${b.them.n}명)</span><i style="width:${Math.round(ta / max * 100)}%"></i><b>${avgOf(ta, ex)}</b></div></div>`;
  if (b.status === 'active') {
    const left = Math.round((Date.parse(b.end_day) - Date.parse(b.today)) / 86400000);
    return `<div class="bat hot"><b>⚔️ ${esc(exName(ex))} 대결 중 · ${left ? `${left}일 남음` : '오늘 마지막 날'}</b><p class="hint">${esc(mdOf(b.end_day))}까지 · 1인당 평균</p>${board}
      <div class="crow"><button class="go wide" data-bup="${esc(ex)}">${esc(exName(ex))} 인증해서 점수 올리기</button></div></div>`;
  }
  const head = b.result === 'win' ? `🏆 ${them} 크루를 이겼어요!` : b.result === 'lose' ? `${them} 크루에게 졌어요` : `${them} 크루와 무승부!`;
  let body = '';
  if (b.status === 'closed') {
    body = b.result === 'draw' ? '<p>벌칙 없이 끝났어요. 다시 붙어 볼까요?</p>'
      : b.renamed ? (b.result === 'win' ? '<p>벌칙을 못 해서 상대 크루 이름을 바꿨어요. 2일 뒤 원래대로 돌아가요.</p>' : '<p>벌칙을 못 해서 이름이 2일 동안 바뀌었어요. 다음엔 꼭 이겨요!</p>')
      : b.pen_met ? `<p>${b.result === 'win' ? '상대 크루가' : '우리 크루가'} 벌칙을 끝까지 해냈어요. 대결 끝!</p>`
      : '<p>대결이 끝났어요.</p>';
    return `<div class="bat"><b>${head}</b>${board}${body}</div>` + challengeForm('다음 대결');
  }
  // settle
  if (!b.pen_ex) {
    body = b.result === 'win'
      ? `<p>${esc(mdOf(b.pen_deadline))}까지 상대 크루가 2일 동안 할 벌칙 운동을 정해 주세요.</p>
         <div class="crow"><select id="penEx" aria-label="벌칙 종목">${exOptions(ex)}</select><input id="penAmt" type="number" inputmode="decimal" min="1" placeholder="하루 양" aria-label="벌칙 하루 양"><button class="go" data-bpen="${b.id}">정하기</button></div>
         <p class="hint">하루 최대 회 200 · km 10 · 분 60 · 초 600</p>`
      : `<p>상대 크루가 벌칙 운동을 정하고 있어요. (${esc(mdOf(b.pen_deadline))}까지 안 정하면 벌칙 없음)</p>`;
  } else if (b.pen_met === false) {
    body = b.result === 'win'
      ? `<p>${them} 크루가 벌칙을 못 했어요! ${esc(mdOf(b.rename_deadline))}까지 상대 크루 이름을 2일 동안 바꿀 수 있어요. (원래 이름도 함께 보여요)</p>
         <div class="rnp">${[`루저 크루`, `${b.us.name}의 B팀`, `${b.us.name} 꿈나무`].filter(x => x.length <= 20).map(x => `<button class="chip" data-rnp="${esc(x)}">${esc(x)}</button>`).join('')}</div>
         <div class="crow"><input id="rnName" type="text" maxlength="20" placeholder="바꿀 이름 (욕설 금지)" aria-label="바꿀 이름"><button class="go" data-brn="${b.id}">바꾸기</button></div>`
      : `<p>벌칙을 끝까지 못 했어요. 상대 크루가 ${esc(mdOf(b.rename_deadline))}까지 우리 크루 이름을 2일 동안 바꿀 수 있어요.</p>`;
  } else {
    const pen = `${esc(exName(b.pen_ex))} 하루 ${esc(fmt(b.pen_amount, b.pen_ex))}`;
    const inPen = b.today >= b.pen_start && b.today <= b.pen_end;
    const prog = inPen ? `<p>오늘 ${b.pen_done_today ?? 0}명 완료 · 이틀 모두 ${b.pen_need}명 이상 해야 해요${b.pen_done_first != null ? ` (첫날 ${b.pen_done_first}명 완료)` : ''}</p>` : `<p class="hint">${esc(mdOf(b.pen_start))}부터 시작해요.</p>`;
    body = b.result === 'lose'
      ? `<p>벌칙: ${esc(mdOf(b.pen_start))}~${esc(mdOf(b.pen_end))} 매일 <b>${pen}</b></p>${prog}
         ${inPen ? `<div class="crow"><button class="go wide" data-bpenup="1">벌칙 인증하기</button></div>` : ''}`
      : `<p>${them} 크루 벌칙: ${esc(mdOf(b.pen_start))}~${esc(mdOf(b.pen_end))} 매일 ${pen}</p>${prog}`;
  }
  return `<div class="bat hot"><b>${head}</b>${board}${body}</div>`;
}
function renderCrew() {
  const el = $('#crew');
  if (crew === undefined) { el.innerHTML = ''; return; }
  if (!crew) {
    el.innerHTML = `<div class="bud">
      <h3>땀 크루</h3>
      <p>친구들과 한 팀이 돼요. 크루에서 한 명이라도 인증한 날은 "크루 연속"이 이어지고, 오늘 누가 했는지 한눈에 보여요.</p>
      <div class="crow"><input id="crewName" type="text" maxlength="20" placeholder="크루 이름 (예: 아침 땀)" aria-label="크루 이름"><button class="go" id="crewMake">만들기</button></div>
      <div class="crow"><input id="crewCode" type="text" maxlength="6" placeholder="초대 코드 6자리" aria-label="초대 코드" autocapitalize="characters"><button class="no" id="crewJoin">들어가기</button></div>
    </div>`;
    return;
  }
  const ms = crew.members || [], done = ms.filter(m => m.today).length;
  el.innerHTML = `<div class="bud ${done ? 'both' : ''}">
    <h3>땀 크루 · ${esc(crew.name)}</h3>
    ${crew.alias_until ? `<p class="alias">벌칙으로 바뀐 이름이에요 · 원래 이름 ${esc(crew.real_name)} · ${esc(mdOf(crew.alias_until))}까지</p>` : ''}
    <div class="bs">크루 연속 ${crew.streak}일</div>
    <p>오늘 ${done}/${ms.length}명 인증${done ? '' : ' · 오늘 첫 번째로 크루를 이어 보세요'}</p>
    <div class="cmem">${ms.map(m => { const id = crewIdOf[m.nickname]; return `<button class="cm${m.today ? ' ok' : ''}" ${id ? `data-profile="${id}"` : ''} aria-label="${esc(m.nickname)} 피드 보기">${id ? avHtml(id, m.nickname) : `<div class="av" style="background:${color(m.nickname)}">${esc([...m.nickname][0])}</div>`}<b>${esc(m.nickname)}${m.me ? '(나)' : ''}</b><small>${m.today ? '완료' : '아직'}</small></button>`; }).join('')}</div>
    ${battleHtml()}
    <div class="row2"><button class="go" id="crewShare">친구 초대 링크 보내기</button></div>
    <p class="ccode">초대 코드 <b>${esc(crew.code)}</b> · 다른 크루와 대결할 때도 이 코드를 알려 주세요</p>
    <button class="link end" id="crewLeave">크루 나가기</button>
  </div>`;
}
async function joinCrew(code) {
  const name = unwrap(await sb.rpc('crew_join', { p_code: code }));
  toast(`${name} 크루에 들어왔어요!`);
}
$('#crew').addEventListener('click', async e => {
  const t = e.target.closest('button'); if (!t) return;
  if (t.dataset.profile) { openProfile(t.dataset.profile); return; }
  try {
    if (t.id === 'crewMake') {
      const n = $('#crewName').value.trim().replace(/\s+/g, ' ');
      if (!/^[0-9A-Za-z가-힣 ]{1,20}$/.test(n)) { toast('크루 이름은 20자 이내 한글·영문·숫자로 써 주세요', true); return; }
      t.disabled = true; unwrap(await sb.rpc('crew_create', { p_name: n })); toast('크루를 만들었어요! 초대 링크를 친구들에게 보내 보세요');
    } else if (t.id === 'crewJoin') {
      const c = $('#crewCode').value.trim();
      if (!/^[0-9A-Za-z]{6}$/.test(c)) { toast('초대 코드 6자리를 넣어 주세요', true); return; }
      t.disabled = true; await joinCrew(c);
    } else if (t.id === 'crewShare') {
      const text = `${crew.name} 크루에 들어와! 맞땀에서 같이 운동 인증하자 💪 ${crewLink(crew.code)}`;
      if (navigator.share) { try { await navigator.share({ text }); return; } catch (_) { /* 아래로 */ } }
      try { await navigator.clipboard.writeText(text); toast('초대 링크를 복사했어요. 카톡에 붙여 넣으세요'); }
      catch (_) { toast(`초대 코드: ${crew.code}`); }
      return;
    } else if (t.id === 'batGo') {
      const c = $('#batCode').value.trim();
      if (!/^[0-9A-Za-z]{6}$/.test(c)) { toast('상대 크루 초대 코드 6자리를 넣어 주세요', true); return; }
      t.disabled = true; unwrap(await sb.rpc('crew_battle_challenge', { p_code: c, p_exercise: $('#batEx').value }));
      toast('도전장을 보냈어요! 상대 크루가 수락하면 시작돼요');
    } else if (t.dataset.bacc || t.dataset.bdec) {
      const acc = !!t.dataset.bacc;
      if (acc && !window.confirm('대결을 수락할까요? 오늘부터 3일 동안 겨뤄요.')) return;
      t.disabled = true; unwrap(await sb.rpc('crew_battle_respond', { p_id: +(t.dataset.bacc || t.dataset.bdec), p_accept: acc }));
      toast(acc ? '대결 시작! 3일 동안 힘내요' : '도전을 거절했어요');
    } else if (t.dataset.bcan) {
      t.disabled = true; unwrap(await sb.rpc('crew_battle_cancel', { p_id: +t.dataset.bcan })); toast('도전을 취소했어요');
    } else if (t.dataset.bup) {
      openSheet(t.dataset.bup, null, '크루 대결 점수에 들어가요. 우리 크루 평균을 올려 보세요!'); return;
    } else if (t.dataset.bpenup) {
      openSheet(battle.pen_ex, battle.pen_amount, `벌칙 운동이에요. 오늘 하루 ${exName(battle.pen_ex)} ${fmt(battle.pen_amount, battle.pen_ex)} 이상 (나눠 올려도 합쳐져요)`); return;
    } else if (t.dataset.bpen) {
      const a = Number($('#penAmt').value);
      if (!(a > 0)) { toast('벌칙 하루 양을 넣어 주세요', true); return; }
      if (!window.confirm(`상대 크루가 2일 동안 매일 ${exName($('#penEx').value)} ${fmt(a, $('#penEx').value)}를 해야 해요. 정할까요?`)) return;
      t.disabled = true; unwrap(await sb.rpc('crew_battle_penalty', { p_id: +t.dataset.bpen, p_exercise: $('#penEx').value, p_amount: a }));
      toast('벌칙을 정했어요. 내일부터 2일이에요');
    } else if (t.dataset.rnp) {
      $('#rnName').value = t.dataset.rnp; return;
    } else if (t.dataset.brn) {
      const n = $('#rnName').value.trim().replace(/\s+/g, ' ');
      if (!/^[0-9A-Za-z가-힣 ]{1,20}$/.test(n)) { toast('이름은 20자 이내 한글·영문·숫자로 써 주세요', true); return; }
      if (!window.confirm(`상대 크루 이름을 2일 동안 "${n}"(으)로 바꿀까요? 한 번만 할 수 있어요.`)) return;
      t.disabled = true; unwrap(await sb.rpc('crew_battle_rename', { p_id: +t.dataset.brn, p_name: n }));
      toast('이름을 바꿨어요. 2일 뒤 원래대로 돌아가요');
    } else if (t.id === 'crewLeave') {
      if (!window.confirm('크루에서 나갈까요?')) return;
      unwrap(await sb.rpc('crew_leave')); toast('크루에서 나왔어요');
    } else return;
    await loadAll();
  } catch (x) { toast(friendly(x), true); t.disabled = false; }
});
function pendingCrewCode() {
  let c = null;
  try { c = new URLSearchParams(location.search).get('crew'); } catch (_) { /* 무시 */ }
  if (c) { try { localStorage.setItem('matttam_crew', c); } catch (_) { /* 무시 */ } }
  else { try { c = localStorage.getItem('matttam_crew'); } catch (_) { /* 무시 */ } }
  return c && /^[0-9A-Za-z]{6}$/.test(c) ? c : null;
}
function clearCrewCode() {
  try { localStorage.removeItem('matttam_crew'); } catch (_) { /* 무시 */ }
  try { if (location.search.includes('crew=')) history.replaceState(null, '', location.pathname); } catch (_) { /* 무시 */ }
}
async function handleCrewInvite() {
  const c = pendingCrewCode(); if (!c) return;
  if (crew && crew.code === c.toUpperCase()) { clearCrewCode(); return; }
  if (crew) { toast('이미 다른 크루에 들어가 있어요. 먼저 나와야 초대받은 크루에 들어갈 수 있어요', true); clearCrewCode(); return; }
  clearCrewCode();
  if (!window.confirm('초대받은 크루에 들어갈까요?')) return;
  try { await joinCrew(c); await loadAll(); } catch (x) { toast(friendly(x), true); }
}
pendingCrewCode();

/* ---------- 땀 짝꿍 ---------- */
function renderBuddy() {
  const el = $('#buddy');
  if (!buddy) { el.innerHTML = ''; return; }
  const a = buddy.active;
  if (a) {
    const both = a.me_today && a.them_today;
    const msg = both ? '오늘 둘 다 했어요! 함께 연속이 이어져요.'
      : a.them_today ? `${a.nickname}님은 오늘 했어요. 이제 나만 하면 돼요.`
      : a.me_today ? `나는 했어요. ${a.nickname}님을 기다리는 중이에요.`
      : '오늘은 둘 다 아직이에요.';
    el.innerHTML = `<div class="bud ${both ? 'both' : ''}">
      <h3>땀 짝꿍 · ${esc(a.nickname)}</h3>
      <div class="bs">함께 연속 ${a.streak}일</div>
      <p>${esc(msg)}</p>
      <div class="duo"><span class="${a.me_today ? 'ok' : ''}">나 ${a.me_today ? '완료' : '아직'}</span><span class="${a.them_today ? 'ok' : ''}">${esc(a.nickname)} ${a.them_today ? '완료' : '아직'}</span></div>
      <button class="link end" data-bend="${a.id}">짝꿍 그만하기</button>
    </div>`;
    return;
  }
  const inc = buddy.incoming || [], out = buddy.outgoing || [];
  el.innerHTML = `<div class="bud">
    <h3>땀 짝꿍</h3>
    <p>친구 한 명과 짝을 맺으면, 둘 다 인증한 날만 "함께 연속"이 쌓여요.</p>
    ${inc.map(x => `<div class="yreq"><span><b>${esc(x.nickname)}</b>님이 짝꿍 신청</span><span><button class="go" data-bacc="${x.id}">수락</button> <button class="no" data-brem="${x.id}">거절</button></span></div>`).join('')}
    ${out.map(x => `<div class="yreq"><span>${esc(x.nickname)}님에게 신청함</span><button class="no" data-brem="${x.id}">취소</button></div>`).join('')}
    <div class="row2"><button class="go" id="bopen">짝꿍 맺기</button></div>
  </div>`;
}
$('#buddy').addEventListener('click', async e => {
  const t = e.target.closest('button'); if (!t) return;
  try {
    if (t.id === 'bopen') { $('#ysearch').value = ''; $('#ylist').innerHTML = ''; $('#yerr').textContent = ''; $('#ysheet').classList.add('open'); return; }
    if (t.dataset.bacc) { t.disabled = true; unwrap(await sb.rpc('buddy_accept', { p_id: +t.dataset.bacc })); toast('땀 짝꿍이 됐어요! 오늘부터 함께 연속을 쌓아요'); }
    else if (t.dataset.brem) { t.disabled = true; unwrap(await sb.rpc('buddy_remove', { p_id: +t.dataset.brem })); }
    else if (t.dataset.bend) {
      if (!window.confirm('짝꿍을 그만할까요? 함께 연속 기록도 사라져요.')) return;
      unwrap(await sb.rpc('buddy_remove', { p_id: +t.dataset.bend })); toast('짝꿍을 그만했어요');
    }
    await loadAll();
  } catch (x) { toast(friendly(x), true); await loadAll(); }
});
const closeY = () => $('#ysheet').classList.remove('open');
$('#yclose').addEventListener('click', closeY);
$('#ysheet').addEventListener('click', e => { if (e.target.id === 'ysheet') closeY(); });
let yTimer;
$('#ysearch').addEventListener('input', () => {
  clearTimeout(yTimer);
  const q = $('#ysearch').value.trim();
  yTimer = setTimeout(async () => {
    if (!q) { $('#ylist').innerHTML = ''; return; }
    try {
      const like = q.replace(/[\\%_]/g, m => '\\' + m) + '%';
      const rows = unwrap(await sb.from('profiles').select('id,nickname').ilike('nickname', like).neq('id', me.id).limit(8)) || [];
      $('#ylist').innerHTML = rows.map(r => `<div class="yreq"><span>${esc(r.nickname)}</span><button class="go" data-req="${esc(r.nickname)}">신청</button></div>`).join('') || '<small class="msg">그 닉네임으로 시작하는 친구가 없어요.</small>';
    } catch (x) { $('#yerr').textContent = friendly(x); }
  }, 300);
});
$('#ylist').addEventListener('click', async e => {
  const b = e.target.closest('[data-req]'); if (!b) return;
  b.disabled = true; $('#yerr').textContent = '';
  try { unwrap(await sb.rpc('buddy_request', { p_nick: b.dataset.req })); toast(`${b.dataset.req}님에게 짝꿍 신청을 보냈어요`); closeY(); await loadAll(); }
  catch (x) { $('#yerr').textContent = friendly(x); b.disabled = false; }
});

function renderMine() {
  renderBadges();
  renderStreak();
  renderChar();
  renderCrew(); renderDuels(); renderLegend(); renderBet();
  renderBuddy();
  $('#pts').textContent = (bet && bet.points != null ? bet.points : status.points || 0) + 'P';
  const t = status.today || {}, ks = Object.keys(t);
  $('#mine').innerHTML = ks.length
    ? ks.map(k => `<span class="chip">${esc(exName(k))} <b>${esc(fmt(t[k], k))}</b></span>`).join('')
    : '<span class="empty">아직 오늘 인증이 없어요. 인증한 만큼 다른 사람 글에 반응할 수 있어요.</span>';
  // 지금까지 누적 (종목별 총합)
  const tt = (badges && badges.totals || []).filter(x => num(x.total) > 0);
  $('#totals').innerHTML = tt.length
    ? `<p class="totl">지금까지 누적</p><div class="totg">${tt.map(x => `<div class="tot"><b>${esc(fmtVal(num(x.total), x.unit))}</b><span>${esc(x.name)}</span></div>`).join('')}</div>`
    : '';
}

function renderInbox() {
  $('#inbox').innerHTML = inbox.map(v => {
    const over = !v.completed_at && new Date(v.deadline) < new Date();
    const what = `${exName(v.exercise)} ${fmt(v.amount, v.exercise)}`;
    return `<div class="inv ${v.completed_at ? 'done' : ''} ${over ? 'over' : ''}">
      <p><b>${esc(v.from_nickname)}</b>님이 "${esc(what)} 같이하자"고 초대했어요</p>
      <small>${v.completed_at ? '<span class="left">함께 완료! 둘 다 +10P</span>' : over ? '초대 시간이 끝났어요' : `24시간 안에 인증하면 둘 다 +10P · <span class="left">${esc(left(v.deadline))}</span>`}</small>
      ${!v.completed_at && !over ? `<button class="go" data-accept="${v.id}">같이하고 인증하기</button>` : ''}</div>`;
  }).join('');
}

function renderGate() {
  const g = !status.entered;
  $('#wrap').classList.toggle('gated', g);
  // 오늘 입장 전에는 인증 안내가 맨 위에 오고, 나머지는 모두 잠김 (받은 초대는 입장 수단이라 열어 둠)
  const wasLocked = $('#main').classList.contains('locked');
  $('#main').classList.toggle('locked', g);
  for (const el of document.querySelectorAll('#main .lockable')) { el.inert = g; el.setAttribute('aria-hidden', g ? 'true' : 'false'); }
  if (g && !wasLocked) window.scrollTo({ top: 0 });
  $('#ghost').innerHTML = '';
  const n = status.passes_left ?? 0;
  $('#gRest').textContent = n ? `오늘은 휴식일 패스 쓰기 (이번 주 ${n}장 남음)` : '이번 주 휴식일 패스를 다 썼어요';
  $('#gRest').disabled = !n;
  const onlyRest = status.rested && !Object.keys(status.today || {}).some(k => num(status.today[k]) >= (EX[k] ? entryOf(k) : Infinity));
  $('#restNote').innerHTML = onlyRest ? '<div class="rest">휴식일 패스로 들어왔어요. 오늘은 둘러보고 푹 쉬어요. 반응하려면 그 운동을 인증해야 해요.</div>' : '';
  $('#feedInfo').textContent = g ? '' : `최근 인증 ${posts.length}개`;
}

function media(p, ok = true) {
  const u = urls[p.media_path]?.url;
  if (!u) return '<span>불러오는 중…</span>';
  return p.media_type === 'video'
    ? `<video src="${esc(u)}#t=0.1" muted playsinline preload="metadata"></video>${ok ? `<button type="button" class="vtap" data-vfull="${p.id}" aria-label="${esc(p.nickname)}의 인증 영상 전체 화면으로 보기"><i aria-hidden="true">▶</i></button>` : ''}`
    : `<img src="${esc(u)}" alt="${esc(p.nickname)}의 인증 사진" loading="lazy">`;
}

function renderFeed() {
  const fset = new Set(following.map(f => f.id));
  if (!status.entered) { $('#feed').innerHTML = ''; return; }
  const top = cheerHtml();
  const tabs = following.length ? `<div class="ftabs" role="tablist"><button role="tab" data-ftab="all" class="${feedTab === 'all' ? 'on' : ''}" aria-selected="${feedTab === 'all'}">전체</button><button role="tab" data-ftab="following" class="${feedTab === 'following' ? 'on' : ''}" aria-selected="${feedTab === 'following'}">팔로잉 ${following.length}</button></div>` : '';
  if ($('#main').dataset.view === 'crew') {
    const cl = posts.filter(p => crewIds.includes(p.user_id));
    $('#feed').innerHTML = `<h3 class="cfh">크루 피드</h3>` + (!crew ? '<div class="none">크루에 들어가면 크루원들의 인증이 여기 모여요.</div>'
      : cl.length ? cl.map(postHtml).join('') : '<div class="none">아직 크루원의 최근 인증이 없어요. 오늘 첫 번째로 올려 보세요.</div>');
    return;
  }
  const list = feedTab === 'following' && following.length ? posts.filter(p => fset.has(p.user_id)) : posts;
  if (!list.length) { $('#feed').innerHTML = top + tabs + (feedTab === 'following' && following.length ? '<div class="none">팔로잉한 사람의 최근 인증이 아직 없어요.</div>' : '<div class="none">아직 오늘 올라온 인증이 없어요. 첫 번째로 땀을 퍼뜨려 보세요.</div>'); return; }
  $('#feed').innerHTML = top + tabs + list.map(postHtml).join('');
}
/* ---------- 축하 카드 (오늘·어제 연속 기록 달성) ---------- */
const CHEER_KEY = 'matttam_cheer_seen';
function cheerSeen() { try { return new Set(JSON.parse(localStorage.getItem(CHEER_KEY) || '[]')); } catch (_) { return new Set(); } }
function cheerHide(k) {
  const s = cheerSeen(); s.add(k);
  try { localStorage.setItem(CHEER_KEY, JSON.stringify([...s].slice(-200))); } catch (_) {}
}
function cheerHtml() {
  const seen = cheerSeen();
  return cheers.filter(c => !seen.has(c.user_id + ':' + c.n + ':' + c.day)).map(c => {
    const when = c.day === kstDay() ? '오늘' : '어제', k = c.user_id + ':' + c.n + ':' + c.day;
    const msg = c.me ? `축하해요! ${when} <b>${c.n}일 연속</b>을 달성했어요`
                     : `<b>${esc(c.nickname)}</b>님이 ${when} <b>${c.n}일 연속</b>을 달성했어요`;
    return `<div class="cheer" role="status"><i aria-hidden="true">🔥<b>${c.n}</b></i>
      <p>${msg}<small>${c.me ? '프로필에 하이라이트가 생겼어요' : '나도 같이 이어 가 볼까요?'}</small></p>
      <div class="cbtns">${!c.me && c.exercise ? `<button class="go sm" data-follow="${esc(k)}">나도 오늘 할래</button>` : ''}<button class="link" data-profile="${c.user_id}">${c.me ? '내 하이라이트' : '프로필 보기'}</button><button class="link cx" data-cheerx="${esc(k)}" aria-label="축하 카드 닫기">닫기</button></div></div>`;
  }).join('');
}
function kstDay() { return new Date(Date.now() + 9 * 3600000).toISOString().slice(0, 10); }
const numPart = p => { const e = EX[p.exercise], n = num(p.amount); return e && e.unit === 'km' ? String(Math.round(n * 10) / 10) : Math.round(n).toLocaleString('ko-KR'); };
const unitPart = p => (EX[p.exercise] && EX[p.exercise].unit) || '';
function postHtml(p) {
    const mine = p.user_id === me.id, ok = p.can_react, need = `${exName(p.exercise)} ${fmt(p.amount, p.exercise)}`;
    const cir = !!p.circuit && Array.isArray(p.parts);
    const cs = comments[p.id] || [], sent = sentMap[p.id] || [];
    return `<article class="post">
      <div class="ph"><button class="phbtn" data-profile="${p.user_id}" aria-label="${esc(p.nickname)} 프로필 보기">${avHtml(p.user_id, p.nickname)}
        <div class="nm"><b>${esc(p.nickname)}${mine ? ' (나)' : ''}${p.title ? ` <span class="ttl">${esc(p.title)}</span>` : ''}</b><small>${cir ? '🔁 서킷' : esc(exName(p.exercise))} · ${esc(ago(p.created_at))}</small></div></button>
        ${mine ? `<button class="link del" data-del="${p.id}">삭제</button>` : ''}</div>
      <div class="media${ok ? '' : ' locked'}">${media(p, ok)}${p.cam && !cir ? '<span class="camb">📷 카메라가 셈</span>' : ''}
        ${ok && cir ? `<div class="stamp big cirst">서킷<small class="u">${p.parts.length}종목</small></div>`
             : ok ? `<div class="stamp big">${esc(numPart(p))}<small class="u">${esc(unitPart(p))}</small></div>`
             : `<div class="lock"><div class="lkn">${esc(numPart(p))}<small>${esc(unitPart(p))}</small></div><p>나도 <b>${esc(need)}</b>를 하면 열려요</p><small>사진, 응원, 댓글이 모두 잠겨 있어요</small><button class="go" data-unlock="${p.id}">나도 ${esc(need)} 하러 가기</button></div>`}</div>
      ${cir ? `<div class="cparts">${p.parts.map(x => `<span class="cpt"><b>${esc(exName(x.exercise))}</b> ${esc(fmt(x.amount, x.exercise))}${x.cam ? ' 📷' : ''}</span>`).join('')}</div>` : ''}
      ${p.caption ? `<div class="cap">${esc(p.caption)}</div>` : ''}
      <div class="act">
        <button data-like="${p.id}" class="${ok ? 'like' : 'lk'}${p.liked ? ' on' : ''}" ${ok ? '' : 'disabled'}>${ok ? (p.liked ? '응원함' : '응원하기') : '응원 잠김'} · ${p.like_count}</button>
        <button data-cmt="${p.id}" class="${ok ? '' : 'lk'}" ${ok ? '' : 'disabled'}>${ok ? '댓글' : '댓글 잠김'} · ${cs.length}</button>
        ${ok && !mine ? `<button data-msg="${p.id}" aria-label="${esc(p.nickname)}님에게 땀 메시지">메시지</button>` : ''}
      </div>
      ${p.spread ? `<div class="spread">이 인증을 보고 ${p.spread}명이 따라 운동했어요</div>` : ''}
      ${!cir && !mine && p.media_type === 'video' && EX[p.exercise] && !EX[p.exercise].track && urls[p.media_path] ? `<button class="invbtn" data-together="${p.id}">이 영상이랑 같이하기</button>` : ''}
      ${mine && !cir ? `<button class="invbtn" data-invite="${p.id}">친구에게 "같이하자" 보내기</button>` : ''}
      ${mine && !cir ? `<button class="invbtn story" data-story="${p.id}">인스타 스토리 카드 만들기</button>` : ''}
      ${sent.length ? `<div class="sent">${sent.map(x => `<div><span>${esc(x.to_nickname)}</span>${x.completed_at ? '<span class="ok">같이 했어요 +10P</span>' : `<span class="wait">${esc(left(x.deadline))}</span>`}</div>`).join('')}</div>` : ''}
      ${cs.length ? `<div class="cmts">${cs.map(c => `<div class="c"><button class="cname" data-profile="${c.user_id}">${esc(c.profiles?.nickname || '')}</button>${esc(c.body)}</div>`).join('')}</div>` : ''}
      ${ok && !mine && openMsg.has(p.id) ? `<form class="cform mform" data-mform="${p.id}"><input type="text" maxlength="200" placeholder="${esc(p.nickname)}님에게만 보내는 땀 메시지" aria-label="땀 메시지"><button>보내기</button></form>` : ''}
      ${ok && openCmt.has(p.id) ? `<form class="cform" data-form="${p.id}"><input type="text" maxlength="200" placeholder="같은 땀을 흘린 사람으로서 한마디" aria-label="댓글"><button>등록</button></form>` : ''}
    </article>`;
}

/* ---------- 프로필 (내 피드) ---------- */
const prof = { uid: null, data: null, posts: [], detail: null, err: '', list: null, rows: [] };
const profOpen = () => $('#psheet').classList.contains('open');
function openProfile(uid, asTab) {
  closeSheet(); closeInv();
  // 나 탭(내 피드)에서 다른 사람으로 넘어가면, 뒤로 누를 때 내 피드로 돌아옴
  const fromMe = !asTab && $('#psheet').classList.contains('astab') && $('#psheet').classList.contains('open');
  $('#psheet').classList.toggle('astab', !!asTab); document.body.classList.toggle('metab', !!asTab);
  Object.assign(prof, { uid, data: null, posts: [], detail: null, err: '', list: null, rows: [], fromMe });
  $('#pHead').innerHTML = '<p class="hint">불러오는 중…</p>'; $('#pGrid').innerHTML = ''; $('#pDetail').innerHTML = '';
  $('#psheet').classList.add('open');
  loadProfile();
}
$('#pTop').addEventListener('click', () => closeProfile());
function closeProfile() {
  const back = prof.fromMe;
  $('#psheet').classList.remove('open', 'listmode', 'astab'); document.body.classList.remove('metab'); prof.uid = null; prof.fromMe = false;
  if (back && me && $('#main').dataset.view === 'me') openProfile(me.id, true);
}
async function loadProfile() {
  const uid = prof.uid; if (!uid) return;
  try {
    const [pf, ps] = await Promise.all([
      sb.rpc('profile_of', { p_user: uid }),
      sb.from('feed').select('*').eq('user_id', uid).order('created_at', { ascending: false }).limit(60)
    ]);
    if (prof.uid !== uid) return;
    prof.data = unwrap(pf); prof.posts = unwrap(ps) || []; prof.err = '';
    const need = [...new Set(prof.posts.map(p => p.media_path))].filter(p => !urls[p] || urls[p].exp < Date.now());
    if (need.length) {
      const signed = unwrap(await sb.storage.from('proofs').createSignedUrls(need, 3600)) || [];
      for (const s of signed) if (s.signedUrl && s.path) urls[s.path] = { url: s.signedUrl, exp: Date.now() + 50 * 60000 };
    }
    try { await loadAvatars([uid]); } catch (_) {}
    if (prof.list === 'followers' || prof.list === 'following') prof.rows = unwrap(await sb.rpc('follow_list', { p_user: uid, p_kind: prof.list })) || [];
    if (prof.list === 'spread') prof.rows = unwrap(await sb.rpc('spread_list', { p_user: uid })) || [];
    if (prof.detail) {
      const cm = unwrap(await sb.from('comments').select('id,workout_id,body,created_at,user_id,profiles(nickname)').eq('workout_id', prof.detail).order('created_at')) || [];
      comments[prof.detail] = cm;
    }
  } catch (x) { prof.err = friendly(x); }
  renderProfile();
}
function listHead(d) {
  const t = (k, label) => `<button type="button" class="${prof.list === k ? 'on' : ''}" data-plist="${k}">${label}</button>`;
  return `<div class="lhead"><button class="link" id="pBack" aria-label="프로필로 돌아가기">←</button><b>${esc(d.nickname)}</b></div>
    <div class="ltabs" role="tablist">${t('followers', `팔로워 ${d.followers ?? 0}`)}${t('following', `팔로잉 ${d.following ?? 0}`)}${t('spread', `물들인 ${d.spread ?? 0}`)}</div>`;
}
function renderProfile() {
  if (!profOpen()) return;
  if (prof.err) { $('#pHead').innerHTML = `<p class="err">${esc(prof.err)}</p>`; $('#pGrid').innerHTML = ''; $('#pDetail').innerHTML = ''; return; }
  const d = prof.data; if (!d) return;
  // 팔로워·팔로잉·물들인 사람 목록은 인스타처럼 따로 화면 (프로필 머리는 숨김)
  const lm = ['followers', 'following', 'spread'].includes(prof.list);
  if ($('#psheet').classList.contains('listmode') !== lm) { $('#psheet').classList.toggle('listmode', lm); $('#psheet .ppanel').scrollTop = 0; }
  const si = stageOf(d.score ?? 50);
  $('#pHead').innerHTML = `<div class="phd">
      <div class="pavw">${avSrc(d.id) ? `<div class="pav pph"><img src="${esc(avSrc(d.id))}" alt="${esc(d.nickname)} 프로필 사진"></div><div class="pmini" title="${esc(STAGES[si].name)}">${charSvg(d.id, d.score ?? 50, prof.posts)}</div>` : `<div class="pav" title="${esc(STAGES[si].name)}">${charSvg(d.id, d.score ?? 50, prof.posts)}</div>`}
        ${d.me ? `<div class="pavbs"><button class="link pavbtn" data-avpick="1">${avSrc(d.id) ? '사진 바꾸기' : '사진 넣기'}</button>${avSrc(d.id) ? '<button class="link pavbtn" data-avdel="1">지우기</button>' : ''}</div>` : ''}</div>
      <div class="prt"><h2 class="pnick"><span class="pnn">${esc(d.nickname)}${d.me ? ' (나)' : ''}</span>${d.title ? ` <span class="ttl">${esc(d.title)}</span>` : ''}</h2>
        ${(d.crowns || []).length ? `<div class="pcrs">${d.crowns.slice(0, 2).map(c => `<span class="pcr">👑 ${esc(exName(c))} 레전드</span>`).join('')}</div>` : ''}
        <p class="psub">${d.me ? '' : `${si + 1}단계 ${esc(STAGES[si].name)} · `}${esc(Char.BUILDS[Char.buildOf(exList(prof.posts))].name)} · ${d.score ?? 50}점${d.crew ? ' · 크루 ' + esc(d.crew) : ''}</p>
        <div class="pcounts"><div class="pc"><b>${d.posts}</b><span>인증</span></div><button class="link pc" data-plist="followers"><b>${d.followers ?? 0}</b><span>팔로워</span></button><button class="link pc" data-plist="following"><b>${d.following ?? 0}</b><span>팔로잉</span></button><button class="link pc" data-plist="spread"><b>${d.spread ?? 0}</b><span>물들인</span></button></div></div>
    </div>
    ${d.me ? `<div class="pme"><button type="button" class="no" data-pmb="badge">🏅 배지 ${badges ? earnedList().length : 0}</button><button type="button" class="no" data-pmb="msg">💬 땀 메시지${msgs.unread ? ` <i class="mbadge">${msgs.unread}</i>` : ''}</button><button type="button" class="no" data-pmb="dress">👕 꾸미기</button><button type="button" class="no" data-pdiff="1">🔥 난이도</button></div>
    <div class="pstreak"><div class="psk"><b>${d.streak}</b><span>일 연속</span></div><div><b>${d.days}</b><span>운동일</span></div><div><b>${bet && bet.points != null ? bet.points : status.points || 0}</b><span>포인트</span></div><div><b>${si + 1}</b><span>단계 ${esc(STAGES[si].name)}</span></div></div>` : ''}
    ${introHtml(d)}
    ${d.me ? '' : `<div class="pfl">
      <button class="${d.i_follow ? 'no' : 'go'} pfbtn" data-pfollow="${d.i_follow ? 'off' : 'on'}">${d.i_follow ? '팔로잉 ✓' : d.follows_me ? '맞팔로우' : '팔로우'}</button>
      ${d.dueling ? '<span class="hint pduing">1:1 대결 중</span>' : '<button class="no pfbtn pduel" data-pduel="1">1:1 대결</button>'}</div>
    <div class="pst two"><div><b>${d.streak}일</b><span>연속</span></div><div><b>${d.days}일</b><span>운동한 날</span></div></div>`}
    ${hlHtml(d)}`;
  if (prof.list === 'intro') {
    show($('#pGrid'), false);
    $('#pDetail').innerHTML = `<button class="link" id="pBack">← 목록으로</button><h3 class="plh">내 운동 한 줄 소개</h3>
      <p class="hint">친구들에게 보여 줄 나의 운동 이야기 (60자). 주력 운동은 인증 기록으로 자동으로 정해져요.</p>
      <div class="crow"><input id="introIn" type="text" maxlength="60" value="${esc(d.intro || '')}" placeholder="예: 아침 6시 푸시업 100개가 내 루틴" aria-label="한 줄 소개"><button class="go" data-introsave="1">저장</button></div>`;
    return;
  }
  if (prof.list === 'duel') {
    show($('#pGrid'), false);
    $('#pDetail').innerHTML = `<button class="link" id="pBack">← 목록으로</button><h3 class="plh">${esc(d.nickname)}님에게 1:1 대결</h3>
      <p class="hint">${DUEL_RULE}</p>
      <div class="crow"><select id="pdEx" aria-label="대결 종목">${exOptions('push')}</select><button class="go" data-pdgo="${d.id}">도전장 보내기</button></div>`;
    return;
  }
  if (prof.list === 'spread') {
    show($('#pGrid'), false);
    $('#pDetail').innerHTML = `${listHead(d)}
      <p class="hint">${d.me ? '내' : esc(d.nickname) + '님의'} 인증을 보고 같은 운동을 같은 양 이상 해낸 사람들이에요.</p>
      ${prof.rows.length ? prof.rows.map(r => `<div class="yreq sprow">${avHtml(r.id, r.nickname)}<button class="link pname" data-profile="${r.id}">${esc(r.nickname)}</button><small>${esc(exName(r.exercise))} · ${r.n}번 · ${esc(ago(r.last))}</small></div>`).join('')
        : `<p class="hint">아직 없어요. ${d.me ? '인증을 올리고 친구에게 "같이하자"를 보내 보세요.' : ''}</p>`}`;
    return;
  }
  if (prof.list) {
    show($('#pGrid'), false);
    const mine = d.me && prof.list === 'following';
    $('#pDetail').innerHTML = `${listHead(d)}
      ${mine ? `<input id="fsearch" type="search" placeholder="닉네임으로 사람 찾아 팔로우" aria-label="팔로우할 사람 찾기"><div id="fres"></div>` : ''}
      ${prof.rows.length ? prof.rows.map(r => `<div class="yreq"><button class="link pname" data-profile="${r.id}">${esc(r.nickname)}</button></div>`).join('') : '<p class="hint">아직 없어요.</p>'}`;
    return;
  }
  const p = prof.detail ? prof.posts.find(x => String(x.id) === String(prof.detail)) : null;
  if (p) {
    show($('#pGrid'), false);
    $('#pDetail').innerHTML = `<button class="link" id="pBack">← 목록으로</button>${postHtml(p)}`;
    return;
  }
  prof.detail = null; $('#pDetail').innerHTML = ''; show($('#pGrid'), true);
  $('#pGrid').innerHTML = prof.posts.length ? prof.posts.map(x => {
    const u = urls[x.media_path]?.url;
    const m = !u ? '' : x.media_type === 'video' ? `<video src="${esc(u)}#t=0.1" muted playsinline preload="metadata"></video><i class="pvid" aria-hidden="true">▶</i>` : `<img src="${esc(u)}" alt="" loading="lazy">`;
    if (x.circuit && Array.isArray(x.parts)) return `<button class="pcell" data-pshow="${x.id}" aria-label="서킷 ${x.parts.length}종목 인증 보기">${m}<span>🔁 서킷<small>${x.parts.length}종목</small></span></button>`;
    return `<button class="pcell" data-pshow="${x.id}" aria-label="${esc(exName(x.exercise))} ${esc(fmt(x.amount, x.exercise))} 인증 보기">${m}<span>${esc(fmt(x.amount, x.exercise))}<small>${esc(exName(x.exercise))}</small></span></button>`;
  }).join('') : `<p class="hint pempty">${d.me ? '아직 올린 인증이 없어요. 첫 인증을 올려 보세요!' : '아직 올린 인증이 없어요.'}</p>`;
}
function introHtml(d) {
  const top = d.top || [];
  const fix = d.me ? ` <button class="link pedit" data-introedit="1" aria-label="소개 고치기">✎</button>` : '';
  const intro = d.intro ? `<p class="pintro">“${esc(d.intro)}”${fix}</p>` : '';
  const edit = d.me && !d.intro ? `<button class="link pedit" data-introedit="1">+ 내 운동 한 줄 소개 쓰기</button>` : '';
  const chips = top.length ? `<div class="ptop"><b>주력 운동</b><div class="ptrow">${top.map(t => `<${d.me ? 'div' : `button type="button" data-withme="${esc(t.exercise)}" aria-label="${esc(exName(t.exercise))} 나랑 같이 해요"`} class="ptc"><span>${esc(exName(t.exercise))}</span><small>누적 ${esc(fmt(t.total, t.exercise))}</small>${d.me ? '' : '<i>같이 하기 ›</i>'}</${d.me ? 'div' : 'button'}>`).join('')}</div></div>` : '';
  return intro + edit + chips;
}
function hlHtml(d) {
  const hs = d.highlights || [], got = new Set(hs.map(h => h.n));
  const next = MILESTONES.find(n => !got.has(n));
  const md = s => { const [, m, dd] = String(s).split('-'); return `${+m}/${+dd}`; };
  const items = hs.map(h => `<button class="hl" data-hl="${h.n}" aria-label="${h.n}일 연속 달성 ${esc(md(h.day))}"><i><b>${h.n}</b>일</i><span>${esc(md(h.day))}</span></button>`);
  if (d.me && next) items.push(`<div class="hl next" aria-label="다음 목표 ${next}일 연속"><i><b>${next}</b>일</i><span>다음 목표</span></div>`);
  if (!items.length) return '';
  return `<div class="hls" aria-label="연속 기록 하이라이트">${items.join('')}</div>
    ${d.best > d.streak ? `<p class="hint hlbest">최고 연속 기록 ${d.best}일</p>` : ''}`;
}
$('#pHead').addEventListener('click', async e => {
  if (e.target.closest('[data-pdiff]')) { openDiff(); return; }
  const mb = e.target.closest('[data-pmb]');
  if (mb) { if (mb.dataset.pmb === 'badge') $('#badgeBtn').click(); else if (mb.dataset.pmb === 'msg') $('#msgBtn').click(); else openWardrobe(); return; }
  if (e.target.closest('[data-avpick]')) { $('#avIn').value = ''; $('#avIn').click(); return; }
  const ad = e.target.closest('[data-avdel]');
  if (ad) {
    if (!window.confirm('프로필 사진을 지울까요?')) return;
    ad.disabled = true;
    try { await clearMyAvatar(); toast('프로필 사진을 지웠어요'); } catch (x) { toast(friendly(x), true); }
    renderProfile(); renderFeed(); return;
  }
  if (e.target.closest('[data-introedit]') && prof.data) { prof.list = 'intro'; prof.detail = null; renderProfile(); $('#introIn')?.focus(); return; }
  const wm = e.target.closest('[data-withme]');
  if (wm && prof.data) {
    const t = (prof.data.top || []).find(x => x.exercise === wm.dataset.withme), nick = prof.data.nickname;
    closeProfile();
    openSheet(t.exercise, null, `${nick}님의 주력 운동이에요. 최고 기록 ${fmt(t.best, t.exercise)} · 같은 양 이상 하면 ${nick}님 글에 응원할 수 있어요.`);
    return;
  }
  if (e.target.closest('[data-pduel]') && prof.data) { prof.list = 'duel'; prof.detail = null; renderProfile(); return; }
  const pl = e.target.closest('[data-plist]');
  if (pl && prof.data) { prof.list = pl.dataset.plist; prof.detail = null; prof.rows = []; $('#pDetail').innerHTML = '<p class="hint">불러오는 중…</p>'; await loadProfile(); return; }
  const pf = e.target.closest('[data-pfollow]');
  if (pf && prof.data) {
    pf.disabled = true;
    try { unwrap(await sb.rpc(pf.dataset.pfollow === 'on' ? 'follow_user' : 'unfollow_user', { p_user: prof.data.id })); toast(pf.dataset.pfollow === 'on' ? `${prof.data.nickname}님을 팔로우했어요` : '팔로우를 그만했어요'); }
    catch (x) { toast(friendly(x), true); }
    await loadProfile(); loadAll(); return;
  }
  const b = e.target.closest('[data-hl]'); if (!b || !prof.data) return;
  const h = (prof.data.highlights || []).find(x => String(x.n) === b.dataset.hl); if (!h) return;
  if (!h.workout_id) { toast(`${h.n}일째는 휴식일 패스로 이어 간 날이에요`); return; }
  if (!prof.posts.some(p => String(p.id) === String(h.workout_id))) { toast('최근 60개보다 오래된 인증이에요'); return; }
  prof.detail = String(h.workout_id); renderProfile();
  $('#psheet .panel').scrollTop = 0;
  await loadProfile();
});
$('#pGrid').addEventListener('click', async e => {
  const b = e.target.closest('[data-pshow]'); if (!b) return;
  prof.detail = b.dataset.pshow; renderProfile();
  $('#psheet .panel').scrollTop = 0;
  try { $('#pDetail').scrollIntoView({ block: 'start' }); } catch (_) { /* 무시 */ }
  // 영상이면 글을 펼치는 동시에 바로 전체 화면 재생 (닫으면 그 글의 응원·댓글이 보임)
  const p = prof.posts.find(x => String(x.id) === String(prof.detail));
  if (p && p.media_type === 'video' && p.can_react) openVideo(p.id);
  await loadProfile();
});
$('#pDetail').addEventListener('click', e => {
  if (e.target.closest('#pBack')) { prof.detail = null; prof.list = null; renderProfile(); return; }
  const lt = e.target.closest('.ltabs [data-plist]');
  if (lt) { if (prof.list !== lt.dataset.plist) { prof.list = lt.dataset.plist; prof.rows = []; renderProfile(); loadProfile(); } return; }
  if (e.target.closest('[data-introsave]')) {
    const b = e.target.closest('[data-introsave]'); b.disabled = true;
    sb.rpc('set_intro', { p_text: $('#introIn').value }).then(r => { unwrap(r); toast('소개를 저장했어요'); prof.list = null; loadProfile(); }).catch(x => { toast(friendly(x), true); b.disabled = false; });
    return;
  }
  const dg = e.target.closest('[data-pdgo]');
  if (dg) {
    dg.disabled = true;
    sb.rpc('duel_challenge', { p_user: dg.dataset.pdgo, p_exercise: $('#pdEx').value }).then(r => { unwrap(r); toast('도전장을 보냈어요! 상대가 수락하면 시작돼요'); prof.list = null; loadProfile(); loadAll(); }).catch(x => { toast(friendly(x), true); dg.disabled = false; });
    return;
  }
  const fb = e.target.closest('[data-fres]');
  if (fb) {
    fb.disabled = true;
    sb.rpc('follow_user', { p_user: fb.dataset.fres }).then(r => { unwrap(r); toast('팔로우했어요'); prof.list = 'following'; loadProfile(); loadAll(); }).catch(x => { toast(friendly(x), true); fb.disabled = false; });
    return;
  }
  feedClick(e);
});
$('#pDetail').addEventListener('submit', feedSubmit);
$('#pClose').addEventListener('click', closeProfile);
$('#psheet').addEventListener('click', e => { if (e.target.id === 'psheet') closeProfile(); });
$('#meName').addEventListener('click', () => me && openProfile(me.id));
$('#profBtn').addEventListener('click', () => me && openProfile(me.id));

/* ---------- 땀 메시지 ---------- */
function renderMsgBtn() {
  const n = msgs.unread || 0;
  $('#msgBtn').innerHTML = `땀 메시지${n ? ` <i class="mbadge">${n}</i>` : ''}`;
  $('#msgBtn').setAttribute('aria-label', n ? `땀 메시지, 안 읽은 메시지 ${n}개` : '땀 메시지');
  if ($('#msheet').classList.contains('open')) renderMsgs();
}
function renderMsgs() {
  const it = msgs.items || [];
  $('#mlist').innerHTML = it.length ? it.map(m => `<div class="msg1${m.unread ? ' new' : ''}">
      <div class="mh"><button class="link pname" data-mprof="${m.from_user}">${esc(m.nickname)}</button><small>${esc(ago(m.created_at))}</small></div>
      ${m.is_reply ? `<p class="mo">내 메시지 "${esc(m.original || '')}"에 답장</p>` : m.exercise ? `<p class="mo">내 ${esc(exName(m.exercise))} ${esc(fmt(m.amount, m.exercise))} 인증을 같이 해냈어요</p>` : ''}
      <p>${esc(m.body)}</p>
      ${!m.is_reply && !m.replied ? `<form class="cform" data-rform="${m.id}"><input type="text" maxlength="200" placeholder="한 번 답장할 수 있어요" aria-label="답장"><button>답장</button></form>` : m.replied ? '<small class="hint">답장했어요</small>' : ''}
    </div>`).join('') : '<p class="hint">아직 받은 땀 메시지가 없어요. 내 운동을 누군가 같은 양 이상 해내면 메시지를 보낼 수 있어요.</p>';
}
$('#msgBtn').addEventListener('click', async () => {
  renderMsgs(); $('#msheet').classList.add('open');
  if (msgs.unread) { try { unwrap(await sb.rpc('read_sweat_messages')); msgs.unread = 0; renderMsgBtn(); } catch (_) { /* 다음에 */ } }
});
$('#mclose').addEventListener('click', () => $('#msheet').classList.remove('open'));
$('#msheet').addEventListener('click', e => {
  if (e.target.id === 'msheet') { $('#msheet').classList.remove('open'); return; }
  const b = e.target.closest('[data-mprof]'); if (b) { $('#msheet').classList.remove('open'); openProfile(b.dataset.mprof); }
});
$('#msheet').addEventListener('submit', async e => {
  e.preventDefault();
  const f = e.target.closest('[data-rform]'); if (!f) return;
  const body = f.querySelector('input').value.trim(); if (!body) return;
  f.querySelector('button').disabled = true;
  try { unwrap(await sb.rpc('reply_sweat_message', { p_msg: +f.dataset.rform, p_body: body })); toast('답장을 보냈어요'); await loadAll(); renderMsgs(); }
  catch (x) { toast(friendly(x), true); f.querySelector('button').disabled = false; }
});
// 팔로우할 사람 찾기 (내 팔로잉 목록 안)
let fTimer;
$('#pDetail').addEventListener('input', e => {
  if (e.target.id !== 'fsearch') return;
  clearTimeout(fTimer);
  const q = e.target.value.trim();
  fTimer = setTimeout(async () => {
    const box = $('#fres'); if (!box) return;
    if (!q) { box.innerHTML = ''; return; }
    try {
      const like = q.replace(/[\\%_]/g, m => '\\' + m) + '%';
      const fset = new Set(following.map(f => f.id));
      const rows = (unwrap(await sb.from('profiles').select('id,nickname').ilike('nickname', like).neq('id', me.id).limit(8)) || []).filter(r => !fset.has(r.id));
      box.innerHTML = rows.map(r => `<div class="yreq"><button class="link pname" data-profile="${r.id}">${esc(r.nickname)}</button><button class="go" data-fres="${r.id}">팔로우</button></div>`).join('') || '<small class="msg">새로 팔로우할 사람이 없어요.</small>';
    } catch (x) { box.innerHTML = `<small class="msg">${esc(friendly(x))}</small>`; }
  }, 300);
});

/* ---------- 피드 동작 ---------- */
async function feedClick(e) {
  const t = e.target.closest('button'); if (!t || t.disabled || t.dataset.vfull) return;
  const find = v => posts.find(p => String(p.id) === String(v)) || prof.posts.find(p => String(p.id) === String(v));
  try {
    if (t.dataset.cheerx) {
      cheerHide(t.dataset.cheerx); renderFeed(); return;
    } else if (t.dataset.follow) {
      const c = cheers.find(x => x.user_id + ':' + x.n + ':' + x.day === t.dataset.follow); if (!c) return;
      openSheet(c.exercise, c.amount, `${c.nickname}님의 ${c.n}일 연속을 축하하며, 같은 ${exName(c.exercise)} ${fmt(c.amount, c.exercise)} 이상 해 볼까요? (그 이상이면 ${c.nickname}님이 물들인 사람으로 기록돼요)`, c.wid); return;
    } else if (t.dataset.profile) {
      openProfile(t.dataset.profile); return;
    } else if (t.dataset.like) {
      const p = find(t.dataset.like); t.disabled = true;
      if (p.liked) unwrap(await sb.from('likes').delete().eq('workout_id', p.id).eq('user_id', me.id));
      else unwrap(await sb.from('likes').insert({ workout_id: p.id }));
      await loadAll();
    } else if (t.dataset.msg) {
      const id = +t.dataset.msg; openMsg.has(id) ? openMsg.delete(id) : openMsg.add(id); render(); if (profOpen()) renderProfile();
      document.querySelector(`[data-mform="${id}"] input`)?.focus(); return;
    } else if (t.dataset.ftab) {
      feedTab = t.dataset.ftab; renderFeed(); return;
    } else if (t.dataset.cmt) {
      const id = +t.dataset.cmt; openCmt.has(id) ? openCmt.delete(id) : openCmt.add(id); render();
      document.querySelector(`[data-form="${id}"] input`)?.focus();
    } else if (t.dataset.unlock) {
      const p = find(t.dataset.unlock); closeProfile();
      openSheet(p.exercise, p.amount, `${p.nickname}님 글에 반응하려면 ${exName(p.exercise)} ${fmt(p.amount, p.exercise)} 이상 인증해야 해요.`, p.id);
    } else if (t.dataset.together) {
      const p = find(t.dataset.together); closeProfile();
      openWorkout({ ex: p.exercise, info: EX[p.exercise], goal: p.amount, insp: p.id, friend: urls[p.media_path]?.url, friendName: p.nickname });
    } else if (t.dataset.invite) {
      const p = find(t.dataset.invite); closeProfile(); openInvite(p);
    } else if (t.dataset.story) {
      const p = find(t.dataset.story); t.disabled = true; t.textContent = '카드 만드는 중…';
      try { await openStory(p); } finally { t.disabled = false; t.textContent = '인스타 스토리 카드 만들기'; }
    } else if (t.dataset.del) {
      const p = find(t.dataset.del);
      if (!window.confirm('이 인증을 삭제할까요? 사진·영상도 함께 지워져요.')) return;
      unwrap(await sb.from('workouts').delete().eq('id', p.id));
      await sb.storage.from('proofs').remove([p.media_path]);
      prof.detail = null; toast('삭제했어요'); await loadAll();
    }
  } catch (x) { toast(friendly(x), true); await loadAll(); }
}
$('#feed').addEventListener('click', feedClick);
async function feedSubmit(e) {
  e.preventDefault();
  const mf = e.target.closest('[data-mform]');
  if (mf) {
    const inp = mf.querySelector('input'), body = inp.value.trim(); if (!body) return;
    mf.querySelector('button').disabled = true;
    try { unwrap(await sb.rpc('send_sweat_message', { p_workout: +mf.dataset.mform, p_body: body })); openMsg.delete(+mf.dataset.mform); toast('땀 메시지를 보냈어요'); render(); if (profOpen()) renderProfile(); }
    catch (x) { toast(friendly(x), true); mf.querySelector('button').disabled = false; }
    return;
  }
  const f = e.target.closest('[data-form]'); if (!f) return;
  const inp = f.querySelector('input'), body = inp.value.trim(); if (!body) return;
  f.querySelector('button').disabled = true;
  try { unwrap(await sb.from('comments').insert({ workout_id: +f.dataset.form, body })); await loadAll(); document.querySelector(`[data-form="${f.dataset.form}"] input`)?.focus(); }
  catch (x) { toast(friendly(x), true); f.querySelector('button').disabled = false; }
}
$('#feed').addEventListener('submit', feedSubmit);
$('#inbox').addEventListener('click', e => {
  const b = e.target.closest('[data-accept]'); if (!b) return;
  const v = inbox.find(x => String(x.id) === b.dataset.accept);
  openSheet(v.exercise, v.amount, `${v.from_nickname}님의 초대: ${exName(v.exercise)} ${fmt(v.amount, v.exercise)} 이상 인증하면 둘 다 +10P`, v.workout_id);
});
$('#refresh').addEventListener('click', loadAll);
$('#gEnter').addEventListener('click', () => openSheet(EX_ORDER[0], entryOf(EX_ORDER[0]), '아무 종목이나 가볍게 인증하면 오늘 피드가 열려요.'));
$('#gRest').addEventListener('click', async () => {
  try { unwrap(await sb.rpc('use_rest_pass')); toast('휴식일 패스 사용! 오늘은 쉬어도 괜찮아요'); await loadAll(); }
  catch (x) { toast(friendly(x), true); }
});

/* ---------- 인증 올리기 ---------- */
let cur = null, file = null, inspired = null, fixedEx = false;
const UNIT_MIN = { '회': 10, '분': 5, '초': 60, 'km': 1 };
const EX_NAME_RE = /^[0-9A-Za-z가-힣 ]{1,20}$/;
const isCustom = () => cur === '__custom';
const fmtU = (a, u) => (u === 'km' ? String(Math.round(num(a) * 10) / 10) : String(Math.round(num(a)))) + u;
function curInfo() {
  if (!isCustom()) return EX[cur];
  const u = $('#exUnit').value;
  return { name: $('#exName').value.trim().replace(/\s+/g, ' '), unit: u, track: u === 'km', min: UNIT_MIN[u] };
}
function pick(ex) {
  if (EX[ex] && !EX[ex].preset) { cur = '__custom'; $('#exName').value = EX[ex].name; $('#exUnit').value = EX[ex].unit; fixedEx = true; }
  else { if (ex === '__custom' && fixedEx) $('#exName').value = ''; cur = ex; fixedEx = false; }
  $('#exName').disabled = fixedEx; $('#exUnit').disabled = fixedEx;
  for (const b of document.querySelectorAll('#exBtns button')) b.classList.toggle('on', b.dataset.ex === cur);
  show($('#customBox'), isCustom());
  $('#exHint').textContent = '';
  syncUnit();
}
function syncUnit() {
  const e = curInfo();
  $('#unit').textContent = e.unit; $('#amt').step = e.track ? '0.1' : '1';
  $('#amtL').textContent = e.track ? '거리' : e.unit === '회' ? '개수' : '시간';
  show($('#guideBtn'), !e.track);
  show($('#camBtn'), !isCustom() && !!window.RepCount && RepCount.KINDS.includes(cur));
  $('#fileL').textContent = e.track ? '트래킹 기록 화면 (캡처 사진)' : '인증 사진 또는 영상';
  $('#fileHint').textContent = e.track ? '러닝·자전거 앱에서 거리와 시간이 보이는 화면을 캡처해 올려요' : `운동하는 모습의 사진, 또는 ${MAX_VIDEO_SEC}초 이하·20MB 이하 영상`;
  $('#file').accept = e.track ? 'image/*' : 'image/*,video/*';
}
function openSheet(ex, amt, hint, insp) {
  $('#form').reset(); file = null; inspired = insp || null; fixedEx = false; camRes = null;
  show($('#cirBtn'), !!status.entered && !insp && !!window.RepCount);
  $('#prev').innerHTML = ''; $('#err').textContent = '';
  pick(EX[ex] ? ex : EX_ORDER[0]);
  if (amt) $('#amt').value = num(amt);
  $('#shHint').textContent = hint || '종목과 양을 고르고 사진·영상을 올려요.';
  $('#sheet').classList.add('open');
}
const closeSheet = () => $('#sheet').classList.remove('open');
$('#openBtn').addEventListener('click', () => openSheet(EX_ORDER[0]));
// 아래 탭: 홈 · 함께(크루·짝꿍·대결) · 레전드(왕관·연속 내기) · 나(캐릭터·프로필) 화면 전환
function setView(v) {
  // 나 탭은 내 피드(프로필)를 바로 띄움. 다른 탭으로 가면 닫음
  if (v !== 'me' && $('#psheet').classList.contains('astab')) { prof.fromMe = false; closeProfile(); }
  if (v === 'me' && me) openProfile(me.id, true);
  $('#main').dataset.view = v;
  for (const b of document.querySelectorAll('#tabbar [data-go]')) { const on = b.dataset.go === v; b.classList.toggle('on', on); b.setAttribute('aria-current', on ? 'page' : 'false'); }
  window.scrollTo(0, 0);
  if (me) { try { renderFeed(); } catch (_) {} }
}
$('#tabbar').addEventListener('click', e => { const b = e.target.closest('[data-go]'); if (b) setView(b.dataset.go); });
$('#main').addEventListener('click', e => { const b = e.target.closest('[data-click]'); if (b) $('#' + b.dataset.click).click(); });
setView('home');
$('#exBtns').addEventListener('click', e => { const b = e.target.closest('[data-ex]'); if (b) pick(b.dataset.ex); });
let rTimer;
$('#exName').addEventListener('input', () => {
  const n = $('#exName').value.trim();
  const hit = Object.values(EX).find(x => !x.preset && x.name === n);
  if (hit) $('#exUnit').value = hit.unit;
  syncUnit();
  clearTimeout(rTimer); $('#exHint').textContent = '';
  if (!n) return;
  rTimer = setTimeout(async () => {
    const { data } = await sb.rpc('resolve_exercise', { p_name: n });
    if (!data || $('#exName').value.trim() !== n) return;
    if (data.unit) { $('#exUnit').value = data.unit; syncUnit(); }
    const same = data.name.replace(/\s/g, '') === n.replace(/\s/g, '');
    $('#exHint').textContent = !same || data.code ? `${data.name}${data.unit ? '(' + data.unit + ')' : ''} 종목으로 기록돼요` : '';
  }, 300);
});
$('#exUnit').addEventListener('change', syncUnit);
$('#cancel').addEventListener('click', closeSheet);
$('#sheet').addEventListener('click', e => { if (e.target.id === 'sheet') closeSheet(); });
/* ---------- 영상 전체 화면 (인스타처럼 누르면 바로 꽉 차게, 소리 켜고 반복) ---------- */
function openVideo(id) {
  const p = posts.find(x => String(x.id) === String(id)) || prof.posts.find(x => String(x.id) === String(id));
  const u = p && urls[p.media_path]?.url; if (!u) return;
  const v = $('#vfV'); v.src = u; v.muted = false; v.currentTime = 0;
  $('#vfCap').innerHTML = p.circuit && Array.isArray(p.parts)
    ? `<b>${esc(p.nickname)}</b> · 🔁 서킷 · ${p.parts.map(x => `${esc(exName(x.exercise))} ${esc(fmt(x.amount, x.exercise))}`).join(' · ')}`
    : `<b>${esc(p.nickname)}</b> · ${esc(exName(p.exercise))} ${esc(fmt(p.amount, p.exercise))}${p.cam ? ' · 📷 카메라가 셈' : ''}`;
  $('#vfull').hidden = false; document.body.classList.add('vfon'); show($('#vfP'), false);
  try { v.play()?.catch(() => show($('#vfP'), true)); } catch (_) { /* jsdom */ }
  try { history.pushState({ vfull: 1 }, ''); } catch (_) { /* 무시 */ }
}
function hideVideo() {
  if ($('#vfull').hidden) return;
  const v = $('#vfV'); try { v.pause(); } catch (_) {} v.removeAttribute('src'); try { v.load(); } catch (_) {}
  $('#vfull').hidden = true; document.body.classList.remove('vfon');
}
function closeVideo() { if ($('#vfull').hidden) return; if (history.state && history.state.vfull) history.back(); else hideVideo(); }
window.addEventListener('popstate', hideVideo);
document.addEventListener('click', e => { const b = e.target.closest('[data-vfull]'); if (b) { e.preventDefault(); openVideo(b.dataset.vfull); } });
$('#vfX').addEventListener('click', closeVideo);
$('#vfV').addEventListener('click', () => { const v = $('#vfV'); if (v.paused) { try { v.play(); } catch (_) {} show($('#vfP'), false); } else { v.pause(); show($('#vfP'), true); } });
document.addEventListener('keydown', e => { if (e.key === 'Escape') { closeVideo(); $('#cirsheet').classList.remove('open'); closeSheet(); closeInv(); $('#bsheet').classList.remove('open'); closeY(); $('#csheet').classList.remove('open'); closeWorkout(); closeCam(); closeProfile(); $('#msheet').classList.remove('open'); $('#dsheet').classList.remove('open'); } });

function videoSeconds(f) {
  return new Promise(res => {
    const v = document.createElement('video'), u = URL.createObjectURL(f);
    v.preload = 'metadata'; v.muted = true;
    v.onloadedmetadata = () => { res(v.duration); URL.revokeObjectURL(u); };
    v.onerror = () => { res(NaN); URL.revokeObjectURL(u); };
    v.src = u;
    setTimeout(() => res(NaN), 5000); // 길이를 못 읽는 브라우저에서 멈추지 않게
  });
}
$('#file').addEventListener('change', async e => {
  const f = e.target.files[0]; file = null; $('#prev').innerHTML = ''; $('#err').textContent = '';
  if (!f) return;
  const kind = f.type.startsWith('video') ? 'video' : f.type.startsWith('image') ? 'image' : '';
  if (!kind) { $('#err').textContent = '사진이나 영상 파일만 올릴 수 있어요.'; return; }
  if (kind === 'video') {
    if (f.size > MAX_FILE) { $('#err').textContent = '영상이 20MB를 넘어요. 더 짧게 찍어 주세요.'; return; }
    const s = await videoSeconds(f);
    if (s > MAX_VIDEO_SEC + 0.5) { $('#err').textContent = `영상은 ${MAX_VIDEO_SEC}초 이하만 올릴 수 있어요 (지금 ${Math.round(s)}초).`; return; }
  }
  file = { f, kind };
  const u = URL.createObjectURL(f);
  $('#prev').innerHTML = kind === 'video' ? `<video src="${u}" controls playsinline muted></video>` : `<img src="${u}" alt="미리보기">`;
});

async function shrinkImage(f) {
  try {
    const bmp = await createImageBitmap(f);
    const k = Math.min(1, 1280 / Math.max(bmp.width, bmp.height));
    const c = document.createElement('canvas');
    c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k);
    c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
    const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.82));
    if (blob) return { blob, type: 'image/jpeg', ext: 'jpg' };
  } catch (_) { /* 아래로 */ }
  const ext = (f.type.split('/')[1] || 'jpg').replace('jpeg', 'jpg');
  return { blob: f, type: f.type, ext };
}

$('#form').addEventListener('submit', async e => {
  e.preventDefault();
  const err = $('#err'), a = parseFloat($('#amt').value), e2 = curInfo();
  if (isCustom() && !EX_NAME_RE.test(e2.name)) { err.textContent = '종목 이름은 20자 이내 한글·영문·숫자로 써 주세요.'; return; }
  if (!(a > 0)) { err.textContent = (e2.track ? '거리' : '개수') + '를 입력해 주세요.'; return; }
  if (!file) { err.textContent = '인증 ' + (e2.track ? '캡처 사진' : '사진이나 영상') + '을 올려 주세요.'; return; }
  const btn = $('#submitBtn'); btn.disabled = true; btn.textContent = '올리는 중…';
  const wasIn = status.entered;
  let path = null;
  try {
    let code = cur;
    if (isCustom()) { code = unwrap(await sb.rpc('add_exercise', { p_name: e2.name, p_unit: e2.unit })); if (!EX[code]) await loadExercises(); }
    let up;
    if (file.kind === 'image') up = await shrinkImage(file.f);
    else { const ext = (file.f.name.split('.').pop() || 'mp4').toLowerCase().replace(/[^a-z0-9]/g, '') || 'mp4'; up = { blob: file.f, type: file.f.type || 'video/mp4', ext }; }
    if (up.blob.size > MAX_FILE) throw new Error('파일이 너무 커요 (최대 20MB).');
    path = `${me.id}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${up.ext}`;
    unwrap(await sb.storage.from('proofs').upload(path, up.blob, { contentType: up.type, upsert: false }));
    const cap = $('#cap').value.trim();
    const cam = !!(camRes && camRes.ex === code && a <= camRes.n);
    unwrap(await sb.from('workouts').insert({ exercise: code, amount: a, caption: cap || null, media_path: path, media_type: file.kind, inspired_by: inspired, cam }));
    path = null;
    closeSheet();
    const beforePts = status.points || 0, beforeB = new Set(earnedList()), beforeS = badges ? badges.streak || 0 : 0, beforeC = cond ? stageOf(cond.score) : null;
    await loadAll();
    window.scrollTo({ top: 0, behavior: 'smooth' });
    const newB = earnedList().filter(x => !beforeB.has(x));
    const afterS = badges ? badges.streak || 0 : 0;
    if (afterS > beforeS && MILESTONES.includes(afterS)) celebrate(afterS);
    const afterC = cond ? stageOf(cond.score) : null;
    if (beforeC !== null && afterC > beforeC) toast(`캐릭터가 '${STAGES[afterC].name}' 단계로 올라갔어요!`);
    else if (newB.length) toast(`새 배지! ${newB.join(', ')}`);
    else if ((status.points || 0) > beforePts) toast('같이하기 완료! 둘 다 땀 포인트 +10');
    else if (!wasIn && status.entered) toast('오늘 피드가 열렸어요!');
    else if (!wasIn) toast(`입장 기준(${e2.name} ${fmtU(EX[code] ? entryOf(code) : e2.min, e2.unit)})에 조금 모자라요`, true);
    else toast('인증 완료!');
  } catch (x) {
    err.textContent = friendly(x);
    if (path) await sb.storage.from('proofs').remove([path]);
  }
  btn.disabled = false; btn.textContent = '인증 올리기';
});

/* ---------- 같이 운동하기 (가이드·박자·친구 영상·녹화) ---------- */
const SK = '#f3c7a1', NV = '#1b2a6b', DK = '#141a33', FR = '#ff4d2e';
const faceSvg = (cx, cy) => `<circle cx="${cx}" cy="${cy}" r="16" fill="${SK}"></circle><rect x="${cx - 17}" y="${cy - 11}" width="34" height="5" rx="2.5" fill="${FR}"></rect><circle cx="${cx - 6}" cy="${cy + 2}" r="2" fill="${DK}"></circle><circle cx="${cx + 6}" cy="${cy + 2}" r="2" fill="${DK}"></circle><path d="M${cx - 5} ${cy + 8} q5 4 10 0" stroke="${DK}" stroke-width="2" fill="none" stroke-linecap="round"></path>`;
const GUIDES = {
  push: { tip: '허리를 일자로, 가슴이 바닥 가까이 내려가요', svg: `<svg viewBox="0 0 200 150" aria-hidden="true"><line x1="20" y1="128" x2="186" y2="128" stroke="#d9d4c8" stroke-width="4" stroke-linecap="round"></line><line class="pu-arm" x1="64" y1="90" x2="64" y2="126" stroke="${SK}" stroke-width="7" stroke-linecap="round"></line><g class="pu-body"><path d="M52 86 L168 118" stroke="${NV}" stroke-width="16" stroke-linecap="round"></path><circle cx="38" cy="80" r="13" fill="${SK}"></circle><rect x="26" y="70" width="25" height="5" rx="2.5" fill="${FR}"></rect><circle cx="33" cy="81" r="2" fill="${DK}"></circle></g></svg>` },
  squat: { tip: '무릎은 발끝 방향, 엉덩이를 뒤로 빼요', svg: `<svg viewBox="0 0 200 150" aria-hidden="true"><line x1="40" y1="140" x2="160" y2="140" stroke="#d9d4c8" stroke-width="4" stroke-linecap="round"></line><g class="sq-legs"><rect x="86" y="104" width="11" height="36" rx="5" fill="${DK}"></rect><rect x="103" y="104" width="11" height="36" rx="5" fill="${DK}"></rect></g><g class="sq-up"><rect x="80" y="70" width="40" height="38" rx="14" fill="${NV}"></rect><rect x="68" y="78" width="64" height="9" rx="4.5" fill="${SK}"></rect>${faceSvg(100, 52)}</g></svg>` },
  pull: { tip: '반동 없이, 턱이 바 위로 올라가게', svg: `<svg viewBox="0 0 200 150" aria-hidden="true"><line x1="40" y1="18" x2="160" y2="18" stroke="#6b7088" stroke-width="6" stroke-linecap="round"></line><g class="pl-arms"><line x1="86" y1="20" x2="86" y2="94" stroke="${SK}" stroke-width="7" stroke-linecap="round"></line><line x1="114" y1="20" x2="114" y2="94" stroke="${SK}" stroke-width="7" stroke-linecap="round"></line></g><g class="pl-body"><rect x="83" y="88" width="34" height="34" rx="12" fill="${NV}"></rect><rect x="88" y="120" width="10" height="22" rx="5" fill="${DK}"></rect><rect x="102" y="120" width="10" height="22" rx="5" fill="${DK}"></rect>${faceSvg(100, 74)}</g></svg>` },
  rope: { tip: '발끝으로 가볍게, 손목으로 돌려요', svg: `<svg viewBox="0 0 200 150" aria-hidden="true"><line x1="40" y1="142" x2="160" y2="142" stroke="#d9d4c8" stroke-width="4" stroke-linecap="round"></line><ellipse class="rp-rope" cx="100" cy="84" rx="52" ry="58" stroke="${FR}" stroke-width="3" fill="none"></ellipse><g class="rp-body"><rect x="82" y="66" width="36" height="36" rx="13" fill="${NV}"></rect><rect x="74" y="74" width="10" height="24" rx="5" fill="${SK}"></rect><rect x="116" y="74" width="10" height="24" rx="5" fill="${SK}"></rect><rect x="88" y="100" width="10" height="30" rx="5" fill="${DK}"></rect><rect x="102" y="100" width="10" height="30" rx="5" fill="${DK}"></rect>${faceSvg(100, 48)}</g></svg>` },
  bob: { tip: '자세를 지키며 박자에 맞춰 해요', svg: `<svg viewBox="0 0 200 150" aria-hidden="true"><line x1="40" y1="142" x2="160" y2="142" stroke="#d9d4c8" stroke-width="4" stroke-linecap="round"></line><g class="bb"><rect x="82" y="66" width="36" height="40" rx="13" fill="${NV}"></rect><rect x="74" y="72" width="10" height="28" rx="5" fill="${SK}"></rect><rect x="116" y="72" width="10" height="28" rx="5" fill="${SK}"></rect><rect x="88" y="104" width="10" height="36" rx="5" fill="${DK}"></rect><rect x="102" y="104" width="10" height="36" rx="5" fill="${DK}"></rect>${faceSvg(100, 48)}</g></svg>` }
};
const COUNT_WORDS = ['하나', '둘', '셋', '넷', '다섯', '여섯', '일곱', '여덟', '아홉', '열'];
const W = { on: false };
let actx = null;
function beep(freq, dur = 0.08) {
  try {
    actx ||= new (window.AudioContext || window.webkitAudioContext)();
    const o = actx.createOscillator(), g = actx.createGain();
    o.frequency.value = freq; g.gain.value = 0.15; o.connect(g); g.connect(actx.destination);
    o.start(); o.stop(actx.currentTime + dur);
  } catch (_) { /* 소리 없이 계속 */ }
}
function speak(t) {
  if (!$('#wVoice').checked || !window.speechSynthesis) return;
  try { speechSynthesis.cancel(); const u = new SpeechSynthesisUtterance(t); u.lang = 'ko-KR'; u.rate = 1.15; speechSynthesis.speak(u); } catch (_) { /* 무시 */ }
}
const mmss = s => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
function wDraw() {
  const timed = W.unit === '분' || W.unit === '초';
  $('#wNow').textContent = timed ? mmss(W.n) : W.n;
  $('#wGoal').textContent = timed ? `/ ${mmss(W.goal)}` : `/ ${W.goal}${W.unit}`;
}
function openWorkout(o) {
  closeWorkout();
  const info = o.info, timed = info.unit === '분' || info.unit === '초';
  Object.assign(W, { on: true, ex: o.ex, info, unit: info.unit, insp: o.insp || null, fromSheet: !!o.fromSheet, friend: o.friend || null,
    goal: timed ? Math.max(5, Math.round(num(o.goal || (info.unit === '분' ? 1 : 30)) * (info.unit === '분' ? 60 : 1))) : Math.max(1, Math.round(num(o.goal || 10))),
    n: 0, per: 2, running: false, done: false, blob: null, mime: '', chunks: [], rec: null, stream: null });
  if (timed) W.per = 1;
  $('#wT').textContent = o.friend ? `${o.friendName}님 영상이랑 같이하기` : `${info.name} 가이드와 같이하기`;
  const g = GUIDES[o.ex] || GUIDES.bob;
  $('#wHint').textContent = o.friend ? '친구 영상은 소리 없이 반복 재생돼요. 박자 소리에 맞춰 같이 해요.' : g.tip;
  $('#wGuide').className = `wguide paused g-${GUIDES[o.ex] ? o.ex : 'bob'}`;
  $('#wGuide').innerHTML = o.friend ? `<video src="${esc(o.friend)}" loop muted playsinline preload="auto"></video>` : g.svg;
  show($('#wTempo'), !timed);
  for (const b of document.querySelectorAll('#wTempo button')) b.classList.toggle('on', b.dataset.tempo === '2');
  $('#wRec').checked = false; $('#wRec').disabled = !(navigator.mediaDevices && window.MediaRecorder);
  $('#wRecL').textContent = $('#wRec').disabled ? '이 브라우저에서는 녹화를 할 수 없어요' : `내 모습 찍어서 바로 인증하기 (처음 ${MAX_VIDEO_SEC}초 녹화, 올리기 전까지 폰 밖으로 안 나가요)`;
  $('#wMsg').textContent = ''; $('#wStart').textContent = '시작'; show($('#wStart'), true); show($('#wDone'), false);
  wDraw();
  $('#wsheet').classList.add('open');
}
function wStopTimers() { clearTimeout(W.t); clearTimeout(W.half); }
function wLoop() {
  const per = W.per * 1000, timed = W.unit === '분' || W.unit === '초';
  if (!timed) W.half = setTimeout(() => beep(440), per / 2);
  W.t = setTimeout(() => {
    if (!W.running) return;
    W.n++;
    if (timed) { const left = W.goal - W.n; beep(left % 10 === 0 ? 880 : 520, 0.05); if (left > 0 && left % 10 === 0) speak(`${left}초 남았어요`); }
    else { beep(880); speak(W.n <= 10 ? COUNT_WORDS[W.n - 1] : String(W.n)); }
    wDraw();
    if (W.n >= W.goal) wFinish(); else wLoop();
  }, per);
}
async function startRec() {
  const stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'user', width: { ideal: 720 }, height: { ideal: 1280 } }, audio: false });
  W.stream = stream;
  const v = $('#wCam'); v.srcObject = stream; show(v, true); await v.play().catch(() => {});
  const type = ['video/mp4', 'video/webm;codecs=vp8', 'video/webm'].find(t => MediaRecorder.isTypeSupported && MediaRecorder.isTypeSupported(t));
  if (!type) throw new Error('이 휴대폰에서는 녹화가 안 돼요');
  W.mime = type.split(';')[0]; W.chunks = [];
  const r = new MediaRecorder(stream, { mimeType: type, videoBitsPerSecond: 2500000 });
  r.ondataavailable = e => { if (e.data && e.data.size) W.chunks.push(e.data); };
  r.start(1000); W.rec = r;
  W.recStop = setTimeout(() => { stopRec(); $('#wMsg').textContent = `녹화는 ${MAX_VIDEO_SEC}초까지만 해요. 운동은 계속하세요!`; }, MAX_VIDEO_SEC * 1000 - 500);
}
function stopRec() {
  return new Promise(res => {
    clearTimeout(W.recStop);
    const r = W.rec;
    if (!r || r.state === 'inactive') { res(); return; }
    r.onstop = () => { if (W.chunks.length) W.blob = new Blob(W.chunks, { type: W.mime }); W.rec = null; res(); };
    r.stop();
  });
}
function stopCam() {
  if (W.stream) for (const t of W.stream.getTracks()) t.stop();
  W.stream = null; const v = $('#wCam'); v.srcObject = null; show(v, false);
}
async function wStart() {
  if (W.done) return;
  if (W.running) { W.running = false; wStopTimers(); $('#wGuide').classList.add('paused'); $('#wGuide').querySelector('video')?.pause(); $('#wStart').textContent = '계속'; return; }
  try { actx ||= new (window.AudioContext || window.webkitAudioContext)(); await actx.resume(); } catch (_) { /* 무시 */ }
  if ($('#wRec').checked && !W.rec && !W.blob) {
    try { await startRec(); $('#wRec').disabled = true; }
    catch (x) { $('#wRec').checked = false; stopCam(); $('#wMsg').textContent = '카메라를 쓸 수 없어서 녹화 없이 진행해요. (' + friendly(x) + ')'; }
  }
  $('#wGuide').style.setProperty('--dur', W.per + 's');
  $('#wGuide').classList.remove('paused');
  const fv = $('#wGuide').querySelector('video'); if (fv) fv.play().catch(() => {});
  W.running = true; $('#wStart').textContent = '일시정지';
  if (!W.n) speak('시작');
  wLoop();
}
async function wFinish() {
  W.running = false; W.done = true; wStopTimers();
  $('#wGuide').classList.add('paused'); $('#wGuide').querySelector('video')?.pause();
  await stopRec(); stopCam();
  beep(1200, 0.25); speak('완료! 수고했어요');
  const amt = wAmount();
  show($('#wStart'), false); show($('#wDone'), true);
  $('#wDone').textContent = W.blob ? `녹화 영상으로 인증하기 (${fmtU(amt, W.unit)})` : `인증하러 가기 (${fmtU(amt, W.unit)})`;
}
const wAmount = () => W.unit === '분' ? Math.round(W.n / 6) / 10 : W.n;
function closeWorkout() {
  if (!W.on) return;
  W.running = false; wStopTimers();
  if (W.rec) { try { W.rec.onstop = null; W.rec.stop(); } catch (_) { /* 무시 */ } W.rec = null; }
  clearTimeout(W.recStop); stopCam();
  try { window.speechSynthesis?.cancel(); } catch (_) { /* 무시 */ }
  $('#wGuide').innerHTML = '';
  $('#wsheet').classList.remove('open');
  W.on = false;
}
function attachRecording(blob, mime) {
  const ext = mime.includes('mp4') ? 'mp4' : 'webm';
  file = { f: new File([blob], `together-${Date.now()}.${ext}`, { type: mime }), kind: 'video' };
  const u = URL.createObjectURL(blob);
  $('#prev').innerHTML = `<video src="${u}" controls playsinline muted></video>`;
  $('#err').textContent = '';
}
$('#wTempo').addEventListener('click', e => {
  const b = e.target.closest('[data-tempo]'); if (!b) return;
  W.per = +b.dataset.tempo;
  for (const x of document.querySelectorAll('#wTempo button')) x.classList.toggle('on', x === b);
  $('#wGuide').style.setProperty('--dur', W.per + 's');
});
$('#wStart').addEventListener('click', wStart);
$('#wStop').addEventListener('click', () => { if (W.n > 0 && !W.done) wFinish(); });
$('#wClose').addEventListener('click', () => { const back = W.fromSheet; closeWorkout(); if (back) $('#sheet').classList.add('open'); });
$('#wDone').addEventListener('click', () => {
  const amt = wAmount(), blob = W.blob, mime = W.mime, back = W.fromSheet, ex = W.ex, insp = W.insp, name = W.info.name;
  closeWorkout();
  if (back) $('#sheet').classList.add('open');
  else openSheet(ex, amt, `${name} ${fmtU(amt, W.unit)} 같이하기 완료! 인증을 올려요.`, insp);
  $('#amt').value = amt;
  if (blob) attachRecording(blob, mime);
});
$('#guideBtn').addEventListener('click', () => {
  const e = curInfo();
  if (isCustom() && !EX_NAME_RE.test(e.name)) { $('#err').textContent = '종목 이름을 먼저 써 주세요.'; return; }
  $('#sheet').classList.remove('open');
  openWorkout({ ex: isCustom() ? '__custom' : cur, info: e, goal: parseFloat($('#amt').value) || null, insp: inspired, fromSheet: true });
});

/* ---------- 카메라로 개수 세기 (MediaPipe Pose, 휴대폰 안에서만 분석) ---------- */
const MP_VER = '1.3.0';
const MP_WASM = `https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@${MP_VER}/wasm`;
const MP_MODEL = 'https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task';
let camRes = null, poseP = null;
const TL_OK = () => !!(window.Timelapse && window.MediaRecorder && window.createImageBitmap && HTMLCanvasElement.prototype.captureStream);
const C = { on: false };
const BONES = [[11, 13], [13, 15], [12, 14], [14, 16], [11, 12], [11, 23], [12, 24], [23, 24], [23, 25], [25, 27], [24, 26], [26, 28]];
function loadPose() {
  poseP ||= (async () => {
    const { FilesetResolver, PoseLandmarker } = await import(`https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@${MP_VER}/vision_bundle.mjs`);
    const vision = await FilesetResolver.forVisionTasks(MP_WASM);
    const opt = d => ({ baseOptions: { modelAssetPath: MP_MODEL, delegate: d }, runningMode: 'VIDEO', numPoses: 1 });
    try { return await PoseLandmarker.createFromOptions(vision, opt('GPU')); }
    catch (_) { return await PoseLandmarker.createFromOptions(vision, opt('CPU')); }
  })();
  poseP.catch(() => { poseP = null; });
  return poseP;
}
function camDraw(pts) {
  const v = $('#camVid'), cv = $('#camCv');
  if (cv.width !== v.videoWidth) { cv.width = v.videoWidth; cv.height = v.videoHeight; }
  const g = cv.getContext('2d'); if (!g) return; g.clearRect(0, 0, cv.width, cv.height);
  if (!pts) return;
  g.lineWidth = Math.max(3, cv.width / 120); g.strokeStyle = C.st && C.st.ok ? '#3ddc84' : 'rgba(255,255,255,.55)'; g.lineCap = 'round';
  for (const [a, b] of BONES) {
    const p = pts[a], q = pts[b]; if ((p.visibility ?? 1) < 0.5 || (q.visibility ?? 1) < 0.5) continue;
    g.beginPath(); g.moveTo(p.x * cv.width, p.y * cv.height); g.lineTo(q.x * cv.width, q.y * cv.height); g.stroke();
  }
}
function camLoop() {
  if (!C.running) return;
  const v = $('#camVid');
  if (v.readyState >= 2 && v.currentTime !== C.lastT) {
    C.lastT = v.currentTime;
    if (C.st) {
      let pts = null;
      try { pts = C.pose.detectForVideo(v, performance.now()).landmarks?.[0] || null; } catch (_) { /* 한 장 건너뜀 */ }
      const before = C.st.count;
      C.st.update(pts, performance.now(), v.videoWidth, v.videoHeight);
      camDraw(pts);
      if (C.st.count > before) {
        $('#camN').textContent = C.st.count; beep(880);
        speak(C.st.count <= 10 ? COUNT_WORDS[C.st.count - 1] : String(C.st.count));
        if (C.cir && C.st.count >= C.cir.plan[C.cir.i].goal) cirNext();
      }
      if (C.running) $('#camMsg').textContent = C.st.ok ? '좋아요! 그대로 계속하세요' : C.st.hint;
    } else {
      camDraw(null);
      $('#camMsg').textContent = `카메라가 못 세는 종목이에요. ${C.cir ? C.cir.plan[C.cir.i].goal : ''}${C.info.unit} 다 하면 "다음 종목"을 눌러 주세요`;
    }
    if (C.tl && !C.grab && C.tl.due(performance.now())) tlGrab(v);
  }
  C.raf = requestAnimationFrame(camLoop);
}
// 타임랩스용 장면 한 장: 작게 줄이고 그 순간 센 개수를 같이 그려 둠
function tlGrab(v) {
  const t = performance.now(), n = C.st ? C.st.count : '', tl = C.tl, nm = C.cir ? C.info.name : '';
  try {
    const w = Math.min(540, v.videoWidth), h = Math.round(v.videoHeight * w / v.videoWidth);
    const c = document.createElement('canvas'); c.width = w; c.height = h;
    const g = c.getContext('2d'); if (!g) return;
    g.drawImage(v, 0, 0, w, h);
    const fs = Math.round(w / 7);
    g.font = `800 ${fs}px system-ui, sans-serif`; g.textAlign = 'right'; g.textBaseline = 'bottom';
    g.lineWidth = fs / 8; g.strokeStyle = 'rgba(0,0,0,.6)'; g.strokeText(String(n), w - fs / 3, h - fs / 3);
    g.fillStyle = '#fff'; g.fillText(String(n), w - fs / 3, h - fs / 3);
    if (nm) {
      const f2 = Math.round(fs / 2.6), y2 = h - fs / 3 - (n === '' ? 0 : fs * 1.02);
      g.font = `800 ${f2}px system-ui, sans-serif`; g.lineWidth = f2 / 6;
      g.strokeText(nm, w - fs / 3, y2); g.fillText(nm, w - fs / 3, y2);
    }
    C.grab = true;
    c.toBlob(b => { C.grab = false; if (b && C.tl === tl) tl.add(t, b); }, 'image/jpeg', 0.7);
  } catch (_) { C.grab = false; }
}
// 모은 장면 → 타임랩스 영상. 위쪽에 'N배속 · 카메라가 셈 N회' 띠를 넣음
async function tlBuild() {
  const tl = C.tl, sp = tl.speed();
  const top = C.cir ? `🔁 서킷 · ${sp}배속` : `${sp}배속 · 📷 카메라가 셈 ${C.st.count}${C.info.unit}`;
  const sub = C.cir ? C.cir.done.filter(x => x.n > 0).map(x => `${exName(x.ex)} ${fmt(x.n, x.ex)}`).join(' · ') : '';
  return Timelapse.build(tl.frames, {
    label: (g, cv) => {
      const fs = Math.round(cv.width / 20);
      g.fillStyle = 'rgba(0,0,0,.55)'; g.fillRect(0, 0, cv.width, sub ? fs * 3.3 : fs * 2);
      g.font = `700 ${fs}px system-ui, sans-serif`; g.fillStyle = '#fff'; g.textAlign = 'left'; g.textBaseline = 'middle';
      g.fillText(top, fs / 2, fs);
      g.textAlign = 'right'; g.fillStyle = '#ff7a45'; g.fillText('맞땀', cv.width - fs / 2, fs);
      if (sub) { g.font = `600 ${Math.round(fs * 0.72)}px system-ui, sans-serif`; g.fillStyle = '#fff'; g.textAlign = 'left'; g.fillText(sub, fs / 2, fs * 2.35, cv.width - fs); }
    },
    progress: p => { if (C.on) $('#camMsg').textContent = `타임랩스 만드는 중… ${Math.round(p * 100)}%`; },
  });
}
const camCounter = ex => (window.RepCount && RepCount.KINDS.includes(ex) ? RepCount.create(ex) : null);
const cirTitle = () => { const c = C.cir, s = c.plan[c.i]; return `🔁 서킷 ${c.i + 1}/${c.plan.length} · ${exName(s.ex)} 목표 ${fmt(s.goal, s.ex)}`; };
// 서킷: 지금 종목을 기록하고 다음 종목으로 (마지막이면 끝내기)
function cirSeg() { const s = C.cir.plan[C.cir.i]; return { ex: s.ex, n: C.st ? C.st.count : s.goal, cam: !!C.st && C.st.count > 0, counted: !!C.st }; }
function cirNext() {
  if (!C.cir || !C.running) return;
  C.cir.done.push(cirSeg());
  if (C.cir.i >= C.cir.plan.length - 1) { camFinish(); return; }
  C.cir.i++;
  const s = C.cir.plan[C.cir.i];
  Object.assign(C, { ex: s.ex, info: EX[s.ex], st: camCounter(s.ex) });
  $('#camN').textContent = C.st ? '0' : '–'; $('#camT').textContent = cirTitle();
  beep(660, 0.2); speak(`다음, ${C.info.name} ${fmt(s.goal, s.ex)}`);
}
function openCam(ex, plan) {
  closeCam();
  const cir = Array.isArray(plan) && plan.length >= 2 ? { plan, i: 0, done: [] } : null;
  if (cir) ex = plan[0].ex;
  const info = EX[ex];
  Object.assign(C, { on: true, ex, info, running: false, st: camCounter(ex), cir, stream: null, rec: null, chunks: [], blob: null, mime: '', snap: null, lastT: -1, tl: null, grab: false, building: false });
  $('#camT').textContent = cir ? cirTitle() : `${info.name} — 카메라가 세어 줘요`;
  $('#camN').textContent = C.st ? '0' : '–'; $('#camMsg').textContent = ''; show($('#camNext'), false);
  $('#camRec').checked = !!window.MediaRecorder; $('#camRec').disabled = !window.MediaRecorder;
  $('#camRecL').textContent = TL_OK() ? '타임랩스 영상으로 인증하기 (길게 해도 15초 안쪽으로 줄여요, 올리기 전까진 폰 밖으로 안 나가요)'
    : window.MediaRecorder ? `찍은 영상으로 바로 인증하기 (처음 ${MAX_VIDEO_SEC}초, 올리기 전까진 폰 밖으로 안 나가요)` : '이 브라우저는 녹화가 안 돼서 마지막 장면 사진으로 인증해요';
  $('#camGo').textContent = '카메라 켜기'; $('#camGo').disabled = false; show($('#camGo'), true); show($('#camDone'), false);
  $('#sheet').classList.remove('open');
  $('#camsheet').classList.add('open');
}
async function camStart() {
  if (C.running) { camFinish(); return; }
  if (!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia)) { $('#camMsg').textContent = '이 브라우저에서는 카메라를 쓸 수 없어요.'; return; }
  const b = $('#camGo'); b.disabled = true; b.textContent = '준비 중…';
  try { actx ||= new (window.AudioContext || window.webkitAudioContext)(); await actx.resume(); } catch (_) { /* 소리 없이 */ }
  try {
    $('#camMsg').textContent = '동작 인식 준비 중… (처음 한 번은 몇 초 걸려요)';
    const [pose, stream] = await Promise.all([loadPose(), navigator.mediaDevices.getUserMedia({ video: { facingMode: 'user', width: { ideal: 720 }, height: { ideal: 960 } }, audio: false })]);
    if (!C.on) { for (const t of stream.getTracks()) t.stop(); return; }
    C.pose = pose; C.stream = stream;
    const v = $('#camVid'); v.srcObject = stream; await v.play().catch(() => {});
    if ($('#camRec').checked && TL_OK()) C.tl = Timelapse.picker({ every: 200, maxFrames: 450 });
    else if ($('#camRec').checked && window.MediaRecorder) {
      const type = ['video/mp4', 'video/webm;codecs=vp8', 'video/webm'].find(t => MediaRecorder.isTypeSupported && MediaRecorder.isTypeSupported(t));
      if (type) {
        C.mime = type.split(';')[0];
        const r = new MediaRecorder(stream, { mimeType: type, videoBitsPerSecond: 2500000 });
        r.ondataavailable = e => { if (e.data && e.data.size) C.chunks.push(e.data); };
        r.start(1000); C.rec = r;
        C.recStop = setTimeout(() => camStopRec(), MAX_VIDEO_SEC * 1000 - 500);
      }
    }
    $('#camRec').disabled = true;
    C.running = true; b.disabled = false; b.textContent = '끝내기';
    show($('#camNext'), !!C.cir);
    speak(C.cir ? `시작, ${C.info.name} ${fmt(C.cir.plan[0].goal, C.ex)}` : '시작');
    camLoop();
  } catch (x) {
    b.disabled = false; b.textContent = '다시 시도';
    $('#camMsg').textContent = (x && x.name === 'NotAllowedError') ? '카메라 사용을 허용해야 셀 수 있어요. 휴대폰 설정에서 카메라를 허용해 주세요.' : '카메라나 동작 인식을 켜지 못했어요. (' + friendly(x) + ')';
    camStopStream();
  }
}
function camStopRec() {
  return new Promise(res => {
    clearTimeout(C.recStop);
    const r = C.rec;
    if (!r || r.state === 'inactive') { res(); return; }
    r.onstop = () => { if (C.chunks.length) C.blob = new Blob(C.chunks, { type: C.mime }); C.rec = null; res(); };
    r.stop();
  });
}
function camStopStream() {
  if (C.stream) for (const t of C.stream.getTracks()) t.stop();
  C.stream = null; $('#camVid').srcObject = null;
}
async function camSnap() {
  try {
    const v = $('#camVid'); if (!v.videoWidth) return null;
    const c = document.createElement('canvas'); c.width = v.videoWidth; c.height = v.videoHeight;
    c.getContext('2d').drawImage(v, 0, 0);
    return await new Promise(r => c.toBlob(r, 'image/jpeg', 0.85));
  } catch (_) { return null; }
}
async function camFinish() {
  if (C.cir && C.running && C.cir.done.length <= C.cir.i) C.cir.done.push(cirSeg());
  C.running = false; cancelAnimationFrame(C.raf); show($('#camNext'), false);
  if (!C.blob) C.snap = await camSnap();
  await camStopRec(); camStopStream();
  const n = C.cir ? C.cir.done.filter(x => x.n > 0).length : C.st.count;
  beep(1200, 0.25);
  show($('#camGo'), false);
  if (C.tl && (C.cir ? n >= 2 : n > 0) && C.tl.frames.length >= 2) {
    C.building = true;
    try { const r = await tlBuild(); if (C.on && r.blob.size) { C.blob = r.blob; C.mime = r.mime; } }
    catch (_) { /* 못 만들면 마지막 장면 사진으로 */ }
    C.building = false;
    if (!C.on) return;
  }
  if (C.cir) {
    if (n >= 2) { speak('서킷 완료! 수고했어요'); show($('#camDone'), true); $('#camDone').textContent = `서킷 ${n}종목 올리러 가기`; $('#camMsg').textContent = ''; }
    else $('#camMsg').textContent = '서킷은 두 종목 이상 해야 올릴 수 있어요. 닫고 다시 시도해 주세요.';
  } else if (n > 0) { speak(`${n}개 완료! 수고했어요`); show($('#camDone'), true); $('#camDone').textContent = `${n}${C.info.unit}로 인증하러 가기`; $('#camMsg').textContent = ''; }
  else { $('#camMsg').textContent = '아직 센 개수가 없어요. 닫고 다시 시도해 주세요.'; }
}
function closeCam() {
  if (!C.on) return;
  C.running = false; cancelAnimationFrame(C.raf);
  if (C.rec) { try { C.rec.onstop = null; C.rec.stop(); } catch (_) { /* 무시 */ } C.rec = null; }
  clearTimeout(C.recStop); camStopStream(); show($('#camNext'), false);
  try { $('#camCv').getContext('2d')?.clearRect(0, 0, $('#camCv').width, $('#camCv').height); } catch (_) { /* 무시 */ }
  $('#camsheet').classList.remove('open');
  C.on = false;
}
$('#camBtn').addEventListener('click', () => openCam(cur));
$('#camGo').addEventListener('click', camStart);
$('#camClose').addEventListener('click', () => { const cir = !!C.cir; closeCam(); $(cir ? '#cirsheet' : '#sheet').classList.add('open'); });
$('#camNext').addEventListener('click', () => cirNext());
$('#camDone').addEventListener('click', () => {
  if (C.cir) {
    const parts = C.cir.done.filter(x => x.n > 0), blob = C.blob, mime = C.mime, snap = C.snap;
    closeCam(); openCirPost(blob, mime, snap, parts); return;
  }
  const n = C.st.count, ex = C.ex, blob = C.blob, mime = C.mime, snap = C.snap;
  closeCam();
  $('#sheet').classList.add('open');
  pick(ex); $('#amt').value = n;
  camRes = { ex, n };
  if (blob) attachRecording(blob, mime);
  else if (snap) {
    file = { f: new File([snap], `camera-${Date.now()}.jpg`, { type: 'image/jpeg' }), kind: 'image' };
    $('#prev').innerHTML = `<img src="${URL.createObjectURL(snap)}" alt="마지막 장면">`;
  }
  $('#shHint').textContent = `카메라가 ${n}${EX[ex].unit} 셌어요. "📷 카메라가 셈" 표시가 붙어요.`;
});

/* ---------- 서킷: 입장한 뒤 여러 종목을 이어서 한 번에 (개수는 모두 기록으로) ---------- */
const CIR_KEY = 'matttam_circuit';
let cirPlan = [], cirPost = null;
const cirExOk = k => EX[k] && !EX[k].track;
function renderCirRows() {
  $('#cirRows').innerHTML = cirPlan.map((x, i) => `<div class="cirrow"><span class="cirn">${i + 1}</span>
    <select data-ci="${i}" aria-label="${i + 1}번째 종목">${EX_ORDER.filter(cirExOk).map(k => `<option value="${esc(k)}"${k === x.ex ? ' selected' : ''}>${esc(exName(k))}${RepCount.KINDS.includes(k) ? ' 📷' : ''}</option>`).join('')}</select>
    <input type="number" inputmode="decimal" min="1" data-cg="${i}" value="${esc(String(x.goal))}" aria-label="${i + 1}번째 목표"><span class="unit">${esc(EX[x.ex].unit)}</span>
    ${cirPlan.length > 2 ? `<button type="button" class="link cirx" data-cx="${i}" aria-label="${i + 1}번째 종목 빼기">✕</button>` : '<span class="cirx"></span>'}</div>`).join('');
  show($('#cirAdd'), cirPlan.length < 8);
}
function openCirPlan() {
  let saved = [];
  try { saved = JSON.parse(localStorage.getItem(CIR_KEY) || '[]'); } catch (_) { /* 무시 */ }
  cirPlan = (Array.isArray(saved) ? saved : []).filter(x => x && cirExOk(x.ex) && num(x.goal) > 0).slice(0, 8);
  if (cirPlan.length < 2) cirPlan = [{ ex: 'push', goal: 30 }, { ex: 'squat', goal: 20 }].filter(x => cirExOk(x.ex));
  $('#cirErr').textContent = '';
  renderCirRows();
  $('#sheet').classList.remove('open');
  $('#cirsheet').classList.add('open');
}
$('#cirBtn').addEventListener('click', openCirPlan);
$('#cirRows').addEventListener('change', e => {
  const sel = e.target.closest('[data-ci]'); if (sel) { cirPlan[+sel.dataset.ci].ex = sel.value; renderCirRows(); }
});
$('#cirRows').addEventListener('input', e => {
  const g = e.target.closest('[data-cg]'); if (g) cirPlan[+g.dataset.cg].goal = parseFloat(g.value) || 0;
});
$('#cirRows').addEventListener('click', e => {
  const x = e.target.closest('[data-cx]'); if (x && cirPlan.length > 2) { cirPlan.splice(+x.dataset.cx, 1); renderCirRows(); }
});
$('#cirAdd').addEventListener('click', () => {
  if (cirPlan.length >= 8) return;
  const used = new Set(cirPlan.map(x => x.ex));
  cirPlan.push({ ex: EX_ORDER.filter(cirExOk).find(k => !used.has(k)) || cirPlan[0].ex, goal: 20 });
  renderCirRows();
});
$('#cirClose').addEventListener('click', () => { $('#cirsheet').classList.remove('open'); $('#sheet').classList.add('open'); });
$('#cirGo').addEventListener('click', () => {
  if (!status.entered) { $('#cirErr').textContent = '서킷은 오늘 입장한 뒤에 할 수 있어요.'; return; }
  if (cirPlan.length < 2) { $('#cirErr').textContent = '두 종목 이상 넣어 주세요.'; return; }
  if (cirPlan.some(x => !(num(x.goal) > 0))) { $('#cirErr').textContent = '종목마다 목표를 1 이상 적어 주세요.'; return; }
  try { localStorage.setItem(CIR_KEY, JSON.stringify(cirPlan)); } catch (_) { /* 무시 */ }
  $('#cirsheet').classList.remove('open');
  openCam(cirPlan[0].ex, cirPlan.map(x => ({ ex: x.ex, goal: num(x.goal) })));
});
function openCirPost(blob, mime, snap, parts) {
  let f = null;
  if (blob) f = { f: new File([blob], `circuit-${Date.now()}.${mime.includes('mp4') ? 'mp4' : 'webm'}`, { type: mime }), kind: 'video' };
  else if (snap) f = { f: new File([snap], `circuit-${Date.now()}.jpg`, { type: 'image/jpeg' }), kind: 'image' };
  cirPost = { file: f, parts };
  const u = f ? URL.createObjectURL(f.f) : '';
  $('#cpPrev').innerHTML = !f ? '<p class="hint">영상이 없어요. 닫고 다시 찍어 주세요.</p>' : f.kind === 'video' ? `<video src="${u}" controls playsinline muted></video>` : `<img src="${u}" alt="마지막 장면">`;
  $('#cpRows').innerHTML = parts.map((x, i) => `<div class="cprow"><b>${i + 1}. ${esc(exName(x.ex))}</b>
    <input type="number" inputmode="decimal" min="0" data-cpn="${i}" value="${esc(String(x.n))}" aria-label="${esc(exName(x.ex))} 개수"><span class="unit">${esc(EX[x.ex].unit)}</span>
    <small>${x.cam ? `📷 카메라가 셈 ${x.n}` : '직접 입력'}</small></div>`).join('');
  $('#cpCap').value = ''; $('#cpErr').textContent = ''; $('#cpGo').disabled = false; $('#cpGo').textContent = '서킷 올리기';
  $('#cpsheet').classList.add('open');
}
$('#cpClose').addEventListener('click', () => { if (window.confirm('찍은 서킷을 올리지 않고 닫을까요?')) { cirPost = null; $('#cpsheet').classList.remove('open'); } });
$('#cpGo').addEventListener('click', async () => {
  const err = $('#cpErr'), cp = cirPost; if (!cp) return;
  const parts = cp.parts.map((x, i) => {
    const a = parseFloat($(`#cpRows [data-cpn="${i}"]`).value);
    return { exercise: x.ex, amount: a, cam: !!(x.cam && a <= x.n) };
  }).filter(x => x.amount > 0);
  if (parts.length < 2) { err.textContent = '두 종목 이상 개수가 있어야 서킷으로 올릴 수 있어요.'; return; }
  if (!cp.file) { err.textContent = '영상이 없어요. 닫고 다시 찍어 주세요.'; return; }
  const btn = $('#cpGo'); btn.disabled = true; btn.textContent = '올리는 중…';
  let path = null;
  try {
    const up = cp.file.kind === 'image' ? await shrinkImage(cp.file.f) : { blob: cp.file.f, type: cp.file.f.type || 'video/mp4', ext: cp.file.f.name.split('.').pop() };
    if (up.blob.size > MAX_FILE) throw new Error('파일이 너무 커요 (최대 20MB).');
    path = `${me.id}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${up.ext}`;
    unwrap(await sb.storage.from('proofs').upload(path, up.blob, { contentType: up.type, upsert: false }));
    unwrap(await sb.rpc('post_circuit', { p_media_path: path, p_media_type: cp.file.kind, p_caption: $('#cpCap').value.trim() || null, p_parts: parts }));
    path = null; cirPost = null;
    $('#cpsheet').classList.remove('open');
    await loadAll();
    window.scrollTo({ top: 0, behavior: 'smooth' });
    toast(`서킷 인증 완료! ${parts.length}종목 개수가 모두 기록에 쌓였어요`);
  } catch (x) {
    err.textContent = friendly(x);
    if (path) await sb.storage.from('proofs').remove([path]).catch(() => {});
  } finally { btn.disabled = false; btn.textContent = '서킷 올리기'; }
});

/* ---------- 인스타 스토리 공유 카드 ---------- */
let storyFile = null;
function loadImg(src) {
  return new Promise(res => {
    const i = new Image(); let done = false; const end = v => { if (!done) { done = true; res(v); } };
    i.crossOrigin = 'anonymous'; i.onload = () => end(i); i.onerror = () => end(null); i.src = src;
    setTimeout(() => end(null), 6000);
  });
}
const toBlobP = c => new Promise(r => c.toBlob(r, 'image/png'));
async function storyBlob(p) {
  if (!window.StoryCard) throw new Error('카드를 만들 수 없어요');
  try { await Promise.all([document.fonts?.load?.('700 100px "Space Grotesk"'), document.fonts?.load?.('900 72px "Noto Sans KR"')]); } catch (_) { /* 기본 글꼴로 */ }
  const info = EX[p.exercise] || { unit: '' };
  const n = num(p.amount);
  const d = { amount: info.unit === 'km' ? Math.round(n * 10) / 10 : Math.round(n), unit: info.unit || '', exercise: exName(p.exercise), cam: !!p.cam, streak: badges ? badges.streak || 0 : 0,
    spread: p.spread || 0, nickname: p.nickname || me?.nickname || '', site: SITE.replace(/^https?:\/\//, '').replace(/\/$/, '') };
  const src = p.media_type === 'image' ? urls[p.media_path]?.url : null;
  const img = src ? await loadImg(src) : null;
  const c = document.createElement('canvas');
  if (img) { try { StoryCard.draw(c, d, img); const b = await toBlobP(c); if (b) return b; } catch (_) { /* 사진 없이 다시 */ } }
  StoryCard.draw(c, d, null);
  const b = await toBlobP(c); if (!b) throw new Error('카드를 만들지 못했어요');
  return b;
}
async function openStory(p) {
  const blob = await storyBlob(p);
  storyFile = new File([blob], `matttam-${p.id}.png`, { type: 'image/png' });
  const u = URL.createObjectURL(blob);
  $('#sImg').src = u; $('#sSave').href = u; $('#sSave').download = storyFile.name;
  const canShare = !!(navigator.canShare && navigator.canShare({ files: [storyFile] }));
  show($('#sShare'), canShare);
  $('#sHint').textContent = canShare ? '"공유하기" → 인스타그램 → 스토리를 고르면 바로 올라가요.' : '이미지를 저장한 뒤 인스타그램 스토리에서 올려 주세요.';
  $('#ssheet').classList.add('open');
}
$('#sShare').addEventListener('click', async () => {
  try { await navigator.share({ files: [storyFile], title: '맞땀' }); }
  catch (x) { if (x && x.name !== 'AbortError') toast('공유가 막혔어요. "이미지 저장"으로 저장해서 올려 주세요', true); }
});
$('#avIn').addEventListener('change', async e => {
  const f = e.target.files && e.target.files[0]; if (!f) return;
  toast('사진 올리는 중…');
  try { await setMyAvatar(f); await loadAvatars([me.id]); toast('프로필 사진을 바꿨어요'); } catch (x) { toast(friendly(x), true); }
  renderProfile(); renderFeed();
});
$('#sClose').addEventListener('click', () => $('#ssheet').classList.remove('open'));
$('#ssheet').addEventListener('click', e => { if (e.target.id === 'ssheet') $('#ssheet').classList.remove('open'); });

/* ---------- 같이하자 초대 ---------- */
let ipost = null; const picked = new Map();
const inviteText = p => `오늘 ${exName(p.exercise)} ${fmt(p.amount, p.exercise)} 같이하자! 24시간 안에 맞땀에서 인증하면 우리 둘 다 땀 포인트 +10이야. 가입하고 내 닉네임 "${me.nickname}"을 알려 줘. ${SITE}`;
function openInvite(p) {
  ipost = p; picked.clear();
  $('#isearch').value = ''; $('#flist').innerHTML = ''; $('#ierr').textContent = '';
  $('#imsg').textContent = inviteText(p);
  $('#isheet').classList.add('open');
}
function closeInv() { $('#isheet').classList.remove('open'); }
$('#icancel').addEventListener('click', closeInv);
$('#isheet').addEventListener('click', e => { if (e.target.id === 'isheet') closeInv(); });
function drawFriends(rows) {
  const sent = new Set((sentMap[ipost.id] || []).map(x => x.to_nickname));
  const all = new Map(picked); for (const r of rows) all.set(r.id, r.nickname);
  $('#flist').innerHTML = [...all].map(([id, n]) => `<label><input type="checkbox" value="${esc(id)}" data-n="${esc(n)}" ${picked.has(id) ? 'checked' : ''} ${sent.has(n) ? 'disabled' : ''}>${esc(n)}${sent.has(n) ? ' (보냄)' : ''}</label>`).join('')
    || '<small class="msg">닉네임을 입력하면 친구가 나와요.</small>';
}
let sTimer;
$('#isearch').addEventListener('input', () => {
  clearTimeout(sTimer);
  const q = $('#isearch').value.trim();
  sTimer = setTimeout(async () => {
    if (!q) { drawFriends([]); return; }
    try {
      const like = q.replace(/[\\%_]/g, m => '\\' + m) + '%';
      drawFriends(unwrap(await sb.from('profiles').select('id,nickname').ilike('nickname', like).neq('id', me.id).limit(8)));
    } catch (x) { $('#ierr').textContent = friendly(x); }
  }, 300);
});
$('#flist').addEventListener('change', e => {
  const i = e.target; if (i.type !== 'checkbox') return;
  i.checked ? picked.set(i.value, i.dataset.n) : picked.delete(i.value);
});
$('#icopy').addEventListener('click', async () => {
  try { await navigator.clipboard.writeText(inviteText(ipost)); $('#ierr').style.color = 'var(--ok)'; $('#ierr').textContent = '복사했어요. 카톡에 붙여 넣으면 돼요.'; }
  catch (_) { $('#ierr').style.color = ''; $('#ierr').textContent = '복사가 막혔어요. 위 문구를 길게 눌러 복사해 주세요.'; }
});
$('#iform').addEventListener('submit', async e => {
  e.preventDefault(); $('#ierr').style.color = '';
  if (!picked.size) { $('#ierr').textContent = '친구를 한 명 이상 골라 주세요.'; return; }
  const btn = $('#isend'); btn.disabled = true;
  try {
    unwrap(await sb.from('invites').insert([...picked.keys()].map(to_user => ({ workout_id: ipost.id, to_user }))));
    toast(`${picked.size}명에게 초대를 보냈어요`); closeInv(); await loadAll();
  } catch (x) { $('#ierr').textContent = friendly(x); }
  btn.disabled = false;
});

/* ---------- 자동 새로고침 ---------- */
const sheetOpen = () => !!document.querySelector('.sheet.open');
setInterval(() => { if (me && !document.hidden && !sheetOpen()) renderInbox(); }, 30000);
setInterval(() => { if (me && !document.hidden && !sheetOpen()) loadAll(); }, 90000);
document.addEventListener('visibilitychange', () => { if (!document.hidden && me && !sheetOpen()) loadAll(); });
})();

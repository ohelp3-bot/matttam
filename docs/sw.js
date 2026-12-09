// 맞땀 서비스 워커: 휴대폰 알림만 담당 (화면 파일은 저장하지 않아서 업데이트가 바로 반영됨)
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
// 업데이트 바로 반영: 맞땀 화면 파일은 열 때마다 서버에 "바뀐 거 있어?"를 먼저 물어봄
// (안 바뀌었으면 서버가 짧게 "그대로"라고만 답해서 빠름. 인터넷이 끊기면 휴대폰에 저장된 파일 사용)
self.addEventListener('fetch', e => {
  const r = e.request;
  if (r.method !== 'GET' || new URL(r.url).origin !== self.location.origin) return;
  const fresh = r.mode === 'navigate'
    ? new Request(r.url, { cache: 'no-cache', credentials: 'same-origin' })
    : new Request(r, { cache: 'no-cache' });
  e.respondWith(fetch(fresh).catch(() => fetch(r)));
});
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || '맞땀', {
    body: d.body || '', icon: 'icon-192.png', badge: 'icon-192.png',
    tag: d.tag || undefined, renotify: !!d.tag, data: { url: d.url || './' }
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = new URL((e.notification.data && e.notification.data.url) || './', self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    for (const w of ws) if (w.url.startsWith(self.registration.scope) && 'focus' in w) return w.focus();
    return self.clients.openWindow(url);
  }));
});

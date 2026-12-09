// 맞땀 알림 보내기 (Supabase Edge Function "push")
// - 처음 실행될 때 보내기용 열쇠(VAPID)를 스스로 만들어 push_config 표에 보관 (사람이 열쇠를 다루지 않음)
// - { "action": "key" } → 앱이 구독할 때 쓰는 공개 열쇠를 돌려줌
// - 그 밖의 호출 → push_queue에서 아직 안 보낸 알림을 최대 100개 보냄 (여러 번 불려도 한 번만 보내짐)
// - 아무나 불러도 안전: 큐에 쌓인 것만 보내고, 큐는 데이터베이스 규칙(트리거)만 채울 수 있음
// - 암호화는 표준(RFC 8291 aes128gcm, RFC 8292 VAPID)을 브라우저 내장 암호 기능으로 직접 구현 (아이폰·안드로이드 공통)
import { createClient } from 'npm:@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const te = new TextEncoder();
export const b64u = (buf: ArrayBuffer | Uint8Array) => {
  const u = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  let s = ''; for (const c of u) s += String.fromCharCode(c);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
export const unb64u = (s: string) => {
  const t = s.replace(/-/g, '+').replace(/_/g, '/'); const p = t + '='.repeat((4 - t.length % 4) % 4);
  return Uint8Array.from(atob(p), c => c.charCodeAt(0));
};
const cat = (...a: Uint8Array[]) => { const o = new Uint8Array(a.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of a) { o.set(x, i); i += x.length; } return o; };
async function hmac(key: Uint8Array, data: Uint8Array) {
  const k = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, data));
}
const pubJwk = (raw: Uint8Array) => ({ kty: 'EC', crv: 'P-256', x: b64u(raw.slice(1, 33)), y: b64u(raw.slice(33, 65)) });

// RFC 8291: 메시지 암호화. 시험할 때만 salt와 보내는 쪽 열쇠를 고정해서 넣을 수 있음
export async function encrypt(plain: Uint8Array, uaPublic: string, authSecret: string,
                              fixed?: { salt: Uint8Array; asPrivate: JsonWebKey; asPublic: Uint8Array }) {
  const uaPub = unb64u(uaPublic), auth = unb64u(authSecret);
  let asPriv: CryptoKey, asPub: Uint8Array;
  if (fixed) {
    asPriv = await crypto.subtle.importKey('jwk', fixed.asPrivate, { name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
    asPub = fixed.asPublic;
  } else {
    const kp = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
    asPriv = kp.privateKey; asPub = new Uint8Array(await crypto.subtle.exportKey('raw', kp.publicKey));
  }
  const salt = fixed?.salt ?? crypto.getRandomValues(new Uint8Array(16));
  const uaKey = await crypto.subtle.importKey('jwk', pubJwk(uaPub), { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, asPriv, 256));
  const prkKey = await hmac(auth, shared);
  const ikm = await hmac(prkKey, cat(te.encode('WebPush: info\0'), uaPub, asPub, new Uint8Array([1])));
  const prk = await hmac(salt, ikm);
  const cek = (await hmac(prk, cat(te.encode('Content-Encoding: aes128gcm\0'), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmac(prk, cat(te.encode('Content-Encoding: nonce\0'), new Uint8Array([1])))).slice(0, 12);
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, key, cat(plain, new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 0x10, 0]); // 4096
  return cat(salt, rs, new Uint8Array([asPub.length]), asPub, ct);
}

// RFC 8292: VAPID 서명 (ES256 JWT)
export async function vapidHeader(endpoint: string, privateJwk: JsonWebKey, publicKey: string, subject: string) {
  const aud = new URL(endpoint).origin;
  const head = b64u(te.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
  const body = b64u(te.encode(JSON.stringify({ aud, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: subject })));
  const k = await crypto.subtle.importKey('jwk', { ...privateJwk, key_ops: ['sign'] }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, k, te.encode(head + '.' + body));
  return `vapid t=${head}.${body}.${b64u(sig)}, k=${publicKey}`;
}

export async function makeKeys() {
  const kp = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const jwk = await crypto.subtle.exportKey('jwk', kp.privateKey);
  const raw = await crypto.subtle.exportKey('raw', kp.publicKey);
  return { public_key: b64u(raw), private_jwk: JSON.stringify(jwk) };
}

export async function sendOne(keys: { public_key: string; private_jwk: string }, sub: { endpoint: string; p256dh: string; auth: string }, payload: unknown, topic?: string) {
  const body = await encrypt(te.encode(JSON.stringify(payload)), sub.p256dh, sub.auth);
  const headers: Record<string, string> = {
    'Authorization': await vapidHeader(sub.endpoint, JSON.parse(keys.private_jwk), keys.public_key, 'mailto:matttam@users.noreply.github.com'),
    'Content-Encoding': 'aes128gcm',
    'Content-Type': 'application/octet-stream',
    'TTL': '43200',
    'Urgency': 'normal',
  };
  if (topic && /^[A-Za-z0-9_-]{1,32}$/.test(topic)) headers['Topic'] = topic;
  const res = await fetch(sub.endpoint, { method: 'POST', headers, body });
  await res.body?.cancel();
  return res.status;
}

function db() {
  return createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
}

async function getKeys(sb: ReturnType<typeof db>) {
  const { data } = await sb.from('push_config').select('public_key, private_jwk').eq('id', 1).maybeSingle();
  if (data) return data;
  const k = await makeKeys();
  const { error } = await sb.from('push_config').insert({ id: 1, ...k });
  if (error) {
    const { data: again, error: e2 } = await sb.from('push_config').select('public_key, private_jwk').eq('id', 1).single();
    if (e2) throw e2;
    return again;
  }
  return k;
}

async function flush(sb: ReturnType<typeof db>) {
  const keys = await getKeys(sb);
  const { data: queue, error } = await sb.from('push_queue').select('*').is('sent_at', null).order('id').limit(100);
  if (error) throw error;
  let sent = 0, failed = 0, removed = 0;
  for (const n of queue ?? []) {
    // 먼저 "보냄"으로 표시해서 동시에 불려도 한 번만 보내게 함
    const { data: claimed } = await sb.from('push_queue').update({ sent_at: new Date().toISOString() }).eq('id', n.id).is('sent_at', null).select('id');
    if (!claimed?.length) continue;
    const { data: subs } = await sb.from('push_subs').select('id, endpoint, p256dh, auth').eq('user_id', n.user_id);
    for (const s of subs ?? []) {
      try {
        const st = await sendOne(keys, s, { title: n.title, body: n.body, url: n.url, tag: n.tag }, n.tag ?? undefined);
        if (st === 404 || st === 410) { await sb.from('push_subs').delete().eq('id', s.id); removed++; }
        else if (st >= 200 && st < 300) sent++;
        else failed++;
      } catch (_) { failed++; }
    }
  }
  return { queued: queue?.length ?? 0, sent, failed, removed };
}

if (import.meta.main) {
  Deno.serve(async (req) => {
    if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
    try {
      let body: { action?: string } = {};
      try { body = await req.json(); } catch (_) { /* 빈 요청도 괜찮음 */ }
      const sb = db();
      if (body.action === 'key') return json({ publicKey: (await getKeys(sb)).public_key });
      return json(await flush(sb));
    } catch (e) {
      return json({ error: String((e as Error)?.message ?? e) }, 500);
    }
  });
}

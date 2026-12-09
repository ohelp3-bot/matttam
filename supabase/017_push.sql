-- 24) 휴대폰 알림 (웹 푸시) ------------------------------------------------------
-- 구조
--  · 앱이 "알림 켜기"를 누른 휴대폰의 구독 정보를 push_subs에 저장
--  · 알림이 생길 일(땀 메시지, 댓글, 응원, 같이하자, 대결 도전·수락)이 생기면 트리거가 push_queue에 한 줄 추가
--  · 서버 함수(Edge Function "push")가 큐를 읽어 실제로 보냄. 앱이 열릴 때와 매일 저녁 예약 작업이 함수를 부름
--  · 매일 21시(한국): 오늘 아직 안 했고 연속 기록이나 연속 내기가 걸린 사람에게 "오늘 끊겨요" 경고
--  · 보내는 데 쓰는 열쇠(VAPID)는 서버 함수가 처음 실행될 때 스스로 만들어 push_config에 보관 (사람이 다루지 않음)
create table if not exists public.push_subs (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user on public.push_subs (user_id);
create table if not exists public.push_queue (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text not null default '',
  url text not null default './',
  tag text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create index if not exists push_queue_unsent on public.push_queue (id) where sent_at is null;
create table if not exists public.push_config (
  id int primary key check (id = 1),
  public_key text not null,
  private_jwk text not null,
  created_at timestamptz not null default now()
);
alter table public.push_subs enable row level security;
alter table public.push_queue enable row level security;
alter table public.push_config enable row level security;
revoke all on public.push_subs, public.push_queue, public.push_config from anon, authenticated;
-- 서버 함수(service_role)만 읽고 쓸 수 있게 (이 프로젝트는 새 표에 자동 권한을 주지 않음)
grant select, insert, update, delete on public.push_subs, public.push_queue, public.push_config to service_role;

-- 내 휴대폰 구독 저장 / 지우기
create or replace function public.save_push_sub(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if coalesce(p_endpoint, '') !~ '^https://' or char_length(p_endpoint) > 1000
     or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then
    raise exception '알림 구독 정보가 올바르지 않아요';
  end if;
  if (select count(*) from public.push_subs where user_id = me) >= 5 then
    delete from public.push_subs where id = (select id from public.push_subs where user_id = me order by created_at limit 1);
  end if;
  insert into public.push_subs (user_id, endpoint, p256dh, auth) values (me, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;
create or replace function public.delete_push_sub(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subs where user_id = auth.uid() and endpoint = p_endpoint
$$;
-- 공개 열쇠 (구독할 때 필요. 비밀이 아님)
create or replace function public.push_public_key() returns text
language sql stable security definer set search_path = public as $$
  select public_key from public.push_config where id = 1
$$;
revoke execute on function public.save_push_sub(text, text, text), public.delete_push_sub(text), public.push_public_key() from public, anon;
grant execute on function public.save_push_sub(text, text, text), public.delete_push_sub(text), public.push_public_key() to authenticated;

-- 큐에 넣기 (알림을 켠 사람에게만)
create or replace function public.push_enqueue(u uuid, p_title text, p_body text, p_tag text default null) returns void
language sql security definer set search_path = public as $$
  insert into public.push_queue (user_id, title, body, tag)
  select u, left(p_title, 80), left(coalesce(p_body, ''), 160), p_tag
   where u is not null and exists (select 1 from public.push_subs where user_id = u)
$$;
revoke execute on function public.push_enqueue(uuid, text, text, text) from public, anon, authenticated;

create or replace function public.nick_of(u uuid) returns text
language sql stable security definer set search_path = public as $$ select nickname from public.profiles where id = u $$;
revoke execute on function public.nick_of(uuid) from public, anon, authenticated;

-- 트리거들
create or replace function public.push_on_message() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue(new.to_user,
    case when new.reply_to is null then '💧 ' || public.nick_of(new.from_user) || '님의 땀 메시지' else '💧 ' || public.nick_of(new.from_user) || '님의 답장' end,
    new.body, 'msg');
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_message on public.sweat_messages;
create trigger push_on_message after insert on public.sweat_messages for each row execute function public.push_on_message();

create or replace function public.push_on_comment() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid;
begin
  select user_id into owner from public.workouts where id = new.workout_id;
  if owner is not null and owner <> new.user_id then
    perform public.push_enqueue(owner, '💬 ' || public.nick_of(new.user_id) || '님이 댓글을 남겼어요', new.body, 'c' || new.workout_id);
  end if;
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_comment on public.comments;
create trigger push_on_comment after insert on public.comments for each row execute function public.push_on_comment();

create or replace function public.push_on_like() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid; ex text; amt numeric;
begin
  select user_id, exercise, amount into owner, ex, amt from public.workouts where id = new.workout_id;
  if owner is not null and owner <> new.user_id then
    perform public.push_enqueue(owner, '🔥 ' || public.nick_of(new.user_id) || '님이 응원했어요',
      '같은 운동을 해낸 사람의 응원이에요', 'l' || new.workout_id);
  end if;
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_like on public.likes;
create trigger push_on_like after insert on public.likes for each row execute function public.push_on_like();

create or replace function public.push_on_invite() returns trigger
language plpgsql security definer set search_path = public as $$
declare ex text; amt numeric; en text; un text;
begin
  select w.exercise, w.amount, e.name, e.unit into ex, amt, en, un
    from public.workouts w join public.exercises e on e.code = w.exercise where w.id = new.workout_id;
  perform public.push_enqueue(new.to_user, '🤝 ' || public.nick_of(new.from_user) || '님의 같이하자',
    coalesce(en, ex) || ' ' || trim(to_char(amt, 'FM999999990.##')) || coalesce(un, '') || ' 같이 해요! (24시간 안에)', 'inv');
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_invite on public.invites;
create trigger push_on_invite after insert on public.invites for each row execute function public.push_on_invite();

create or replace function public.push_on_duel() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    perform public.push_enqueue(new.b_user, '🥊 ' || public.nick_of(new.a_user) || '님의 1:1 도전장', '수락하면 오늘부터 3일 대결이 시작돼요', 'duel');
  elsif old.status = 'pending' and new.status = 'active' then
    perform public.push_enqueue(new.a_user, '🥊 ' || public.nick_of(new.b_user) || '님이 대결을 수락했어요', '오늘부터 3일, 합계로 겨뤄요', 'duel');
  end if;
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_duel on public.duels;
create trigger push_on_duel after insert or update of status on public.duels for each row execute function public.push_on_duel();

create or replace function public.push_on_battle() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if tg_op = 'INSERT' then
    for r in select user_id from public.crew_members where crew_id = new.b_crew loop
      perform public.push_enqueue(r.user_id, '⚔️ ' || (select name from public.crews where id = new.a_crew) || ' 크루의 도전장', '크루 대결 신청이 왔어요', 'battle');
    end loop;
  elsif old.status = 'pending' and new.status = 'active' then
    for r in select user_id from public.crew_members where crew_id = new.a_crew loop
      perform public.push_enqueue(r.user_id, '⚔️ 크루 대결 시작!', (select name from public.crews where id = new.b_crew) || ' 크루가 도전을 받았어요. 3일 동안 힘내요', 'battle');
    end loop;
  end if;
  return new;
exception when others then
  return new;  -- 알림 문제로 원래 동작(메시지·댓글 등)이 막히지 않게
end $$;
drop trigger if exists push_on_battle on public.crew_battles;
create trigger push_on_battle after insert or update of status on public.crew_battles for each row execute function public.push_on_battle();

-- 매일 저녁: 오늘 아직 안 했고, 연속 기록(1일 이상)이나 진행 중인 연속 내기가 있는 사람에게 경고
create or replace function public.push_daily_reminders() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; s int; t date := public.kst_today();
begin
  for r in select distinct user_id from public.push_subs loop
    if t in (select public.active_days(r.user_id)) then continue; end if;
    s := public.streak_of(r.user_id);
    if exists (select 1 from public.streak_bets where user_id = r.user_id and status = 'active') then
      perform public.push_enqueue(r.user_id, '⏰ 연속 내기가 오늘 끝나요', '오늘 인증하지 않으면 건 포인트를 잃어요. 가볍게 하나만!', 'remind');
      n := n + 1;
    elsif s >= 1 then
      perform public.push_enqueue(r.user_id, '🔥 연속 ' || s || '일이 오늘 끊겨요', '자정 전에 가볍게 하나만 인증해도 이어져요', 'remind');
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke execute on function public.push_daily_reminders() from public, anon, authenticated;

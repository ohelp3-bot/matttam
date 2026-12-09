-- 12) 땀 짝꿍 (둘 다 인증한 날만 쌓이는 함께 연속 기록) ----------------
-- 한 사람은 한 번에 짝꿍 한 명만. 표는 직접 못 건드리고 아래 함수로만 다룹니다.
create table if not exists public.buddies (
  id bigint generated always as identity primary key,
  from_user uuid not null references public.profiles(id) on delete cascade,
  to_user uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'active')),
  created_at timestamptz not null default now(),
  since timestamptz,
  check (from_user <> to_user)
);
create unique index if not exists buddies_pair on public.buddies (least(from_user, to_user), greatest(from_user, to_user));
create index if not exists buddies_to_idx on public.buddies (to_user);
alter table public.buddies enable row level security;
revoke all on public.buddies from anon, authenticated;

-- 그날 운동했거나 휴식일 패스를 쓴 날 목록 (한국 날짜)
create or replace function public.active_days(u uuid) returns setof date
language sql stable security definer set search_path = public as $$
  select distinct (created_at at time zone 'Asia/Seoul')::date from public.workouts where user_id = u
  union
  select day from public.rest_passes where user_id = u
$$;
revoke execute on function public.active_days(uuid) from public, anon, authenticated;

create or replace function public.has_buddy(u uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.buddies where status = 'active' and (from_user = u or to_user = u))
$$;
revoke execute on function public.has_buddy(uuid) from public, anon, authenticated;

-- 짝꿍 신청 (닉네임으로)
create or replace function public.buddy_request(p_nick text) returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); them uuid; rid bigint;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select id into them from public.profiles where lower(nickname) = lower(btrim(coalesce(p_nick, '')));
  if them is null then raise exception '그 닉네임을 찾을 수 없어요'; end if;
  if them = me then raise exception '나 자신과는 짝꿍이 될 수 없어요'; end if;
  perform 1 from public.profiles where id in (me, them) order by id for update;
  if public.has_buddy(me) then raise exception '이미 짝꿍이 있어요'; end if;
  if public.has_buddy(them) then raise exception '그 친구는 이미 짝꿍이 있어요'; end if;
  if exists (select 1 from public.buddies where least(from_user, to_user) = least(me, them) and greatest(from_user, to_user) = greatest(me, them)) then
    raise exception '이미 신청이 오가고 있어요';
  end if;
  if (select count(*) from public.buddies where from_user = me and created_at > now() - interval '1 day') >= 10 then
    raise exception '짝꿍 신청은 하루에 10번까지 할 수 있어요';
  end if;
  insert into public.buddies (from_user, to_user) values (me, them) returning id into rid;
  return rid;
end $$;

-- 받은 신청 수락
create or replace function public.buddy_accept(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.buddies;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into b from public.buddies where id = p_id and to_user = me and status = 'pending';
  if not found then raise exception '신청을 찾을 수 없어요'; end if;
  perform 1 from public.profiles where id in (b.from_user, b.to_user) order by id for update;
  if public.has_buddy(me) then raise exception '이미 짝꿍이 있어요'; end if;
  if public.has_buddy(b.from_user) then raise exception '그 친구는 이미 다른 짝꿍이 생겼어요'; end if;
  update public.buddies set status = 'active', since = now() where id = p_id;
  -- 둘에게 걸려 있던 다른 신청은 정리
  delete from public.buddies where status = 'pending' and id <> p_id
    and (from_user in (b.from_user, b.to_user) or to_user in (b.from_user, b.to_user));
end $$;

-- 거절·취소·짝꿍 그만하기 (둘 중 누구나)
create or replace function public.buddy_remove(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  delete from public.buddies where id = p_id and (from_user = auth.uid() or to_user = auth.uid());
end $$;

-- 내 짝꿍 상태
create or replace function public.my_buddy() returns json
language plpgsql stable security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  b public.buddies;
  them uuid;
  both_days date[];
  d date := public.kst_today();
  streak int := 0;
  me_today boolean;
  them_today boolean;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into b from public.buddies where status = 'active' and (from_user = me or to_user = me);
  if found then
    them := case when b.from_user = me then b.to_user else b.from_user end;
    select array_agg(x) into both_days from (
      select public.active_days(me) as x intersect select public.active_days(them)
    ) s where x >= (b.since at time zone 'Asia/Seoul')::date;
    if both_days is not null then
      if not (d = any(both_days)) then d := d - 1; end if;
      while d = any(both_days) loop streak := streak + 1; d := d - 1; end loop;
    end if;
    me_today := public.kst_today() in (select public.active_days(me));
    them_today := public.kst_today() in (select public.active_days(them));
  end if;
  return json_build_object(
    'active', case when b.id is null then null else json_build_object(
      'id', b.id,
      'nickname', (select nickname from public.profiles where id = them),
      'since', b.since, 'streak', streak, 'me_today', me_today, 'them_today', them_today) end,
    'incoming', coalesce((select json_agg(json_build_object('id', x.id, 'nickname', p.nickname) order by x.created_at)
      from public.buddies x join public.profiles p on p.id = x.from_user
      where x.to_user = me and x.status = 'pending'), '[]'::json),
    'outgoing', coalesce((select json_agg(json_build_object('id', x.id, 'nickname', p.nickname) order by x.created_at)
      from public.buddies x join public.profiles p on p.id = x.to_user
      where x.from_user = me and x.status = 'pending'), '[]'::json)
  );
end $$;

revoke execute on function public.buddy_request(text), public.buddy_accept(bigint), public.buddy_remove(bigint), public.my_buddy() from public, anon;
grant execute on function public.buddy_request(text), public.buddy_accept(bigint), public.buddy_remove(bigint), public.my_buddy() to authenticated;

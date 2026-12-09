-- 13) 땀 크루 (친구 여럿이 한 팀, 한 명이라도 인증한 날 크루 연속이 이어짐) ----
-- 한 사람은 크루 하나에만. 초대 링크(코드)로 들어옵니다. 표는 아래 함수로만 다룹니다.
create table if not exists public.crews (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 1 and 20),
  code text not null unique,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create table if not exists public.crew_members (
  crew_id bigint not null references public.crews(id) on delete cascade,
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (crew_id, user_id)
);
alter table public.crews enable row level security;
alter table public.crew_members enable row level security;
revoke all on public.crews, public.crew_members from anon, authenticated;

-- 크루 만들기 → 초대 코드 돌려줌
create or replace function public.crew_create(p_name text) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); c text; cid bigint; i int := 0;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '크루 이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  if exists (select 1 from public.crew_members where user_id = me) then raise exception '이미 크루에 들어가 있어요'; end if;
  if (select count(*) from public.crews where created_by = me and created_at > now() - interval '1 day') >= 3 then
    raise exception '크루는 하루에 3번까지 만들 수 있어요';
  end if;
  loop
    c := upper(translate(substr(md5(random()::text || clock_timestamp()::text), 1, 6), '01', 'XY'));
    exit when not exists (select 1 from public.crews where code = c);
    i := i + 1; if i > 20 then raise exception '잠시 후 다시 시도해 주세요'; end if;
  end loop;
  insert into public.crews (name, code, created_by) values (n, c, me) returning id into cid;
  insert into public.crew_members (crew_id, user_id) values (cid, me);
  return c;
end $$;

-- 초대 코드로 들어가기
create or replace function public.crew_join(p_code text) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); cr public.crews;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into cr from public.crews where code = upper(btrim(coalesce(p_code, '')));
  if not found then raise exception '초대 코드를 찾을 수 없어요'; end if;
  if exists (select 1 from public.crew_members where user_id = me and crew_id = cr.id) then return cr.name; end if;
  if exists (select 1 from public.crew_members where user_id = me) then raise exception '이미 다른 크루에 들어가 있어요. 먼저 나와야 해요'; end if;
  perform 1 from public.crews where id = cr.id for update;
  if (select count(*) from public.crew_members where crew_id = cr.id) >= 20 then raise exception '크루는 20명까지예요'; end if;
  insert into public.crew_members (crew_id, user_id) values (cr.id, me);
  return cr.name;
end $$;

-- 크루 나가기 (마지막 사람이 나가면 크루도 사라짐)
create or replace function public.crew_leave() returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); cid bigint;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  delete from public.crew_members where user_id = me returning crew_id into cid;
  if cid is not null and not exists (select 1 from public.crew_members where crew_id = cid) then
    delete from public.crews where id = cid;
  end if;
end $$;

-- 내 크루 상태
create or replace function public.my_crew() returns json
language plpgsql stable security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  cr public.crews;
  days date[];
  d date := public.kst_today();
  streak int := 0;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select c.* into cr from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = me;
  if not found then return null; end if;
  select array_agg(distinct x) into days from (
    select public.active_days(m.user_id) as x from public.crew_members m where m.crew_id = cr.id
  ) s where x >= (cr.created_at at time zone 'Asia/Seoul')::date;
  if days is not null then
    if not (d = any(days)) then d := d - 1; end if;
    while d = any(days) loop streak := streak + 1; d := d - 1; end loop;
  end if;
  return json_build_object(
    'id', cr.id, 'name', cr.name, 'code', cr.code, 'streak', streak,
    'members', (select json_agg(json_build_object(
        'nickname', p.nickname, 'me', m.user_id = me,
        'today', public.kst_today() in (select public.active_days(m.user_id))
      ) order by m.joined_at)
      from public.crew_members m join public.profiles p on p.id = m.user_id where m.crew_id = cr.id)
  );
end $$;

revoke execute on function public.crew_create(text), public.crew_join(text), public.crew_leave(), public.my_crew() from public, anon;
grant execute on function public.crew_create(text), public.crew_join(text), public.crew_leave(), public.my_crew() to authenticated;

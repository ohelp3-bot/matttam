-- =========================================================
-- 맞땀 서버 설계도 (Supabase SQL Editor에 통째로 붙여 넣고 Run)
-- 여러 번 실행해도 안전하게 만들었습니다.
-- 규칙은 모두 서버에서 강제됩니다. 앱을 조작해도 우회할 수 없습니다.
-- =========================================================

-- 1) 운동 종류와 "오늘 입장" 기준 ----------------------------
create table if not exists public.exercises (
  code text primary key,
  name text not null,
  unit text not null,
  entry_min numeric not null
);
insert into public.exercises (code, name, unit, entry_min) values
  ('push',  '푸시업', '회', 10),
  ('squat', '스쿼트', '회', 10),
  ('pull',  '풀업',   '회', 3),
  ('rope',  '줄넘기', '회', 100),
  ('run',   '러닝',   'km', 1),
  ('bike',  '자전거', 'km', 3)
on conflict (code) do update
  set name = excluded.name, unit = excluded.unit, entry_min = excluded.entry_min;

-- 한국 시간 기준 "오늘"
create or replace function public.kst_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;
create or replace function public.kst_start() returns timestamptz
language sql stable as $$ select (public.kst_today()::timestamp at time zone 'Asia/Seoul') $$;

-- 2) 테이블 ---------------------------------------------------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null unique
    check (char_length(nickname) between 2 and 12 and nickname ~ '^[0-9A-Za-z가-힣_]+$'),
  created_at timestamptz not null default now()
);

create table if not exists public.workouts (
  id bigint generated always as identity primary key,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  exercise text not null references public.exercises(code),
  amount numeric not null check (amount > 0 and amount <= 100000),
  caption text check (caption is null or char_length(caption) <= 80),
  media_path text not null check (char_length(media_path) <= 200),
  media_type text not null check (media_type in ('image', 'video')),
  inspired_by bigint references public.workouts(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists workouts_created_idx on public.workouts (created_at desc);
create index if not exists workouts_user_idx on public.workouts (user_id, created_at desc);
create index if not exists workouts_inspired_idx on public.workouts (inspired_by);

create table if not exists public.likes (
  workout_id bigint not null references public.workouts(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (workout_id, user_id)
);

create table if not exists public.comments (
  id bigint generated always as identity primary key,
  workout_id bigint not null references public.workouts(id) on delete cascade,
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 200),
  created_at timestamptz not null default now()
);
create index if not exists comments_workout_idx on public.comments (workout_id, created_at);

create table if not exists public.invites (
  id bigint generated always as identity primary key,
  workout_id bigint not null references public.workouts(id) on delete cascade,
  from_user uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  to_user uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  deadline timestamptz not null default now() + interval '24 hours',
  completed_workout bigint references public.workouts(id) on delete set null,
  completed_at timestamptz,
  unique (workout_id, to_user),
  check (from_user <> to_user)
);
create index if not exists invites_to_idx on public.invites (to_user, created_at desc);
create index if not exists invites_from_idx on public.invites (from_user, created_at desc);

create table if not exists public.rest_passes (
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  primary key (user_id, day)
);

-- 3) 규칙 함수 ------------------------------------------------
-- 오늘 피드에 들어올 수 있나? (가벼운 인증 또는 휴식일 패스)
drop function if exists public.has_entered(uuid) cascade;
create or replace function public.has_entered() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    exists (select 1 from public.workouts w join public.exercises e on e.code = w.exercise
            where w.user_id = auth.uid() and w.created_at >= public.kst_start() and w.amount >= e.entry_min)
    or exists (select 1 from public.rest_passes r where r.user_id = auth.uid() and r.day = public.kst_today())
  )
$$;

-- 이 글에 반응(응원·댓글)할 수 있나? (오늘 같은 종목을 같은 양 이상)
create or replace function public.can_react(wid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from public.workouts t
    where t.id = wid and (
      t.user_id = auth.uid()
      or exists (select 1 from public.workouts m
                 where m.user_id = auth.uid() and m.exercise = t.exercise
                   and m.amount >= t.amount and m.created_at >= public.kst_start())
    )
  )
$$;

-- 4) 자동 처리(트리거) ----------------------------------------
-- 가입하면 프로필 자동 생성
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  begin
    insert into public.profiles (id, nickname)
    values (new.id, btrim(coalesce(new.raw_user_meta_data->>'nickname', '')));
  exception when unique_violation or check_violation then
    insert into public.profiles (id, nickname)
    values (new.id, 'user_' || substr(replace(new.id::text, '-', ''), 1, 6));
  end;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- 인증 글: 시간·작성자 위조 방지, "따라 한 글" 검증
create or replace function public.workouts_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare t public.workouts;
begin
  new.user_id := auth.uid();
  new.created_at := now();
  if new.user_id is null then raise exception '로그인이 필요해요'; end if;
  if split_part(new.media_path, '/', 1) <> new.user_id::text then
    raise exception '인증 파일 경로가 올바르지 않아요';
  end if;
  if new.inspired_by is not null then
    select * into t from public.workouts where id = new.inspired_by;
    if not found or t.user_id = new.user_id or t.exercise <> new.exercise or new.amount < t.amount then
      new.inspired_by := null;
    end if;
  end if;
  if new.inspired_by is null then
    select i.workout_id into new.inspired_by
    from public.invites i join public.workouts w on w.id = i.workout_id
    where i.to_user = new.user_id and i.completed_at is null and i.deadline > now()
      and w.exercise = new.exercise and new.amount >= w.amount
    order by i.created_at limit 1;
  end if;
  return new;
end $$;
drop trigger if exists workouts_before_insert on public.workouts;
create trigger workouts_before_insert before insert on public.workouts
  for each row execute function public.workouts_before_insert();

-- 인증하면 받은 초대 자동 완료
create or replace function public.workouts_after_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.invites i
     set completed_workout = new.id, completed_at = now()
    from public.workouts t
   where i.workout_id = t.id and i.to_user = new.user_id
     and i.completed_at is null and i.deadline > now()
     and t.exercise = new.exercise and new.amount >= t.amount;
  return new;
end $$;
drop trigger if exists workouts_after_insert on public.workouts;
create trigger workouts_after_insert after insert on public.workouts
  for each row execute function public.workouts_after_insert();

-- 초대: 위조 방지 (보낸 사람·마감 시간은 서버가 정함)
create or replace function public.invites_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.from_user := auth.uid();
  new.created_at := now();
  new.deadline := now() + interval '24 hours';
  new.completed_workout := null;
  new.completed_at := null;
  if (select count(*) from public.invites where from_user = new.from_user and created_at > now() - interval '1 day') >= 30 then
    raise exception '하루에 보낼 수 있는 초대(30개)를 다 썼어요';
  end if;
  return new;
end $$;
drop trigger if exists invites_before_insert on public.invites;
create trigger invites_before_insert before insert on public.invites
  for each row execute function public.invites_before_insert();

-- 댓글·응원: 작성자 위조 방지
create or replace function public.force_owner() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id := auth.uid();
  new.created_at := now();
  return new;
end $$;
drop trigger if exists likes_force_owner on public.likes;
create trigger likes_force_owner before insert on public.likes
  for each row execute function public.force_owner();
drop trigger if exists comments_force_owner on public.comments;
create trigger comments_force_owner before insert on public.comments
  for each row execute function public.force_owner();

-- 5) 앱이 부르는 기능(RPC) ------------------------------------
create or replace function public.nickname_available(n text) returns boolean
language sql stable security definer set search_path = public as $$
  select btrim(n) ~ '^[0-9A-Za-z가-힣_]{2,12}$'
     and not exists (select 1 from public.profiles where lower(nickname) = lower(btrim(n)))
$$;

create or replace function public.rest_passes_left() returns int
language sql stable security definer set search_path = public as $$
  select greatest(0, 2 - count(*))::int from public.rest_passes
  where user_id = auth.uid() and day >= date_trunc('week', public.kst_today())::date
$$;

create or replace function public.use_rest_pass() returns int
language plpgsql security definer set search_path = public as $$
declare used int;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if exists (select 1 from public.rest_passes where user_id = auth.uid() and day = public.kst_today()) then
    return public.rest_passes_left();
  end if;
  select count(*) into used from public.rest_passes
   where user_id = auth.uid() and day >= date_trunc('week', public.kst_today())::date;
  if used >= 2 then raise exception '이번 주 휴식일 패스를 모두 썼어요'; end if;
  insert into public.rest_passes (user_id, day) values (auth.uid(), public.kst_today());
  return public.rest_passes_left();
end $$;

create or replace function public.my_status() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'entered', public.has_entered(),
    'rested', exists (select 1 from public.rest_passes where user_id = auth.uid() and day = public.kst_today()),
    'passes_left', public.rest_passes_left(),
    'points', 10 * (select count(*) from public.invites
                    where completed_at is not null and (from_user = auth.uid() or to_user = auth.uid())),
    'today', coalesce((select json_object_agg(exercise, best) from (
                select exercise, max(amount) best from public.workouts
                where user_id = auth.uid() and created_at >= public.kst_start() group by exercise) s), '{}'::json)
  )
$$;

-- 받은 초대 (피드가 잠겨 있어도 보여야 하므로 별도 함수)
create or replace function public.my_invites() returns table (
  id bigint, workout_id bigint, from_nickname text, exercise text, amount numeric,
  deadline timestamptz, completed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select i.id, i.workout_id, p.nickname, w.exercise, w.amount, i.deadline, i.completed_at
  from public.invites i
  join public.workouts w on w.id = i.workout_id
  join public.profiles p on p.id = i.from_user
  where i.to_user = auth.uid() and i.created_at > now() - interval '3 days'
  order by i.created_at desc limit 20
$$;

create or replace function public.sent_invites(wids bigint[]) returns table (
  workout_id bigint, to_nickname text, deadline timestamptz, completed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select i.workout_id, p.nickname, i.deadline, i.completed_at
  from public.invites i join public.profiles p on p.id = i.to_user
  where i.from_user = auth.uid() and i.workout_id = any(wids)
  order by i.created_at
$$;

-- 6) 피드 보기 -------------------------------------------------
drop view if exists public.feed;
create view public.feed with (security_invoker = true) as
select w.id, w.user_id, w.exercise, w.amount, w.caption, w.media_path, w.media_type,
       w.inspired_by, w.created_at, p.nickname,
       (select count(*) from public.likes l where l.workout_id = w.id)::int as like_count,
       exists (select 1 from public.likes l where l.workout_id = w.id and l.user_id = auth.uid()) as liked,
       (select count(distinct x.user_id) from public.workouts x where x.inspired_by = w.id)::int as spread,
       public.can_react(w.id) as can_react
from public.workouts w
join public.profiles p on p.id = w.user_id;

-- 7) 보안 규칙 (RLS) -----------------------------------------
alter table public.exercises   enable row level security;
alter table public.profiles    enable row level security;
alter table public.workouts    enable row level security;
alter table public.likes       enable row level security;
alter table public.comments    enable row level security;
alter table public.invites     enable row level security;
alter table public.rest_passes enable row level security;

drop policy if exists "exercises read" on public.exercises;
create policy "exercises read" on public.exercises for select to anon, authenticated using (true);

drop policy if exists "profiles read" on public.profiles;
create policy "profiles read" on public.profiles for select to authenticated using (true);

drop policy if exists "workouts read" on public.workouts;
create policy "workouts read" on public.workouts for select to authenticated
  using (user_id = auth.uid() or public.has_entered());
drop policy if exists "workouts insert" on public.workouts;
create policy "workouts insert" on public.workouts for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists "workouts delete" on public.workouts;
create policy "workouts delete" on public.workouts for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "likes read" on public.likes;
create policy "likes read" on public.likes for select to authenticated
  using (user_id = auth.uid() or public.has_entered());
drop policy if exists "likes insert" on public.likes;
create policy "likes insert" on public.likes for insert to authenticated
  with check (user_id = auth.uid() and public.can_react(workout_id));
drop policy if exists "likes delete" on public.likes;
create policy "likes delete" on public.likes for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "comments read" on public.comments;
create policy "comments read" on public.comments for select to authenticated
  using (user_id = auth.uid() or public.has_entered());
drop policy if exists "comments insert" on public.comments;
create policy "comments insert" on public.comments for insert to authenticated
  with check (user_id = auth.uid() and public.can_react(workout_id));
drop policy if exists "comments delete" on public.comments;
create policy "comments delete" on public.comments for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "invites read" on public.invites;
create policy "invites read" on public.invites for select to authenticated
  using (from_user = auth.uid() or to_user = auth.uid());
drop policy if exists "invites insert" on public.invites;
create policy "invites insert" on public.invites for insert to authenticated
  with check (from_user = auth.uid()
    and exists (select 1 from public.workouts w where w.id = workout_id and w.user_id = auth.uid()));

drop policy if exists "rest read" on public.rest_passes;
create policy "rest read" on public.rest_passes for select to authenticated
  using (user_id = auth.uid());

-- 권한: 로그인 안 한 사람(anon)은 운동 종류 말고는 아무것도 못 봄
revoke all on public.profiles, public.workouts, public.likes, public.comments,
              public.invites, public.rest_passes, public.feed from anon;
grant usage on schema public to anon, authenticated;
grant select on public.exercises to anon, authenticated;
grant select on public.profiles to authenticated;
grant select, insert, delete on public.workouts, public.likes, public.comments to authenticated;
grant select, insert on public.invites to authenticated;
grant select on public.rest_passes, public.feed to authenticated;

revoke execute on function public.has_entered(), public.can_react(bigint),
  public.rest_passes_left(), public.use_rest_pass(), public.my_status(),
  public.my_invites(), public.sent_invites(bigint[]) from public, anon;
grant execute on function public.has_entered(), public.can_react(bigint),
  public.rest_passes_left(), public.use_rest_pass(), public.my_status(),
  public.my_invites(), public.sent_invites(bigint[]) to authenticated;
grant execute on function public.nickname_available(text) to anon, authenticated;

-- 8) 사진·영상 보관함 ------------------------------------------
-- 비공개 보관함, 파일당 최대 20MB, 사진·영상만
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('proofs', 'proofs', false, 20971520,
        array['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime', 'video/webm'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "proofs upload own" on storage.objects;
create policy "proofs upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'proofs' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "proofs read" on storage.objects;
create policy "proofs read" on storage.objects for select to authenticated
  using (bucket_id = 'proofs' and ((storage.foldername(name))[1] = auth.uid()::text
                                   or public.has_entered()));
drop policy if exists "proofs delete own" on storage.objects;
create policy "proofs delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'proofs' and (storage.foldername(name))[1] = auth.uid()::text);

-- 9) 사용자가 직접 만드는 운동 종목 ------------------------------
alter table public.exercises add column if not exists is_preset boolean not null default false;
alter table public.exercises add column if not exists norm text;
alter table public.exercises add column if not exists created_by uuid references public.profiles(id) on delete set null;
alter table public.exercises add column if not exists created_at timestamptz not null default now();
update public.exercises set is_preset = true, norm = lower(regexp_replace(name, '\s', '', 'g'))
 where code in ('push', 'squat', 'pull', 'rope', 'run', 'bike');
create unique index if not exists exercises_norm_unit on public.exercises (norm, unit);
alter table public.exercises drop constraint if exists exercises_unit_check;
alter table public.exercises add constraint exercises_unit_check check (unit in ('회', 'km', '분', '초'));

-- 새 종목 만들기 (같은 이름·단위가 이미 있으면 그 종목을 그대로 씀)
create or replace function public.add_exercise(p_name text, p_unit text) returns text
language plpgsql security definer set search_path = public as $$
declare
  n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  k text := lower(regexp_replace(btrim(coalesce(p_name, '')), '\s', '', 'g'));
  c text;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if p_unit is null or p_unit not in ('회', 'km', '분', '초') then raise exception '단위는 회·분·초·km 중에서 골라 주세요'; end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '종목 이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  select code into c from public.exercises where norm = k and unit = p_unit;
  if c is not null then return c; end if;
  if (select count(*) from public.exercises where created_by = auth.uid() and created_at > now() - interval '1 day') >= 10 then
    raise exception '새 종목은 하루에 10개까지 만들 수 있어요';
  end if;
  c := 'c_' || substr(md5(k || '|' || p_unit), 1, 10);
  insert into public.exercises (code, name, unit, entry_min, is_preset, norm, created_by)
  values (c, n, p_unit, case p_unit when '회' then 10 when 'km' then 1 when '분' then 5 else 60 end, false, k, auth.uid())
  on conflict do nothing;
  select code into c from public.exercises where norm = k and unit = p_unit;
  return c;
end $$;
revoke execute on function public.add_exercise(text, text) from public, anon;
grant execute on function public.add_exercise(text, text) to authenticated;

-- 10) 같은 운동, 다른 이름 묶기 (푸셥=푸시업, 조깅=러닝, 데드=데드리프트 …) ----
create or replace function public.ex_norm(t text) returns text
language sql immutable as $$ select lower(regexp_replace(coalesce(t, ''), '[\s_-]', '', 'g')) $$;

create table if not exists public.exercise_aliases (
  alias text primary key,
  canonical text not null
);
alter table public.exercise_aliases enable row level security;
revoke all on public.exercise_aliases from anon, authenticated;

insert into public.exercise_aliases (alias, canonical)
select distinct on (public.ex_norm(a)) public.ex_norm(a), c from (values
  ('푸시업','푸시업'),('푸쉬업','푸시업'),('푸셥','푸시업'),('푸시','푸시업'),('팔굽혀펴기','푸시업'),('팔굽혀 펴기','푸시업'),('push up','푸시업'),('pushups','푸시업'),
  ('스쿼트','스쿼트'),('스쾃','스쿼트'),('스쿼드','스쿼트'),('맨몸스쿼트','스쿼트'),('squat','스쿼트'),('squats','스쿼트'),
  ('풀업','풀업'),('턱걸이','풀업'),('pull up','풀업'),('pullups','풀업'),
  ('줄넘기','줄넘기'),('jump rope','줄넘기'),('skipping','줄넘기'),
  ('러닝','러닝'),('런닝','러닝'),('달리기','러닝'),('조깅','러닝'),('뛰기','러닝'),('트레드밀','러닝'),('러닝머신','러닝'),('running','러닝'),('run','러닝'),('jogging','러닝'),
  ('자전거','자전거'),('자전거타기','자전거'),('사이클','자전거'),('싸이클','자전거'),('사이클링','자전거'),('라이딩','자전거'),('cycling','자전거'),('bike','자전거'),
  ('데드리프트','데드리프트'),('데드','데드리프트'),('데드립','데드리프트'),('deadlift','데드리프트'),
  ('벤치프레스','벤치프레스'),('벤치','벤치프레스'),('bench press','벤치프레스'),('bench','벤치프레스'),
  ('플랭크','플랭크'),('plank','플랭크'),
  ('버피','버피'),('버피테스트','버피'),('burpee','버피'),('burpees','버피'),
  ('런지','런지'),('lunge','런지'),('lunges','런지'),
  ('윗몸일으키기','윗몸일으키기'),('싯업','윗몸일으키기'),('시트업','윗몸일으키기'),('sit up','윗몸일으키기'),('situps','윗몸일으키기'),
  ('딥스','딥스'),('dips','딥스'),
  ('걷기','걷기'),('워킹','걷기'),('walking','걷기'),
  ('등산','등산'),('하이킹','등산'),('hiking','등산'),
  ('수영','수영'),('swimming','수영'),
  ('계단오르기','계단 오르기'),('계단','계단 오르기'),('천국의계단','계단 오르기'),('stairs','계단 오르기')
) as v(a, c)
on conflict (alias) do update set canonical = excluded.canonical;

-- 이름을 정리해서 돌려줌: 별칭이면 대표 이름, 이미 있는 종목이면 그 코드·단위
create or replace function public.resolve_exercise(p_name text) returns json
language plpgsql stable security definer set search_path = public as $$
declare k text := public.ex_norm(btrim(coalesce(p_name, ''))); canon text; e record;
begin
  select canonical into canon from public.exercise_aliases where alias = k;
  if canon is null then return json_build_object('name', btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 'code', null, 'unit', null); end if;
  select code, unit into e from public.exercises where norm = public.ex_norm(canon) order by is_preset desc, created_at limit 1;
  return json_build_object('name', canon, 'code', e.code, 'unit', e.unit);
end $$;
revoke execute on function public.resolve_exercise(text) from public, anon;
grant execute on function public.resolve_exercise(text) to authenticated;

-- 새 종목 만들기: 별칭이면 대표 이름으로 바꿔서 같은 종목에 묶음
create or replace function public.add_exercise(p_name text, p_unit text) returns text
language plpgsql security definer set search_path = public as $$
declare
  n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  k text;
  canon text;
  c text;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if p_unit is null or p_unit not in ('회', 'km', '분', '초') then raise exception '단위는 회·분·초·km 중에서 골라 주세요'; end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '종목 이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  select canonical into canon from public.exercise_aliases where alias = public.ex_norm(n);
  if canon is not null then n := canon; end if;
  k := public.ex_norm(n);
  select code into c from public.exercises where norm = k and unit = p_unit;
  if c is not null then return c; end if;
  if (select count(*) from public.exercises where created_by = auth.uid() and created_at > now() - interval '1 day') >= 10 then
    raise exception '새 종목은 하루에 10개까지 만들 수 있어요';
  end if;
  c := 'c_' || substr(md5(k || '|' || p_unit), 1, 10);
  insert into public.exercises (code, name, unit, entry_min, is_preset, norm, created_by)
  values (c, n, p_unit, case p_unit when '회' then 10 when 'km' then 1 when '분' then 5 else 60 end, false, k, auth.uid())
  on conflict do nothing;
  select code into c from public.exercises where norm = k and unit = p_unit;
  return c;
end $$;
revoke execute on function public.add_exercise(text, text) from public, anon;
grant execute on function public.add_exercise(text, text) to authenticated;

-- 11) 배지 (누적·운동한 날·연속·전파) ------------------------------
-- 배지는 따로 저장하지 않고, 인증 기록에서 그때그때 계산합니다.
-- (기록 배지는 "인정 3표"가 필요해서 나중에 따로 만듭니다.)
create or replace function public.my_badges() returns json
language plpgsql stable security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  n_days int;
  streak int := 0;
  d date;
  act date[];
  spread int;
  totals json;
begin
  if uid is null then raise exception '로그인이 필요해요'; end if;

  -- 운동한 날 (한국 날짜 기준, 하루에 여러 번 올려도 하루)
  select count(distinct (created_at at time zone 'Asia/Seoul')::date) into n_days
  from public.workouts where user_id = uid;

  -- 연속 기록: 오늘(또는 아직 오늘 안 했으면 어제)부터 거꾸로 하루도 안 빠진 날 수
  -- 휴식일 패스를 쓴 날도 이어진 것으로 셈
  select array_agg(x order by x desc) into act from (
    select distinct (created_at at time zone 'Asia/Seoul')::date as x from public.workouts where user_id = uid
    union
    select day from public.rest_passes where user_id = uid
  ) s;
  d := public.kst_today();
  if act is not null then
    if not (d = any(act)) then d := d - 1; end if;
    while d = any(act) loop
      streak := streak + 1;
      d := d - 1;
    end loop;
  end if;

  -- 전파: 내 인증을 보고(또는 내 초대로) 같은 운동을 같은 양 이상 해낸 사람 수
  select count(distinct x.user_id) into spread
  from public.workouts x join public.workouts m on m.id = x.inspired_by
  where m.user_id = uid and x.user_id <> uid;

  -- 종목별 누적
  select coalesce(json_agg(json_build_object('code', t.code, 'name', t.name, 'unit', t.unit, 'total', t.total) order by t.total desc), '[]'::json)
  into totals
  from (
    select e.code, e.name, e.unit, sum(w.amount) as total
    from public.workouts w join public.exercises e on e.code = w.exercise
    where w.user_id = uid
    group by e.code, e.name, e.unit
  ) t;

  return json_build_object('days', n_days, 'streak', streak, 'spread', spread, 'totals', totals);
end $$;
revoke execute on function public.my_badges() from public, anon;
grant execute on function public.my_badges() to authenticated;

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

-- 14) 내 캐릭터 컨디션 점수 (0~100, 가입 날 50점에서 시작) ------------------
-- 인증한 날 +10, 하루 쉬는 건 봐주고 이틀째부터 쉰 날마다 -15, 휴식일 패스 쓴 날은 그대로.
-- 오늘은 아직 끝나지 않았으니, 오늘 인증했을 때만 +10을 반영하고 감점은 하지 않아요.
create or replace function public.condition_of(u uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare
  start_day date;
  today date := public.kst_today();
  d date;
  score int := 50;
  miss int := 0;
  worked date[];
  rested date[];
  did_today boolean;
begin
  select (created_at at time zone 'Asia/Seoul')::date into start_day from public.profiles where id = u;
  if start_day is null then return null; end if;
  select coalesce(array_agg(distinct (created_at at time zone 'Asia/Seoul')::date), '{}') into worked from public.workouts where user_id = u;
  select coalesce(array_agg(day), '{}') into rested from public.rest_passes where user_id = u;
  d := start_day;
  while d < today loop
    if d = any(worked) then score := least(100, score + 10); miss := 0;
    elsif d = any(rested) then miss := 0;
    else
      miss := miss + 1;
      if miss >= 2 then score := greatest(0, score - 15); end if;
    end if;
    d := d + 1;
  end loop;
  did_today := today = any(worked);
  if did_today then score := least(100, score + 10); miss := 0;
  elsif today = any(rested) then miss := 0;
  end if;
  return json_build_object('score', score, 'miss', miss, 'today', did_today, 'rested', today = any(rested));
end $$;
revoke execute on function public.condition_of(uuid) from public, anon, authenticated;

create or replace function public.my_condition() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  return public.condition_of(auth.uid());
end $$;
revoke execute on function public.my_condition() from public, anon;
grant execute on function public.my_condition() to authenticated;

-- 15) 프로필 (인스타그램처럼 내 피드 + 기록 요약) ------------------------
-- 내 프로필은 언제나, 남의 프로필은 오늘 피드가 열린 사람(인증 또는 휴식일 패스)만 볼 수 있어요.
create or replace function public.streak_of(u uuid) returns int
language plpgsql stable security definer set search_path = public as $$
declare act date[]; d date := public.kst_today(); n int := 0;
begin
  select array_agg(x) into act from (select public.active_days(u) as x) s;
  if act is null then return 0; end if;
  if not (d = any(act)) then d := d - 1; end if;
  while d = any(act) loop n := n + 1; d := d - 1; end loop;
  return n;
end $$;
revoke execute on function public.streak_of(uuid) from public, anon, authenticated;

create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요'; end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select c.name from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id)
  );
end $$;
revoke execute on function public.profile_of(uuid) from public, anon;
grant execute on function public.profile_of(uuid) to authenticated;

-- 16) 하이라이트 (연속 기록 달성 순간을 프로필 위에 고정) ------------------
-- 3·7·14·30·50·100·200·365일 연속을 처음 달성한 날과, 그날 올린 첫 인증 글을 찾아요.
-- 휴식일 패스로 이어진 날이면 글이 없을 수 있어요 (workout_id = null).
create or replace function public.highlights_of(u uuid) returns json
language sql stable security definer set search_path = public as $$
  with d as (select x from public.active_days(u) x),
  g as (select x, x - (row_number() over (order by x))::int as grp from d),
  r as (select x, row_number() over (partition by grp order by x) as n from g),
  m as (
    select ms.n, min(r.x) as day
    from unnest(array[3, 7, 14, 30, 50, 100, 200, 365]) as ms(n)
    join r on r.n = ms.n
    group by ms.n
  )
  select coalesce(json_agg(json_build_object(
    'n', m.n, 'day', m.day,
    'workout_id', (select w.id from public.workouts w where w.user_id = u
                     and (w.created_at at time zone 'Asia/Seoul')::date = m.day
                   order by w.created_at limit 1)
  ) order by m.n), '[]'::json)
  from m
$$;
revoke execute on function public.highlights_of(uuid) from public, anon, authenticated;

create or replace function public.best_streak_of(u uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(max(c), 0)::int from (
    select count(*) as c from (
      select x - (row_number() over (order by x))::int as grp from public.active_days(u) x
    ) g group by grp
  ) s
$$;
revoke execute on function public.best_streak_of(uuid) from public, anon, authenticated;

create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요'; end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select c.name from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id)
  );
end $$;
revoke execute on function public.profile_of(uuid) from public, anon;
grant execute on function public.profile_of(uuid) to authenticated;

-- 17) 축하 카드 (오늘·어제 연속 기록을 달성한 사람을 피드 위에 띄움) ----------
-- 피드가 열린 사람(오늘 인증 또는 휴식일 패스)만 볼 수 있어요. 아니면 빈 목록.
create or replace function public.recent_highlights() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); res json;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if not public.has_entered() then return '[]'::json; end if;
  select coalesce(json_agg(json_build_object(
           'user_id', x.id, 'nickname', x.nickname, 'n', x.n, 'day', x.day, 'me', x.id = me)
         order by x.day desc, x.n desc), '[]'::json)
    into res
    from (
      select p.id, p.nickname, (h->>'n')::int as n, (h->>'day')::date as day
        from public.profiles p
        cross join lateral json_array_elements(public.highlights_of(p.id)) h
       where p.id in (
               select user_id from public.workouts where created_at >= public.kst_start() - interval '1 day'
               union
               select user_id from public.rest_passes where day >= public.kst_today() - 1)
         and (h->>'day')::date >= public.kst_today() - 1
       order by 4 desc, 3 desc
       limit 20
    ) x;
  return res;
end $$;
revoke execute on function public.recent_highlights() from public, anon;
grant execute on function public.recent_highlights() to authenticated;

-- 18) 크루 대결 ---------------------------------------------------------------
-- 규칙
--  · 한 크루가 상대 크루의 초대 코드와 종목을 골라 도전 → 상대 크루 멤버가 수락하면 시작
--  · 수락한 날부터 3일 (오늘 포함), 그 종목의 "1인당 평균 양"이 많은 크루가 승리 (같으면 무승부)
--  · 멤버는 수락하는 순간의 명단으로 고정 (중간에 들어오고 나가도 점수에 영향 없음)
--  · 이긴 크루는 끝난 뒤 2일 안에 벌칙 운동(종목·하루 양)을 정함 → 다음 날부터 2일 동안
--  · 진 크루 멤버 절반 이상(올림)이 2일 모두 해내면 벌칙 성공
--  · 실패하면 이긴 크루가 2일 안에 진 크루 이름을 2일 동안 바꿀 수 있음 (원래 이름은 함께 보임)
--  · 한 크루는 한 번에 대결 하나만. 수락 안 된 도전은 2일 뒤 저절로 취소
alter table public.crews add column if not exists alias text;
alter table public.crews add column if not exists alias_until date;

create table if not exists public.crew_battles (
  id bigint generated always as identity primary key,
  a_crew bigint not null references public.crews(id) on delete cascade,  -- 도전한 크루
  b_crew bigint not null references public.crews(id) on delete cascade,  -- 도전받은 크루
  exercise text not null references public.exercises(code),
  status text not null default 'pending' check (status in ('pending', 'active', 'settle', 'closed', 'declined', 'cancelled')),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  start_day date, end_day date,
  winner bigint,                      -- 이긴 크루 id (무승부면 null)
  a_avg numeric, b_avg numeric,
  pen_ex text references public.exercises(code), pen_amount numeric,
  pen_start date, pen_end date, pen_met boolean,
  renamed boolean not null default false,
  closed_at timestamptz,
  check (a_crew <> b_crew)
);
create table if not exists public.crew_battle_members (
  battle_id bigint not null references public.crew_battles(id) on delete cascade,
  crew_id bigint not null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  primary key (battle_id, user_id)
);
alter table public.crew_battles enable row level security;
alter table public.crew_battle_members enable row level security;
revoke all on public.crew_battles, public.crew_battle_members from anon, authenticated;

-- 크루가 지금 보여 주는 이름 (이름 바꾸기 벌칙 중이면 바뀐 이름)
create or replace function public.crew_shown(c public.crews) returns text
language sql stable as $$
  select case when c.alias is not null and c.alias_until >= public.kst_today() then c.alias else c.name end
$$;

-- 그 크루의 1인당 평균 (대결 기간, 고정 명단 기준)
create or replace function public.battle_avg(b public.crew_battles, cid bigint) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((
    select sum(w.amount) from public.workouts w
      join public.crew_battle_members m on m.user_id = w.user_id and m.battle_id = b.id and m.crew_id = cid
     where w.exercise = b.exercise
       and (w.created_at at time zone 'Asia/Seoul')::date between b.start_day and b.end_day
  ), 0) / greatest((select count(*) from public.crew_battle_members where battle_id = b.id and crew_id = cid), 1)
$$;

-- 그날 벌칙을 해낸 진 크루 멤버 수
create or replace function public.battle_pen_done(b public.crew_battles, d date) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.crew_battle_members m
   where m.battle_id = b.id and m.crew_id <> b.winner
     and (select coalesce(sum(w.amount), 0) from public.workouts w
           where w.user_id = m.user_id and w.exercise = b.pen_ex
             and (w.created_at at time zone 'Asia/Seoul')::date = d) >= b.pen_amount
$$;

create or replace function public.battle_pen_need(b public.crew_battles) returns int
language sql stable security definer set search_path = public as $$
  select ceil(count(*) / 2.0)::int from public.crew_battle_members where battle_id = b.id and crew_id <> b.winner
$$;

-- 날짜가 지나면 대결 단계를 넘김 (화면을 열 때마다 불림)
create or replace function public.battle_tick(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare b public.crew_battles; t date := public.kst_today(); ok int;
begin
  select * into b from public.crew_battles where id = p_id for update;
  if not found then return; end if;
  if b.status = 'pending' and b.created_at < now() - interval '2 days' then
    update public.crew_battles set status = 'cancelled', closed_at = now() where id = b.id; return;
  end if;
  if b.status = 'active' and t > b.end_day then
    b.a_avg := public.battle_avg(b, b.a_crew); b.b_avg := public.battle_avg(b, b.b_crew);
    b.winner := case when b.a_avg > b.b_avg then b.a_crew when b.b_avg > b.a_avg then b.b_crew end;
    update public.crew_battles set a_avg = b.a_avg, b_avg = b.b_avg, winner = b.winner,
      status = case when b.winner is null then 'closed' else 'settle' end,
      closed_at = case when b.winner is null then now() end
     where id = b.id;
    if b.winner is null then return; end if;
    b.status := 'settle';
  end if;
  if b.status <> 'settle' then return; end if;
  if b.pen_ex is null then
    if t > b.end_day + 2 then update public.crew_battles set status = 'closed', closed_at = now() where id = b.id; end if;
    return;
  end if;
  if b.pen_met is null and t > b.pen_end then
    select count(*) into ok from public.crew_battle_members m
     where m.battle_id = b.id and m.crew_id <> b.winner
       and not exists (
         select 1 from generate_series(b.pen_start, b.pen_end, interval '1 day') g(d)
          where (select coalesce(sum(w.amount), 0) from public.workouts w
                  where w.user_id = m.user_id and w.exercise = b.pen_ex
                    and (w.created_at at time zone 'Asia/Seoul')::date = g.d::date) < b.pen_amount);
    b.pen_met := ok >= public.battle_pen_need(b);
    update public.crew_battles set pen_met = b.pen_met,
      status = case when b.pen_met then 'closed' else status end,
      closed_at = case when b.pen_met then now() end
     where id = b.id;
    if b.pen_met then return; end if;
  end if;
  if b.pen_met = false and t > b.pen_end + 2 then
    update public.crew_battles set status = 'closed', closed_at = now() where id = b.id;
  end if;
end $$;

-- 크루의 진행 중 대결 (단계를 먼저 넘겨 보고 돌려줌)
create or replace function public.crew_open_battle(cid bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare r record; res bigint;
begin
  for r in select id from public.crew_battles where (a_crew = cid or b_crew = cid) and status in ('pending', 'active', 'settle') loop
    perform public.battle_tick(r.id);
  end loop;
  select id into res from public.crew_battles
   where (a_crew = cid or b_crew = cid) and status in ('pending', 'active', 'settle') order by id desc limit 1;
  return res;
end $$;

create or replace function public.my_crew_id() returns bigint
language sql stable security definer set search_path = public as $$
  select crew_id from public.crew_members where user_id = auth.uid()
$$;

revoke execute on function public.crew_shown(public.crews), public.battle_avg(public.crew_battles, bigint),
  public.battle_pen_done(public.crew_battles, date), public.battle_pen_need(public.crew_battles),
  public.battle_tick(bigint), public.crew_open_battle(bigint), public.my_crew_id() from public, anon, authenticated;

-- 도전하기: 상대 크루 초대 코드 + 종목
create or replace function public.crew_battle_challenge(p_code text, p_exercise text) returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); mine bigint; opp public.crews; nid bigint;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  mine := public.my_crew_id();
  if mine is null then raise exception '크루에 들어가야 대결할 수 있어요'; end if;
  select * into opp from public.crews where code = upper(btrim(coalesce(p_code, '')));
  if not found then raise exception '상대 크루 초대 코드를 찾을 수 없어요'; end if;
  if opp.id = mine then raise exception '우리 크루와는 대결할 수 없어요'; end if;
  if not exists (select 1 from public.exercises where code = p_exercise) then raise exception '종목을 골라 주세요'; end if;
  perform 1 from public.crews where id in (mine, opp.id) order by id for update;
  if public.crew_open_battle(mine) is not null then raise exception '우리 크루는 이미 대결 중이에요'; end if;
  if public.crew_open_battle(opp.id) is not null then raise exception '상대 크루가 이미 다른 대결 중이에요'; end if;
  if (select count(*) from public.crew_battles where a_crew = mine and created_at > now() - interval '1 day') >= 5 then
    raise exception '도전은 하루에 5번까지 할 수 있어요';
  end if;
  insert into public.crew_battles (a_crew, b_crew, exercise, created_by) values (mine, opp.id, p_exercise, me) returning id into nid;
  return nid;
end $$;

-- 도전 수락·거절 (도전받은 크루 멤버)
create or replace function public.crew_battle_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.crew_battles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.battle_tick(p_id);
  select * into b from public.crew_battles where id = p_id for update;
  if not found or b.b_crew is distinct from public.my_crew_id() then raise exception '우리 크루가 받은 도전이 아니에요'; end if;
  if b.status <> 'pending' then raise exception '이미 끝났거나 시작된 도전이에요'; end if;
  if not p_accept then
    update public.crew_battles set status = 'declined', closed_at = now() where id = b.id; return;
  end if;
  update public.crew_battles set status = 'active', start_day = public.kst_today(), end_day = public.kst_today() + 2 where id = b.id;
  insert into public.crew_battle_members (battle_id, crew_id, user_id)
    select b.id, crew_id, user_id from public.crew_members where crew_id in (b.a_crew, b.b_crew);
end $$;

-- 보낸 도전 취소 (수락 전, 도전한 크루 멤버)
create or replace function public.crew_battle_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.crew_battles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into b from public.crew_battles where id = p_id for update;
  if not found or b.a_crew is distinct from public.my_crew_id() then raise exception '우리 크루가 보낸 도전이 아니에요'; end if;
  if b.status <> 'pending' then raise exception '이미 시작됐거나 끝난 도전이에요'; end if;
  update public.crew_battles set status = 'cancelled', closed_at = now() where id = b.id;
end $$;

-- 벌칙 정하기 (이긴 크루 멤버, 끝난 뒤 2일 안에 한 번)
-- 하루 양 상한: 회 200 · km 10 · 분 60 · 초 600 (무리한 벌칙 방지)
create or replace function public.crew_battle_penalty(p_id bigint, p_exercise text, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.crew_battles; u text; cap numeric;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.battle_tick(p_id);
  select * into b from public.crew_battles where id = p_id for update;
  if not found or b.status <> 'settle' or b.winner is distinct from public.my_crew_id() then raise exception '이긴 크루만 벌칙을 정할 수 있어요'; end if;
  if b.pen_ex is not null then raise exception '벌칙은 이미 정해졌어요'; end if;
  select unit into u from public.exercises where code = p_exercise;
  if u is null then raise exception '벌칙 종목을 골라 주세요'; end if;
  cap := case u when '회' then 200 when 'km' then 10 when '분' then 60 when '초' then 600 else 100 end;
  if p_amount is null or p_amount <= 0 or p_amount > cap then
    raise exception '벌칙은 하루 % % 이하로 정해 주세요', cap, u;
  end if;
  update public.crew_battles set pen_ex = p_exercise, pen_amount = p_amount,
    pen_start = public.kst_today() + 1, pen_end = public.kst_today() + 2 where id = b.id;
end $$;

-- 이름 바꾸기 (벌칙 실패 시, 이긴 크루 멤버가 한 번, 2일 동안)
create or replace function public.crew_battle_rename(p_id bigint, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.crew_battles; n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); loser bigint;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.battle_tick(p_id);
  select * into b from public.crew_battles where id = p_id for update;
  if not found or b.status <> 'settle' or b.pen_met is distinct from false or b.winner is distinct from public.my_crew_id() then
    raise exception '지금은 이름을 바꿀 수 없어요';
  end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  if lower(replace(n, ' ', '')) ~ '(씨발|시발|병신|개새|좆|존나|니미|애미|애비|느금|fuck|shit|bitch)' then
    raise exception '욕설은 쓸 수 없어요. 재치 있게 지어 주세요';
  end if;
  loser := case when b.winner = b.a_crew then b.b_crew else b.a_crew end;
  update public.crews set alias = n, alias_until = public.kst_today() + 1 where id = loser;
  update public.crew_battles set renamed = true, status = 'closed', closed_at = now() where id = b.id;
end $$;

-- 내 크루 대결 상태
create or replace function public.my_battle() returns json
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); mine bigint; bid bigint; b public.crew_battles; us public.crews; them public.crews; t date := public.kst_today(); our_avg numeric; their_avg numeric;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  mine := public.my_crew_id();
  if mine is null then return null; end if;
  bid := public.crew_open_battle(mine);
  if bid is null then
    select id into bid from public.crew_battles
     where (a_crew = mine or b_crew = mine) and status in ('closed', 'declined') and closed_at > now() - interval '2 days'
     order by closed_at desc limit 1;
  end if;
  if bid is null then return null; end if;
  select * into b from public.crew_battles where id = bid;
  select * into us from public.crews where id = mine;
  select * into them from public.crews where id = case when b.a_crew = mine then b.b_crew else b.a_crew end;
  if b.status = 'active' then
    our_avg := public.battle_avg(b, mine); their_avg := public.battle_avg(b, them.id);
  else
    our_avg := case when b.a_crew = mine then b.a_avg else b.b_avg end;
    their_avg := case when b.a_crew = mine then b.b_avg else b.a_avg end;
  end if;
  return json_build_object(
    'id', b.id, 'status', b.status, 'incoming', b.status = 'pending' and b.b_crew = mine,
    'us', json_build_object('name', public.crew_shown(us), 'avg', round(our_avg, 1),
            'n', (select count(*) from public.crew_battle_members where battle_id = b.id and crew_id = mine)),
    'them', json_build_object('name', public.crew_shown(them), 'avg', round(their_avg, 1),
            'n', (select count(*) from public.crew_battle_members where battle_id = b.id and crew_id = them.id)),
    'exercise', b.exercise, 'today', t, 'start_day', b.start_day, 'end_day', b.end_day,
    'result', case when b.start_day is null or b.status = 'active' then null
                   when b.winner is null then 'draw' when b.winner = mine then 'win' else 'lose' end,
    'pen_deadline', b.end_day + 2,
    'pen_ex', b.pen_ex, 'pen_amount', b.pen_amount, 'pen_start', b.pen_start, 'pen_end', b.pen_end,
    'pen_need', case when b.winner is not null then public.battle_pen_need(b) end,
    'pen_done_today', case when b.pen_ex is not null and t between b.pen_start and b.pen_end then public.battle_pen_done(b, t) end,
    'pen_done_first', case when b.pen_ex is not null and t > b.pen_start then public.battle_pen_done(b, b.pen_start) end,
    'pen_met', b.pen_met, 'renamed', b.renamed,
    'rename_deadline', b.pen_end + 2
  );
end $$;

revoke execute on function public.crew_battle_challenge(text, text), public.crew_battle_respond(bigint, boolean),
  public.crew_battle_cancel(bigint), public.crew_battle_penalty(bigint, text, numeric),
  public.crew_battle_rename(bigint, text), public.my_battle() from public, anon;
grant execute on function public.crew_battle_challenge(text, text), public.crew_battle_respond(bigint, boolean),
  public.crew_battle_cancel(bigint), public.crew_battle_penalty(bigint, text, numeric),
  public.crew_battle_rename(bigint, text), public.my_battle() to authenticated;

-- 내 크루: 바뀐 이름이 있으면 함께 알려 줌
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
    'id', cr.id, 'name', public.crew_shown(cr), 'real_name', cr.name, 'code', cr.code, 'streak', streak,
    'alias_until', case when public.crew_shown(cr) <> cr.name then cr.alias_until end,
    'members', (select json_agg(json_build_object(
        'nickname', p.nickname, 'me', m.user_id = me,
        'today', public.kst_today() in (select public.active_days(m.user_id))
      ) order by m.joined_at)
      from public.crew_members m join public.profiles p on p.id = m.user_id where m.crew_id = cr.id)
  );
end $$;

-- 프로필의 크루 이름도 바뀐 이름으로
create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요'; end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select public.crew_shown(c) from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id)
  );
end $$;

-- 축하 카드: "나도 오늘 할래"를 위해 그 사람의 가장 최근 인증도 함께
create or replace function public.recent_highlights() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); res json;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if not public.has_entered() then return '[]'::json; end if;
  select coalesce(json_agg(json_build_object(
           'user_id', x.id, 'nickname', x.nickname, 'n', x.n, 'day', x.day, 'me', x.id = me,
           'wid', lw.id, 'exercise', lw.exercise, 'amount', lw.amount)
         order by x.day desc, x.n desc), '[]'::json)
    into res
    from (
      select p.id, p.nickname, (h->>'n')::int as n, (h->>'day')::date as day
        from public.profiles p
        cross join lateral json_array_elements(public.highlights_of(p.id)) h
       where p.id in (
               select user_id from public.workouts where created_at >= public.kst_start() - interval '1 day'
               union
               select user_id from public.rest_passes where day >= public.kst_today() - 1)
         and (h->>'day')::date >= public.kst_today() - 1
       order by 4 desc, 3 desc
       limit 20
    ) x
    left join lateral (select w.id, w.exercise, w.amount from public.workouts w where w.user_id = x.id order by w.created_at desc limit 1) lw on true;
  return res;
end $$;

-- 19) 팔로우 + 땀 메시지 ----------------------------------------------------
-- 팔로우: 인스타그램처럼 한쪽만 눌러도 됨 (승인 없음).
--   "오늘의 피드는 땀으로 열려요"는 그대로: 팔로우해도 오늘 입장(인증·휴식일 패스) 전에는 안 보임.
--   입장한 뒤 피드의 '팔로잉' 탭에서 팔로우한 사람 글만 모아 볼 수 있음.
--   응원·댓글은 지금처럼 그 운동을 같은 양 이상 해야 열림.
-- 땀 메시지: 그 사람의 운동을 같은 양 이상 해낸 사람만 그 글 주인에게 보낼 수 있음 (글 하나에 3번까지).
--   받은 사람은 메시지마다 한 번 답장할 수 있음 (답장에는 다시 답장 불가 → 채팅방이 되지 않게).
create table if not exists public.follows (
  follower uuid not null references public.profiles(id) on delete cascade,
  followee uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower, followee),
  check (follower <> followee)
);
create index if not exists follows_followee on public.follows (followee);
alter table public.follows enable row level security;
revoke all on public.follows from anon, authenticated;

create or replace function public.is_following(u uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (select 1 from public.follows where follower = auth.uid() and followee = u)
$$;
revoke execute on function public.is_following(uuid) from public, anon, authenticated;

-- 팔로우 / 그만하기
create or replace function public.follow_user(p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user = me then raise exception '나를 팔로우할 수는 없어요'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception '프로필을 찾을 수 없어요'; end if;
  if (select count(*) from public.follows where follower = me) >= 500 then raise exception '팔로우는 500명까지예요'; end if;
  insert into public.follows (follower, followee) values (me, p_user) on conflict do nothing;
end $$;
create or replace function public.unfollow_user(p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  delete from public.follows where follower = auth.uid() and followee = p_user;
end $$;

-- 내가 팔로우하는 사람 (오늘 인증했는지도)
create or replace function public.my_following() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  return coalesce((select json_agg(json_build_object('id', p.id, 'nickname', p.nickname,
            'today', exists (select 1 from public.workouts w where w.user_id = p.id and w.created_at >= public.kst_start()))
          order by f.created_at desc)
    from public.follows f join public.profiles p on p.id = f.followee where f.follower = me), '[]'::json);
end $$;

-- 팔로워·팔로잉 목록 (그 프로필을 볼 수 있는 사람만)
create or replace function public.follow_list(p_user uuid, p_kind text) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  if p_kind = 'followers' then
    return coalesce((select json_agg(json_build_object('id', p.id, 'nickname', p.nickname) order by f.created_at desc)
      from public.follows f join public.profiles p on p.id = f.follower where f.followee = p_user), '[]'::json);
  end if;
  return coalesce((select json_agg(json_build_object('id', p.id, 'nickname', p.nickname) order by f.created_at desc)
    from public.follows f join public.profiles p on p.id = f.followee where f.follower = p_user), '[]'::json);
end $$;

-- 프로필: 팔로워·팔로잉 수, 내가 팔로우 중인지 (남의 프로필은 지금처럼 오늘 입장한 뒤에만)
create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select public.crew_shown(c) from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id),
    'followers', (select count(*) from public.follows where followee = p.id),
    'following', (select count(*) from public.follows where follower = p.id),
    'i_follow', exists (select 1 from public.follows where follower = me and followee = p.id),
    'follows_me', exists (select 1 from public.follows where follower = p.id and followee = me)
  );
end $$;

-- 땀 메시지
create table if not exists public.sweat_messages (
  id bigint generated always as identity primary key,
  from_user uuid not null references public.profiles(id) on delete cascade,
  to_user uuid not null references public.profiles(id) on delete cascade,
  workout_id bigint references public.workouts(id) on delete set null,
  reply_to bigint references public.sweat_messages(id) on delete set null,
  body text not null check (char_length(body) between 1 and 200),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  check (from_user <> to_user)
);
create index if not exists sweat_messages_to on public.sweat_messages (to_user, created_at desc);
alter table public.sweat_messages enable row level security;
revoke all on public.sweat_messages from anon, authenticated;

-- 그 사람의 운동을 같은 양 이상 해낸 뒤에만 보낼 수 있음
create or replace function public.send_sweat_message(p_workout bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); owner uuid; b text := btrim(coalesce(p_body, ''));
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if char_length(b) < 1 or char_length(b) > 200 then raise exception '메시지는 200자 이내로 써 주세요'; end if;
  select user_id into owner from public.workouts where id = p_workout;
  if owner is null then raise exception '인증 글을 찾을 수 없어요'; end if;
  if owner = me then raise exception '내 글에는 메시지를 보낼 수 없어요'; end if;
  if not public.can_react(p_workout) then raise exception '이 운동을 같은 양 이상 해내야 메시지를 보낼 수 있어요'; end if;
  if (select count(*) from public.sweat_messages where from_user = me and workout_id = p_workout and reply_to is null) >= 3 then
    raise exception '한 인증 글에는 메시지를 3번까지 보낼 수 있어요';
  end if;
  if (select count(*) from public.sweat_messages where from_user = me and created_at > now() - interval '1 day') >= 50 then
    raise exception '메시지는 하루 50개까지 보낼 수 있어요';
  end if;
  insert into public.sweat_messages (from_user, to_user, workout_id, body) values (me, owner, p_workout, b);
end $$;

-- 받은 메시지에 한 번 답장
create or replace function public.reply_sweat_message(p_msg bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m public.sweat_messages; b text := btrim(coalesce(p_body, ''));
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if char_length(b) < 1 or char_length(b) > 200 then raise exception '답장은 200자 이내로 써 주세요'; end if;
  select * into m from public.sweat_messages where id = p_msg;
  if not found or m.to_user <> me then raise exception '내가 받은 메시지가 아니에요'; end if;
  if m.reply_to is not null then raise exception '답장에는 다시 답장할 수 없어요'; end if;
  if exists (select 1 from public.sweat_messages where reply_to = m.id) then raise exception '이미 답장했어요'; end if;
  insert into public.sweat_messages (from_user, to_user, workout_id, reply_to, body) values (me, m.from_user, m.workout_id, m.id, b);
end $$;

-- 받은 메시지 (최근 50개)
create or replace function public.my_messages() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  return json_build_object(
    'unread', (select count(*) from public.sweat_messages where to_user = me and read_at is null),
    'items', coalesce((select json_agg(x order by x.created_at desc) from (
      select m.id, m.from_user, p.nickname, m.body, m.created_at, m.read_at is null as unread,
             m.reply_to is not null as is_reply,
             (select o.body from public.sweat_messages o where o.id = m.reply_to) as original,
             exists (select 1 from public.sweat_messages r where r.reply_to = m.id) as replied,
             w.exercise, w.amount
        from public.sweat_messages m
        join public.profiles p on p.id = m.from_user
        left join public.workouts w on w.id = m.workout_id
       where m.to_user = me
       order by m.created_at desc limit 50) x), '[]'::json)
  );
end $$;

create or replace function public.read_sweat_messages() returns void
language sql security definer set search_path = public as $$
  update public.sweat_messages set read_at = now() where to_user = auth.uid() and read_at is null
$$;

revoke execute on function public.follow_user(uuid), public.unfollow_user(uuid), public.my_following(), public.follow_list(uuid, text),
  public.send_sweat_message(bigint, text), public.reply_sweat_message(bigint, text), public.my_messages(), public.read_sweat_messages() from public, anon;
grant execute on function public.follow_user(uuid), public.unfollow_user(uuid), public.my_following(), public.follow_list(uuid, text),
  public.send_sweat_message(bigint, text), public.reply_sweat_message(bigint, text), public.my_messages(), public.read_sweat_messages() to authenticated;

-- 20) 내 입장 난이도 ---------------------------------------------------------
-- 피드에 들어가는 입장 운동은 누구나 꼭 해야 함 (휴식일 패스는 그대로).
-- 지금 기준(종목별 entry_min)이 가장 낮은 난이도이고, 각자 종목별로 자유롭게 올릴 수 있음.
-- 올린 기준은 바로 적용됨. 기본값으로 되돌리면(= 기준 이하로 저장) 내 설정이 지워짐.
create table if not exists public.user_entry_min (
  user_id uuid not null references public.profiles(id) on delete cascade,
  exercise text not null references public.exercises(code) on delete cascade,
  amount numeric not null check (amount > 0),
  primary key (user_id, exercise)
);
alter table public.user_entry_min enable row level security;
revoke all on public.user_entry_min from anon, authenticated;

-- 입장 판단: 한 번에 올린 양이 max(기본 기준, 내 기준) 이상이면 입장
create or replace function public.has_entered() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    exists (select 1 from public.workouts w
              join public.exercises e on e.code = w.exercise
              left join public.user_entry_min u on u.user_id = w.user_id and u.exercise = w.exercise
            where w.user_id = auth.uid() and w.created_at >= public.kst_start()
              and w.amount >= greatest(e.entry_min, coalesce(u.amount, 0)))
    or exists (select 1 from public.rest_passes r where r.user_id = auth.uid() and r.day = public.kst_today())
  )
$$;

-- 상한 (무리 방지): 회 1000 · km 50 · 분 300 · 초 3600
create or replace function public.entry_cap(u text) returns numeric
language sql immutable as $$
  select case u when '회' then 1000 when 'km' then 50 when '분' then 300 when '초' then 3600 else 1000 end
$$;

-- 종목 하나의 내 기준 바꾸기
create or replace function public.set_my_entry(p_exercise text, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); e public.exercises;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into e from public.exercises where code = p_exercise;
  if not found then raise exception '종목을 찾을 수 없어요'; end if;
  if p_amount is null or p_amount <= e.entry_min then
    delete from public.user_entry_min where user_id = me and exercise = p_exercise; return;
  end if;
  if p_amount > public.entry_cap(e.unit) then
    raise exception '입장 기준은 % % 이하로 정해 주세요', public.entry_cap(e.unit), e.unit;
  end if;
  insert into public.user_entry_min (user_id, exercise, amount) values (me, p_exercise, p_amount)
  on conflict (user_id, exercise) do update set amount = excluded.amount;
end $$;

-- 기본 종목 전체를 기본의 N배로 (1이면 기본으로 되돌림)
create or replace function public.set_my_entry_level(p_mult numeric) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_mult is null or p_mult < 1 or p_mult > 10 then raise exception '배수는 1~10 사이로 골라 주세요'; end if;
  delete from public.user_entry_min u using public.exercises e where u.user_id = me and u.exercise = e.code and e.is_preset;
  if p_mult > 1 then
    insert into public.user_entry_min (user_id, exercise, amount)
      select me, code, least(round(entry_min * p_mult, 1), public.entry_cap(unit)) from public.exercises where is_preset;
  end if;
end $$;

-- 내 기준 (바꾼 종목만)
create or replace function public.my_entry() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_object_agg(exercise, amount), '{}'::json) from public.user_entry_min where user_id = auth.uid()
$$;

revoke execute on function public.set_my_entry(text, numeric), public.set_my_entry_level(numeric), public.my_entry() from public, anon;
grant execute on function public.set_my_entry(text, numeric), public.set_my_entry_level(numeric), public.my_entry() to authenticated;

-- 21) 1:1 대결 ---------------------------------------------------------------
-- 규칙 (크루 대결과 같은 흐름, 사람 대 사람)
--  · 친구 프로필에서 종목을 골라 도전 → 상대가 수락하면 그날부터 3일 (오늘 포함)
--  · 그 종목 3일 합계가 많은 사람이 승리 (같으면 무승부)
--  · 이긴 사람은 끝난 뒤 2일 안에 벌칙 운동(종목·하루 양)을 정함 → 다음 날부터 2일 동안 매일
--  · 진 사람이 2일 모두 해내면 끝. 못 하면 이긴 사람이 2일 안에 진 사람에게 "칭호"를 2일 동안 붙일 수 있음
--    (닉네임 옆에 작게 보임. 닉네임 자체는 안 바뀜)
--  · 같은 두 사람 사이엔 대결 하나만, 한 사람은 동시에 3개까지. 수락 안 된 도전은 2일 뒤 저절로 취소
create table if not exists public.duels (
  id bigint generated always as identity primary key,
  a_user uuid not null references public.profiles(id) on delete cascade,  -- 도전한 사람
  b_user uuid not null references public.profiles(id) on delete cascade,  -- 도전받은 사람
  exercise text not null references public.exercises(code),
  status text not null default 'pending' check (status in ('pending', 'active', 'settle', 'closed', 'declined', 'cancelled')),
  created_at timestamptz not null default now(),
  start_day date, end_day date,
  winner uuid,
  a_total numeric, b_total numeric,
  pen_ex text references public.exercises(code), pen_amount numeric,
  pen_start date, pen_end date, pen_met boolean,
  titled boolean not null default false,
  closed_at timestamptz,
  check (a_user <> b_user)
);
create index if not exists duels_a on public.duels (a_user);
create index if not exists duels_b on public.duels (b_user);
alter table public.duels enable row level security;
revoke all on public.duels from anon, authenticated;

create table if not exists public.user_titles (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  title text not null,
  until date not null,
  by_user uuid references public.profiles(id) on delete set null
);
alter table public.user_titles enable row level security;
revoke all on public.user_titles from anon, authenticated;

-- 지금 붙어 있는 칭호 (없으면 null)
create or replace function public.title_of(u uuid) returns text
language sql stable security definer set search_path = public as $$
  select title from public.user_titles where user_id = u and until >= public.kst_today()
$$;
grant execute on function public.title_of(uuid) to authenticated;
revoke execute on function public.title_of(uuid) from public, anon;

create or replace function public.duel_total(d public.duels, u uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) from public.workouts
   where user_id = u and exercise = d.exercise
     and (created_at at time zone 'Asia/Seoul')::date between d.start_day and d.end_day
$$;

create or replace function public.duel_pen_done(d public.duels, day date) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) >= d.pen_amount from public.workouts
   where user_id = case when d.winner = d.a_user then d.b_user else d.a_user end
     and exercise = d.pen_ex and (created_at at time zone 'Asia/Seoul')::date = day
$$;

create or replace function public.duel_tick(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare d public.duels; t date := public.kst_today();
begin
  select * into d from public.duels where id = p_id for update;
  if not found then return; end if;
  if d.status = 'pending' and d.created_at < now() - interval '2 days' then
    update public.duels set status = 'cancelled', closed_at = now() where id = d.id; return;
  end if;
  if d.status = 'active' and t > d.end_day then
    d.a_total := public.duel_total(d, d.a_user); d.b_total := public.duel_total(d, d.b_user);
    d.winner := case when d.a_total > d.b_total then d.a_user when d.b_total > d.a_total then d.b_user end;
    update public.duels set a_total = d.a_total, b_total = d.b_total, winner = d.winner,
      status = case when d.winner is null then 'closed' else 'settle' end,
      closed_at = case when d.winner is null then now() end
     where id = d.id;
    if d.winner is null then return; end if;
    d.status := 'settle';
  end if;
  if d.status <> 'settle' then return; end if;
  if d.pen_ex is null then
    if t > d.end_day + 2 then update public.duels set status = 'closed', closed_at = now() where id = d.id; end if;
    return;
  end if;
  if d.pen_met is null and t > d.pen_end then
    d.pen_met := public.duel_pen_done(d, d.pen_start) and public.duel_pen_done(d, d.pen_end);
    update public.duels set pen_met = d.pen_met,
      status = case when d.pen_met then 'closed' else status end,
      closed_at = case when d.pen_met then now() end
     where id = d.id;
    if d.pen_met then return; end if;
  end if;
  if d.pen_met = false and t > d.pen_end + 2 then
    update public.duels set status = 'closed', closed_at = now() where id = d.id;
  end if;
end $$;

-- 나와 관련된 진행 중 대결을 모두 한 단계씩 넘김
create or replace function public.duel_tick_mine(u uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from public.duels where (a_user = u or b_user = u) and status in ('pending', 'active', 'settle') loop
    perform public.duel_tick(r.id);
  end loop;
end $$;

revoke execute on function public.duel_total(public.duels, uuid), public.duel_pen_done(public.duels, date),
  public.duel_tick(bigint), public.duel_tick_mine(uuid) from public, anon, authenticated;

-- 도전하기
create or replace function public.duel_challenge(p_user uuid, p_exercise text) returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); nid bigint;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user is null or p_user = me then raise exception '나와는 대결할 수 없어요'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception '상대를 찾을 수 없어요'; end if;
  if not exists (select 1 from public.exercises where code = p_exercise) then raise exception '종목을 골라 주세요'; end if;
  perform public.duel_tick_mine(me); perform public.duel_tick_mine(p_user);
  if exists (select 1 from public.duels where status in ('pending', 'active', 'settle')
               and ((a_user = me and b_user = p_user) or (a_user = p_user and b_user = me))) then
    raise exception '이 친구와는 이미 대결 중이에요';
  end if;
  if (select count(*) from public.duels where status in ('pending', 'active', 'settle') and (a_user = me or b_user = me)) >= 3 then
    raise exception '1:1 대결은 동시에 3개까지 할 수 있어요';
  end if;
  if (select count(*) from public.duels where status in ('pending', 'active', 'settle') and (a_user = p_user or b_user = p_user)) >= 3 then
    raise exception '상대가 이미 대결을 3개 하고 있어요';
  end if;
  if (select count(*) from public.duels where a_user = me and created_at > now() - interval '1 day') >= 10 then
    raise exception '도전은 하루에 10번까지 할 수 있어요';
  end if;
  insert into public.duels (a_user, b_user, exercise) values (me, p_user, p_exercise) returning id into nid;
  return nid;
end $$;

create or replace function public.duel_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); d public.duels;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.duel_tick(p_id);
  select * into d from public.duels where id = p_id for update;
  if not found or d.b_user <> me then raise exception '내가 받은 도전이 아니에요'; end if;
  if d.status <> 'pending' then raise exception '이미 끝났거나 시작된 도전이에요'; end if;
  if not p_accept then update public.duels set status = 'declined', closed_at = now() where id = d.id; return; end if;
  if (select count(*) from public.duels where status in ('active', 'settle') and (a_user = me or b_user = me)) >= 3 then
    raise exception '1:1 대결은 동시에 3개까지 할 수 있어요';
  end if;
  update public.duels set status = 'active', start_day = public.kst_today(), end_day = public.kst_today() + 2 where id = d.id;
end $$;

create or replace function public.duel_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); d public.duels;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  select * into d from public.duels where id = p_id for update;
  if not found or d.a_user <> me then raise exception '내가 보낸 도전이 아니에요'; end if;
  if d.status <> 'pending' then raise exception '이미 시작됐거나 끝난 도전이에요'; end if;
  update public.duels set status = 'cancelled', closed_at = now() where id = d.id;
end $$;

-- 벌칙 정하기 (이긴 사람, 끝난 뒤 2일 안에 한 번). 상한: 회 200 · km 10 · 분 60 · 초 600
create or replace function public.duel_penalty(p_id bigint, p_exercise text, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); d public.duels; u text; cap numeric;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.duel_tick(p_id);
  select * into d from public.duels where id = p_id for update;
  if not found or d.status <> 'settle' or d.winner is distinct from me then raise exception '이긴 사람만 벌칙을 정할 수 있어요'; end if;
  if d.pen_ex is not null then raise exception '벌칙은 이미 정해졌어요'; end if;
  select unit into u from public.exercises where code = p_exercise;
  if u is null then raise exception '벌칙 종목을 골라 주세요'; end if;
  cap := case u when '회' then 200 when 'km' then 10 when '분' then 60 when '초' then 600 else 100 end;
  if p_amount is null or p_amount <= 0 or p_amount > cap then raise exception '벌칙은 하루 % % 이하로 정해 주세요', cap, u; end if;
  update public.duels set pen_ex = p_exercise, pen_amount = p_amount,
    pen_start = public.kst_today() + 1, pen_end = public.kst_today() + 2 where id = d.id;
end $$;

-- 칭호 붙이기 (벌칙 실패 시, 이긴 사람이 한 번, 2일 동안)
create or replace function public.duel_title(p_id bigint, p_title text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); d public.duels; n text := btrim(regexp_replace(coalesce(p_title, ''), '\s+', ' ', 'g')); loser uuid;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.duel_tick(p_id);
  select * into d from public.duels where id = p_id for update;
  if not found or d.status <> 'settle' or d.pen_met is distinct from false or d.winner is distinct from me then
    raise exception '지금은 칭호를 붙일 수 없어요';
  end if;
  if char_length(n) < 1 or char_length(n) > 12 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '칭호는 12자 이내 한글·영문·숫자로 써 주세요';
  end if;
  if lower(replace(n, ' ', '')) ~ '(씨발|시발|병신|개새|좆|존나|니미|애미|애비|느금|fuck|shit|bitch)' then
    raise exception '욕설은 쓸 수 없어요. 재치 있게 지어 주세요';
  end if;
  loser := case when d.winner = d.a_user then d.b_user else d.a_user end;
  insert into public.user_titles (user_id, title, until, by_user) values (loser, n, public.kst_today() + 1, me)
  on conflict (user_id) do update set title = excluded.title, until = excluded.until, by_user = excluded.by_user;
  update public.duels set titled = true, status = 'closed', closed_at = now() where id = d.id;
end $$;

-- 내 1:1 대결 목록 (진행 중 + 최근 2일 안에 끝난 것)
create or replace function public.my_duels() returns json
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t date := public.kst_today();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.duel_tick_mine(me);
  return coalesce((select json_agg(x order by x.ord, x.id desc) from (
    select d.id, d.status, d.exercise, t as today, d.start_day, d.end_day,
           case when d.status in ('pending', 'active', 'settle') then 0 else 1 end as ord,
           d.status = 'pending' and d.b_user = me as incoming,
           o.id as them_id, o.nickname as them,
           case when d.status = 'active' then public.duel_total(d, me)
                when d.a_user = me then d.a_total else d.b_total end as my_total,
           case when d.status = 'active' then public.duel_total(d, o.id)
                when d.a_user = me then d.b_total else d.a_total end as their_total,
           case when d.start_day is null or d.status = 'active' then null
                when d.winner is null then 'draw' when d.winner = me then 'win' else 'lose' end as result,
           d.end_day + 2 as pen_deadline, d.pen_ex, d.pen_amount, d.pen_start, d.pen_end, d.pen_met,
           case when d.pen_ex is not null and t between d.pen_start and d.pen_end then public.duel_pen_done(d, t) end as pen_done_today,
           case when d.pen_ex is not null and t > d.pen_start then public.duel_pen_done(d, d.pen_start) end as pen_done_first,
           d.titled, d.pen_end + 2 as title_deadline
      from public.duels d
      join public.profiles o on o.id = case when d.a_user = me then d.b_user else d.a_user end
     where (d.a_user = me or d.b_user = me)
       and (d.status in ('pending', 'active', 'settle')
            or (d.status in ('closed', 'declined') and d.closed_at > now() - interval '2 days'))
  ) x), '[]'::json);
end $$;

revoke execute on function public.duel_challenge(uuid, text), public.duel_respond(bigint, boolean), public.duel_cancel(bigint),
  public.duel_penalty(bigint, text, numeric), public.duel_title(bigint, text), public.my_duels() from public, anon;
grant execute on function public.duel_challenge(uuid, text), public.duel_respond(bigint, boolean), public.duel_cancel(bigint),
  public.duel_penalty(bigint, text, numeric), public.duel_title(bigint, text), public.my_duels() to authenticated;

-- 피드에 칭호 칸 추가 (맨 뒤에 붙여서 기존 칸은 그대로)
create or replace view public.feed with (security_invoker = true) as
select w.id, w.user_id, w.exercise, w.amount, w.caption, w.media_path, w.media_type,
       w.inspired_by, w.created_at, p.nickname,
       (select count(*) from public.likes l where l.workout_id = w.id)::int as like_count,
       exists (select 1 from public.likes l where l.workout_id = w.id and l.user_id = auth.uid()) as liked,
       (select count(distinct x.user_id) from public.workouts x where x.inspired_by = w.id)::int as spread,
       public.can_react(w.id) as can_react,
       public.title_of(w.user_id) as title
from public.workouts w
join public.profiles p on p.id = w.user_id;

-- 프로필에 칭호
create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select public.crew_shown(c) from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id),
    'followers', (select count(*) from public.follows where followee = p.id),
    'following', (select count(*) from public.follows where follower = p.id),
    'i_follow', exists (select 1 from public.follows where follower = me and followee = p.id),
    'follows_me', exists (select 1 from public.follows where follower = p.id and followee = me),
    'title', public.title_of(p.id),
    'dueling', exists (select 1 from public.duels where status in ('pending', 'active', 'settle')
                        and ((a_user = me and b_user = p.id) or (a_user = p.id and b_user = me)))
  );
end $$;

-- 22) 내 운동 소개 + 주력 운동 -----------------------------------------------
-- 한 줄 소개는 직접 쓰고(60자), 주력 운동은 인증 기록으로 자동 계산 (운동한 날이 많은 순 3개).
alter table public.profiles add column if not exists intro text check (intro is null or char_length(intro) <= 60);

create or replace function public.set_intro(p_text text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); n text := btrim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g'));
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if char_length(n) > 60 then raise exception '소개는 60자 이내로 써 주세요'; end if;
  if lower(replace(n, ' ', '')) ~ '(씨발|시발|병신|개새|좆|존나|니미|애미|애비|느금|fuck|shit|bitch)' then
    raise exception '욕설은 쓸 수 없어요';
  end if;
  update public.profiles set intro = nullif(n, '') where id = me;
end $$;
revoke execute on function public.set_intro(text) from public, anon;
grant execute on function public.set_intro(text) to authenticated;

-- 주력 운동 3개: 운동한 날 수 → 인증 수 → 누적 양 순
create or replace function public.top_exercises(u uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.days desc, x.posts desc, x.total desc), '[]'::json) from (
    select exercise, sum(amount) as total, max(amount) as best, count(*) as posts,
           count(distinct (created_at at time zone 'Asia/Seoul')::date) as days
      from public.workouts where user_id = u
     group by exercise
     order by days desc, posts desc, total desc
     limit 3
  ) x
$$;
revoke execute on function public.top_exercises(uuid) from public, anon, authenticated;

create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select public.crew_shown(c) from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id),
    'followers', (select count(*) from public.follows where followee = p.id),
    'following', (select count(*) from public.follows where follower = p.id),
    'i_follow', exists (select 1 from public.follows where follower = me and followee = p.id),
    'follows_me', exists (select 1 from public.follows where follower = p.id and followee = me),
    'title', public.title_of(p.id),
    'dueling', exists (select 1 from public.duels where status in ('pending', 'active', 'settle')
                        and ((a_user = me and b_user = p.id) or (a_user = p.id and b_user = me))),
    'intro', p.intro,
    'top', public.top_exercises(p.id)
  );
end $$;

-- 23) 땀 레전드 왕관 + 연속 내기 ----------------------------------------------
-- 땀 레전드: 종목마다 최근 90일 동안 "운동한 날"이 가장 많은 사람에게 왕관 (빠른 사람 말고 꾸준한 사람).
--   같으면 누적 양이 많은 사람, 그것도 같으면 먼저 한 사람.
-- 연속 내기: 땀 포인트를 걸고 "오늘부터 7일 연속" 약속. 하루라도 빠지면 건 포인트를 잃고,
--   7일을 채우면 건 포인트 2배 + 보너스 10P. (휴식일 패스를 쓴 날도 연속으로 인정)
--   포인트는 이제 장부(point_events)에도 쌓임: 기존 "같이하기 완료 10P" + 장부 합계.

-- 포인트 장부
create table if not exists public.point_events (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  amount int not null,
  reason text not null,
  created_at timestamptz not null default now()
);
create index if not exists point_events_user on public.point_events (user_id);
alter table public.point_events enable row level security;
revoke all on public.point_events from anon, authenticated;

create or replace function public.points_of(u uuid) returns int
language sql stable security definer set search_path = public as $$
  select (10 * (select count(*) from public.invites
                where completed_at is not null and (from_user = u or to_user = u))
          + coalesce((select sum(amount) from public.point_events where user_id = u), 0))::int
$$;
revoke execute on function public.points_of(uuid) from public, anon, authenticated;

create or replace function public.my_status() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'entered', public.has_entered(),
    'rested', exists (select 1 from public.rest_passes where user_id = auth.uid() and day = public.kst_today()),
    'passes_left', public.rest_passes_left(),
    'points', public.points_of(auth.uid()),
    'today', coalesce((select json_object_agg(exercise, best) from (
                select exercise, max(amount) best from public.workouts
                where user_id = auth.uid() and created_at >= public.kst_start() group by exercise) s), '{}'::json)
  )
$$;

-- ===== 땀 레전드 =====
create or replace function public.legend_board() returns table (exercise text, user_id uuid, days bigint, total numeric, rn bigint)
language sql stable security definer set search_path = public as $$
  select exercise, user_id, days, total,
         row_number() over (partition by exercise order by days desc, total desc, first_at asc) as rn
    from (select w.exercise, w.user_id,
                 count(distinct (w.created_at at time zone 'Asia/Seoul')::date) as days,
                 sum(w.amount) as total, min(w.created_at) as first_at
            from public.workouts w
           where w.created_at >= public.kst_start() - interval '89 days'
           group by w.exercise, w.user_id) s
$$;
revoke execute on function public.legend_board() from public, anon, authenticated;

create or replace function public.crowns_of(u uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(exercise order by days desc), '[]'::json) from public.legend_board() where user_id = u and rn = 1
$$;
revoke execute on function public.crowns_of(uuid) from public, anon, authenticated;

-- 종목별 레전드와 내 위치 (오늘 입장한 사람만. 아니면 내 왕관 목록만)
create or replace function public.legends() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if not public.has_entered() then
    return json_build_object('locked', true, 'mine', public.crowns_of(me), 'items', '[]'::json);
  end if;
  return json_build_object('locked', false, 'mine', public.crowns_of(me), 'items', coalesce((
    select json_agg(json_build_object(
             'exercise', l.exercise, 'user_id', l.user_id, 'nickname', p.nickname, 'days', l.days,
             'me', l.user_id = me, 'my_days', coalesce(m.days, 0),
             'need', case when l.user_id = me then 0 else l.days - coalesce(m.days, 0) + 1 end)
           order by (l.user_id = me) desc, coalesce(m.days, 0) desc, l.days desc)
      from public.legend_board() l
      join public.profiles p on p.id = l.user_id
      join public.exercises e on e.code = l.exercise
      left join public.legend_board() m on m.exercise = l.exercise and m.user_id = me
     where l.rn = 1 and (e.is_preset or m.user_id is not null)
  ), '[]'::json));
end $$;
revoke execute on function public.legends() from public, anon;
grant execute on function public.legends() to authenticated;

-- ===== 연속 내기 =====
create table if not exists public.streak_bets (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  stake int not null check (stake in (0, 10, 30, 50)),
  start_day date not null,
  end_day date not null,
  status text not null default 'active' check (status in ('active', 'won', 'lost')),
  settled_at timestamptz
);
create unique index if not exists streak_bets_one_active on public.streak_bets (user_id) where status = 'active';
alter table public.streak_bets enable row level security;
revoke all on public.streak_bets from anon, authenticated;

-- 결과 정하기: 지난 날 중 하루라도 비면 실패, 7일 모두 채우면 성공 (오늘이 마지막 날이어도 채우면 바로 성공)
create or replace function public.bet_tick(u uuid) returns void
language plpgsql security definer set search_path = public as $$
declare b public.streak_bets; t date := public.kst_today(); act date[]; d date; done int := 0;
begin
  select * into b from public.streak_bets where user_id = u and status = 'active' for update;
  if not found then return; end if;
  select array_agg(x) into act from (select public.active_days(u) as x) s;
  act := coalesce(act, '{}');
  d := b.start_day;
  while d <= least(b.end_day, t) loop
    if d = any(act) then done := done + 1;
    elsif d < t then
      update public.streak_bets set status = 'lost', settled_at = now() where id = b.id;
      return;
    end if;
    d := d + 1;
  end loop;
  if done = 7 then
    update public.streak_bets set status = 'won', settled_at = now() where id = b.id;
    insert into public.point_events (user_id, amount, reason) values (u, b.stake * 2 + 10, '연속 내기 성공');
  end if;
end $$;
revoke execute on function public.bet_tick(uuid) from public, anon, authenticated;

create or replace function public.bet_start(p_stake int) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_stake is null or p_stake not in (0, 10, 30, 50) then raise exception '0·10·30·50P 중에서 골라 주세요'; end if;
  perform public.bet_tick(me);
  if exists (select 1 from public.streak_bets where user_id = me and status = 'active') then
    raise exception '이미 진행 중인 내기가 있어요';
  end if;
  if public.points_of(me) < p_stake then raise exception '땀 포인트가 모자라요'; end if;
  insert into public.streak_bets (user_id, stake, start_day, end_day) values (me, p_stake, public.kst_today(), public.kst_today() + 6);
  if p_stake > 0 then
    insert into public.point_events (user_id, amount, reason) values (me, -p_stake, '연속 내기 걸기');
  end if;
end $$;

create or replace function public.my_bet() returns json
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b public.streak_bets; act date[];
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  perform public.bet_tick(me);
  select * into b from public.streak_bets
   where user_id = me and (status = 'active' or settled_at > now() - interval '2 days')
   order by id desc limit 1;
  if not found then return json_build_object('points', public.points_of(me)); end if;
  select array_agg(x) into act from (select public.active_days(me) as x) s;
  return json_build_object(
    'points', public.points_of(me),
    'id', b.id, 'stake', b.stake, 'status', b.status, 'start_day', b.start_day, 'end_day', b.end_day,
    'today', public.kst_today(), 'reward', b.stake * 2 + 10,
    'days', (select json_agg(json_build_object('day', g::date, 'done', g::date = any(coalesce(act, '{}'))) order by g)
               from generate_series(b.start_day, b.end_day, interval '1 day') g)
  );
end $$;

revoke execute on function public.bet_start(int), public.my_bet() from public, anon;
grant execute on function public.bet_start(int), public.my_bet() to authenticated;

-- 프로필에 왕관
create or replace function public.profile_of(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  select * into p from public.profiles where id = p_user;
  if not found then raise exception '프로필을 찾을 수 없어요'; end if;
  return json_build_object(
    'id', p.id, 'nickname', p.nickname, 'joined', p.created_at, 'me', p.id = me,
    'posts', (select count(*) from public.workouts where user_id = p.id),
    'days', (select count(distinct (created_at at time zone 'Asia/Seoul')::date) from public.workouts where user_id = p.id),
    'streak', public.streak_of(p.id),
    'best', public.best_streak_of(p.id),
    'highlights', public.highlights_of(p.id),
    'spread', (select count(distinct x.user_id) from public.workouts x join public.workouts m on m.id = x.inspired_by where m.user_id = p.id and x.user_id <> p.id),
    'score', (public.condition_of(p.id)->>'score')::int,
    'crew', (select public.crew_shown(c) from public.crews c join public.crew_members m on m.crew_id = c.id where m.user_id = p.id),
    'followers', (select count(*) from public.follows where followee = p.id),
    'following', (select count(*) from public.follows where follower = p.id),
    'i_follow', exists (select 1 from public.follows where follower = me and followee = p.id),
    'follows_me', exists (select 1 from public.follows where follower = p.id and followee = me),
    'title', public.title_of(p.id),
    'dueling', exists (select 1 from public.duels where status in ('pending', 'active', 'settle')
                        and ((a_user = me and b_user = p.id) or (a_user = p.id and b_user = me))),
    'intro', p.intro,
    'top', public.top_exercises(p.id),
    'crowns', public.crowns_of(p.id)
  );
end $$;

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

-- 26) 카메라가 센 인증 ("📷 카메라가 셈" 표시) -------------------------------------
-- 앱이 카메라 동작 인식으로 센 개수 이하로 올린 인증에만 cam = true 를 붙임
-- 서버는 카메라로 셀 수 있는 종목(푸시업·스쿼트)에서만 표시를 허용
alter table public.workouts add column if not exists cam boolean not null default false;

create or replace function public.workouts_cam_check() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.cam and (new.exercise not in ('push', 'squat') or new.media_path is null) then
    new.cam := false;
  end if;
  return new;
end $$;
drop trigger if exists workouts_cam_check on public.workouts;
create trigger workouts_cam_check before insert on public.workouts
  for each row execute function public.workouts_cam_check();

-- 피드에 cam 칸 추가 (맨 뒤에 붙여서 기존 칸은 그대로)
create or replace view public.feed with (security_invoker = true) as
select w.id, w.user_id, w.exercise, w.amount, w.caption, w.media_path, w.media_type,
       w.inspired_by, w.created_at, p.nickname,
       (select count(*) from public.likes l where l.workout_id = w.id)::int as like_count,
       exists (select 1 from public.likes l where l.workout_id = w.id and l.user_id = auth.uid()) as liked,
       (select count(distinct x.user_id) from public.workouts x where x.inspired_by = w.id)::int as spread,
       public.can_react(w.id) as can_react,
       public.title_of(w.user_id) as title,
       w.cam
from public.workouts w
join public.profiles p on p.id = w.user_id;
-- 020: 프로필 사진
-- 사진은 로그인한 사람만 볼 수 있는 보관함(avatars)에 저장. 내 폴더({내 id}/...)에만 올리고 지울 수 있음.
-- 프로필에 어떤 사진을 걸지는 set_avatar() 로만 바꿀 수 있음 (남의 사진·없는 파일은 거절).

alter table public.profiles add column if not exists avatar_path text;
alter table public.profiles drop constraint if exists profiles_avatar_path_check;
alter table public.profiles add constraint profiles_avatar_path_check
  check (avatar_path is null or avatar_path ~ ('^' || id::text || '/[A-Za-z0-9_.-]{1,80}$'));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "avatars upload own" on storage.objects;
create policy "avatars upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "avatars read" on storage.objects;
create policy "avatars read" on storage.objects for select to authenticated
  using (bucket_id = 'avatars');
drop policy if exists "avatars delete own" on storage.objects;
create policy "avatars delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- 내 프로필 사진 바꾸기 (null 이면 사진 지우기). 이전 사진 경로를 돌려줘서 화면이 옛 파일을 지울 수 있게 함
create or replace function public.set_avatar(p_path text) returns text
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  old text;
begin
  if me is null then raise exception 'not logged in'; end if;
  if p_path is not null then
    if p_path !~ ('^' || me::text || '/[A-Za-z0-9_.-]{1,80}$') then raise exception 'bad avatar path'; end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'avatars' and o.name = p_path) then
      raise exception 'avatar file not found';
    end if;
  end if;
  select avatar_path into old from public.profiles where id = me;
  update public.profiles set avatar_path = p_path where id = me;
  return old;
end $$;
revoke execute on function public.set_avatar(text) from public, anon;
grant execute on function public.set_avatar(text) to authenticated;
-- 021: 캐릭터 꾸미기
-- 입은 아이템은 profiles.outfit 에 저장. 바꾸기는 set_outfit() 으로만 가능하고,
-- 서버가 아이템 이름과 해금 조건(연속 일수·땀 포인트·컨디션 점수·레전드·달린 거리)을 직접 확인함.

alter table public.profiles add column if not exists outfit jsonb not null default '{}'::jsonb;

create or replace function public.set_outfit(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  head text := coalesce(p->>'head', 'band');
  top text := coalesce(p->>'top', 'navy');
  shoes text := coalesce(p->>'shoes', 'basic');
  fx text := coalesce(p->>'fx', 'none');
  st int; pt int; sc int; cr int; km numeric;
  res jsonb;
begin
  if me is null then raise exception 'not logged in'; end if;
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_object_keys(p) k where k not in ('head', 'top', 'shoes', 'fx')) then
    raise exception 'bad outfit';
  end if;
  if head not in ('band', 'band_blue', 'band_gold', 'cap', 'crown') or top not in ('navy', 'orange', 'tank')
     or shoes not in ('basic', 'runner', 'gold') or fx not in ('none', 'drops', 'flame') then
    raise exception 'bad outfit';
  end if;
  st := public.streak_of(me);
  pt := public.points_of(me);
  sc := coalesce((public.condition_of(me)->>'score')::int, 0);
  cr := json_array_length(public.crowns_of(me));
  select coalesce(sum(amount), 0) into km from public.workouts where user_id = me and exercise in ('run', 'bike');
  if (head = 'band_blue' and st < 7) or (head = 'band_gold' and st < 30) or (head = 'cap' and pt < 100) or (head = 'crown' and cr < 1)
     or (top = 'orange' and sc < 50) or (top = 'tank' and sc < 80)
     or (shoes = 'runner' and km < 50) or (shoes = 'gold' and pt < 1000)
     or (fx = 'drops' and st < 3) or (fx = 'flame' and sc < 90) then
    raise exception 'outfit locked';
  end if;
  res := jsonb_build_object('head', head, 'top', top, 'shoes', shoes, 'fx', fx);
  update public.profiles set outfit = res where id = me;
  return res;
end $$;
revoke execute on function public.set_outfit(jsonb) from public, anon;
grant execute on function public.set_outfit(jsonb) to authenticated;
-- 022: 물들인 사람 목록 — 내 인증을 보고(또는 초대로) 같은 운동을 같은 양 이상 해낸 사람들
-- 남의 목록은 프로필과 같은 규칙: 오늘 입장한 사람만 볼 수 있음
create or replace function public.spread_list(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  return coalesce((
    select json_agg(json_build_object('id', p.id, 'nickname', p.nickname, 'n', s.n, 'exercise', s.ex, 'last', s.last) order by s.last desc)
    from (
      select x.user_id, count(*) as n, max(x.created_at) as last,
             (array_agg(x.exercise order by x.created_at desc))[1] as ex
      from public.workouts x join public.workouts m on m.id = x.inspired_by
      where m.user_id = p_user and x.user_id <> p_user
      group by x.user_id
    ) s join public.profiles p on p.id = s.user_id
  ), '[]'::json);
end $$;
revoke execute on function public.spread_list(uuid) from public, anon;
grant execute on function public.spread_list(uuid) to authenticated;

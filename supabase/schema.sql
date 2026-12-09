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

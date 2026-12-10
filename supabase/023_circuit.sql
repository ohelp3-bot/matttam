-- 023: 서킷 — 입장한 뒤에 여러 종목을 이어서 한 번에 찍어 올리는 자랑용 인증
--  · 오늘 입장한 사람만 올릴 수 있음 (post_circuit 함수로만)
--  · 종목마다 한 줄씩 기록으로 저장 → 누적·배지·레전드·연속에 그대로 쳐 줌
--  · 첫 종목 줄이 "대표 글"(circuit = true), 나머지 줄은 circuit_of 로 대표 글에 묶임
--  · 피드에는 대표 글 하나만, 그 안에 종목 목록(parts)이 붙어서 보임
--  · 서킷 글은 잠금 없음: 입장한 사람이면 누구나 보고 응원·댓글 가능

alter table public.workouts add column if not exists circuit boolean not null default false;
alter table public.workouts add column if not exists circuit_of bigint references public.workouts(id) on delete cascade;
create index if not exists workouts_circuit_of_idx on public.workouts (circuit_of);

-- 앱에서 직접 insert 로 서킷 표시를 붙이지 못하게 (post_circuit 안에서만 허용)
create or replace function public.workouts_circuit_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  if (new.circuit or new.circuit_of is not null) and coalesce(current_setting('matttam.circuit', true), '') <> '1' then
    raise exception '서킷은 서킷 올리기로만 올릴 수 있어요';
  end if;
  return new;
end $$;
drop trigger if exists workouts_circuit_guard on public.workouts;
create trigger workouts_circuit_guard before insert on public.workouts
  for each row execute function public.workouts_circuit_guard();

-- 서킷 올리기: p_parts = [{"exercise":"push","amount":30,"cam":true}, ...] (2~8개)
create or replace function public.post_circuit(p_media_path text, p_media_type text, p_caption text, p_parts jsonb)
returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); lead bigint; wid bigint; x jsonb; i int := 0; e public.exercises; a numeric; n int;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if not public.has_entered() then raise exception '서킷은 오늘 입장한 뒤에 올릴 수 있어요'; end if;
  if jsonb_typeof(p_parts) <> 'array' then raise exception '서킷 종목이 올바르지 않아요'; end if;
  n := jsonb_array_length(p_parts);
  if n < 2 or n > 8 then raise exception '서킷은 2~8종목으로 올려 주세요'; end if;
  -- 먼저 전부 검사 (하나라도 틀리면 아무것도 안 올라감)
  for x in select * from jsonb_array_elements(p_parts) loop
    select * into e from public.exercises where code = x->>'exercise';
    if not found then raise exception '없는 종목이 있어요'; end if;
    a := (x->>'amount')::numeric;
    if a is null or a <= 0 or a > 100000 then raise exception '% 개수가 올바르지 않아요', e.name; end if;
  end loop;
  perform set_config('matttam.circuit', '1', true);
  for x in select * from jsonb_array_elements(p_parts) loop
    i := i + 1;
    insert into public.workouts (exercise, amount, caption, media_path, media_type, cam, circuit, circuit_of)
    values (x->>'exercise', (x->>'amount')::numeric, case when i = 1 then nullif(btrim(coalesce(p_caption, '')), '') end,
            p_media_path, p_media_type, coalesce((x->>'cam')::boolean, false), i = 1, case when i = 1 then null else lead end)
    returning id into wid;
    if i = 1 then lead := wid; end if;
  end loop;
  perform set_config('matttam.circuit', '', true);
  return lead;
end $$;
revoke execute on function public.post_circuit(text, text, text, jsonb) from public, anon;
grant execute on function public.post_circuit(text, text, text, jsonb) to authenticated;

-- 반응 규칙: 서킷 대표 글은 오늘 입장한 사람이면 누구나
create or replace function public.can_react(wid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from public.workouts t
    where t.id = wid and t.circuit_of is null and (
      t.user_id = auth.uid()
      or (t.circuit and public.has_entered())
      or exists (select 1 from public.workouts m
                 where m.user_id = auth.uid() and m.exercise = t.exercise
                   and m.amount >= t.amount and m.created_at >= public.kst_start())
    )
  )
$$;

-- 피드: 서킷에 묶인 줄은 숨기고, 대표 글에 종목 목록을 붙임 (기존 칸 순서 그대로, 새 칸은 맨 뒤)
create or replace view public.feed with (security_invoker = true) as
select w.id, w.user_id, w.exercise, w.amount, w.caption, w.media_path, w.media_type,
       w.inspired_by, w.created_at, p.nickname,
       (select count(*) from public.likes l where l.workout_id = w.id)::int as like_count,
       exists (select 1 from public.likes l where l.workout_id = w.id and l.user_id = auth.uid()) as liked,
       (select count(distinct x.user_id) from public.workouts x where x.inspired_by = w.id)::int as spread,
       public.can_react(w.id) as can_react,
       public.title_of(w.user_id) as title,
       w.cam,
       w.circuit,
       case when w.circuit then (
         select json_agg(json_build_object('exercise', x.exercise, 'amount', x.amount, 'cam', x.cam) order by x.id)
         from public.workouts x where x.id = w.id or x.circuit_of = w.id
       ) end as parts
from public.workouts w
join public.profiles p on p.id = w.user_id
where w.circuit_of is null;

-- 프로필 '인증' 수: 서킷은 글 하나로 셈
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
    'posts', (select count(*) from public.workouts where user_id = p.id and circuit_of is null),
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

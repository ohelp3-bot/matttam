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

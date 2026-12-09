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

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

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

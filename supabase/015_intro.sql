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

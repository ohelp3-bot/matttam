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

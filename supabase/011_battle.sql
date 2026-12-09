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

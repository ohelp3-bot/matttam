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

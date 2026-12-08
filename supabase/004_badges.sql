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

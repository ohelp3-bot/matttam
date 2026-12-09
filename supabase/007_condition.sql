-- 14) 내 캐릭터 컨디션 점수 (0~100, 가입 날 50점에서 시작) ------------------
-- 인증한 날 +10, 하루 쉬는 건 봐주고 이틀째부터 쉰 날마다 -15, 휴식일 패스 쓴 날은 그대로.
-- 오늘은 아직 끝나지 않았으니, 오늘 인증했을 때만 +10을 반영하고 감점은 하지 않아요.
create or replace function public.condition_of(u uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare
  start_day date;
  today date := public.kst_today();
  d date;
  score int := 50;
  miss int := 0;
  worked date[];
  rested date[];
  did_today boolean;
begin
  select (created_at at time zone 'Asia/Seoul')::date into start_day from public.profiles where id = u;
  if start_day is null then return null; end if;
  select coalesce(array_agg(distinct (created_at at time zone 'Asia/Seoul')::date), '{}') into worked from public.workouts where user_id = u;
  select coalesce(array_agg(day), '{}') into rested from public.rest_passes where user_id = u;
  d := start_day;
  while d < today loop
    if d = any(worked) then score := least(100, score + 10); miss := 0;
    elsif d = any(rested) then miss := 0;
    else
      miss := miss + 1;
      if miss >= 2 then score := greatest(0, score - 15); end if;
    end if;
    d := d + 1;
  end loop;
  did_today := today = any(worked);
  if did_today then score := least(100, score + 10); miss := 0;
  elsif today = any(rested) then miss := 0;
  end if;
  return json_build_object('score', score, 'miss', miss, 'today', did_today, 'rested', today = any(rested));
end $$;
revoke execute on function public.condition_of(uuid) from public, anon, authenticated;

create or replace function public.my_condition() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  return public.condition_of(auth.uid());
end $$;
revoke execute on function public.my_condition() from public, anon;
grant execute on function public.my_condition() to authenticated;

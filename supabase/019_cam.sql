-- 26) 카메라가 센 인증 ("📷 카메라가 셈" 표시) -------------------------------------
-- 앱이 카메라 동작 인식으로 센 개수 이하로 올린 인증에만 cam = true 를 붙임
-- 서버는 카메라로 셀 수 있는 종목(푸시업·스쿼트)에서만 표시를 허용
alter table public.workouts add column if not exists cam boolean not null default false;

create or replace function public.workouts_cam_check() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.cam and (new.exercise not in ('push', 'squat') or new.media_path is null) then
    new.cam := false;
  end if;
  return new;
end $$;
drop trigger if exists workouts_cam_check on public.workouts;
create trigger workouts_cam_check before insert on public.workouts
  for each row execute function public.workouts_cam_check();

-- 피드에 cam 칸 추가 (맨 뒤에 붙여서 기존 칸은 그대로)
create or replace view public.feed with (security_invoker = true) as
select w.id, w.user_id, w.exercise, w.amount, w.caption, w.media_path, w.media_type,
       w.inspired_by, w.created_at, p.nickname,
       (select count(*) from public.likes l where l.workout_id = w.id)::int as like_count,
       exists (select 1 from public.likes l where l.workout_id = w.id and l.user_id = auth.uid()) as liked,
       (select count(distinct x.user_id) from public.workouts x where x.inspired_by = w.id)::int as spread,
       public.can_react(w.id) as can_react,
       public.title_of(w.user_id) as title,
       w.cam
from public.workouts w
join public.profiles p on p.id = w.user_id;

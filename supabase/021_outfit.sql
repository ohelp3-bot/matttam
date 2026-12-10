-- 021: 캐릭터 꾸미기
-- 입은 아이템은 profiles.outfit 에 저장. 바꾸기는 set_outfit() 으로만 가능하고,
-- 서버가 아이템 이름과 해금 조건(연속 일수·땀 포인트·컨디션 점수·레전드·달린 거리)을 직접 확인함.

alter table public.profiles add column if not exists outfit jsonb not null default '{}'::jsonb;

create or replace function public.set_outfit(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  head text := coalesce(p->>'head', 'band');
  top text := coalesce(p->>'top', 'navy');
  shoes text := coalesce(p->>'shoes', 'basic');
  fx text := coalesce(p->>'fx', 'none');
  st int; pt int; sc int; cr int; km numeric;
  res jsonb;
begin
  if me is null then raise exception 'not logged in'; end if;
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_object_keys(p) k where k not in ('head', 'top', 'shoes', 'fx')) then
    raise exception 'bad outfit';
  end if;
  if head not in ('band', 'band_blue', 'band_gold', 'cap', 'crown') or top not in ('navy', 'orange', 'tank')
     or shoes not in ('basic', 'runner', 'gold') or fx not in ('none', 'drops', 'flame') then
    raise exception 'bad outfit';
  end if;
  st := public.streak_of(me);
  pt := public.points_of(me);
  sc := coalesce((public.condition_of(me)->>'score')::int, 0);
  cr := json_array_length(public.crowns_of(me));
  select coalesce(sum(amount), 0) into km from public.workouts where user_id = me and exercise in ('run', 'bike');
  if (head = 'band_blue' and st < 7) or (head = 'band_gold' and st < 30) or (head = 'cap' and pt < 100) or (head = 'crown' and cr < 1)
     or (top = 'orange' and sc < 50) or (top = 'tank' and sc < 80)
     or (shoes = 'runner' and km < 50) or (shoes = 'gold' and pt < 1000)
     or (fx = 'drops' and st < 3) or (fx = 'flame' and sc < 90) then
    raise exception 'outfit locked';
  end if;
  res := jsonb_build_object('head', head, 'top', top, 'shoes', shoes, 'fx', fx);
  update public.profiles set outfit = res where id = me;
  return res;
end $$;
revoke execute on function public.set_outfit(jsonb) from public, anon;
grant execute on function public.set_outfit(jsonb) to authenticated;

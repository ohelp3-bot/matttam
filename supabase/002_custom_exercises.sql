-- 9) 사용자가 직접 만드는 운동 종목 ------------------------------
alter table public.exercises add column if not exists is_preset boolean not null default false;
alter table public.exercises add column if not exists norm text;
alter table public.exercises add column if not exists created_by uuid references public.profiles(id) on delete set null;
alter table public.exercises add column if not exists created_at timestamptz not null default now();
update public.exercises set is_preset = true, norm = lower(regexp_replace(name, '\s', '', 'g'))
 where code in ('push', 'squat', 'pull', 'rope', 'run', 'bike');
create unique index if not exists exercises_norm_unit on public.exercises (norm, unit);
alter table public.exercises drop constraint if exists exercises_unit_check;
alter table public.exercises add constraint exercises_unit_check check (unit in ('회', 'km', '분', '초'));

-- 새 종목 만들기 (같은 이름·단위가 이미 있으면 그 종목을 그대로 씀)
create or replace function public.add_exercise(p_name text, p_unit text) returns text
language plpgsql security definer set search_path = public as $$
declare
  n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  k text := lower(regexp_replace(btrim(coalesce(p_name, '')), '\s', '', 'g'));
  c text;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if p_unit is null or p_unit not in ('회', 'km', '분', '초') then raise exception '단위는 회·분·초·km 중에서 골라 주세요'; end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '종목 이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  select code into c from public.exercises where norm = k and unit = p_unit;
  if c is not null then return c; end if;
  if (select count(*) from public.exercises where created_by = auth.uid() and created_at > now() - interval '1 day') >= 10 then
    raise exception '새 종목은 하루에 10개까지 만들 수 있어요';
  end if;
  c := 'c_' || substr(md5(k || '|' || p_unit), 1, 10);
  insert into public.exercises (code, name, unit, entry_min, is_preset, norm, created_by)
  values (c, n, p_unit, case p_unit when '회' then 10 when 'km' then 1 when '분' then 5 else 60 end, false, k, auth.uid())
  on conflict do nothing;
  select code into c from public.exercises where norm = k and unit = p_unit;
  return c;
end $$;
revoke execute on function public.add_exercise(text, text) from public, anon;
grant execute on function public.add_exercise(text, text) to authenticated;

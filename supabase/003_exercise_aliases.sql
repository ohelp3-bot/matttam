-- 10) 같은 운동, 다른 이름 묶기 (푸셥=푸시업, 조깅=러닝, 데드=데드리프트 …) ----
create or replace function public.ex_norm(t text) returns text
language sql immutable as $$ select lower(regexp_replace(coalesce(t, ''), '[\s_-]', '', 'g')) $$;

create table if not exists public.exercise_aliases (
  alias text primary key,
  canonical text not null
);
alter table public.exercise_aliases enable row level security;
revoke all on public.exercise_aliases from anon, authenticated;

insert into public.exercise_aliases (alias, canonical)
select distinct on (public.ex_norm(a)) public.ex_norm(a), c from (values
  ('푸시업','푸시업'),('푸쉬업','푸시업'),('푸셥','푸시업'),('푸시','푸시업'),('팔굽혀펴기','푸시업'),('팔굽혀 펴기','푸시업'),('push up','푸시업'),('pushups','푸시업'),
  ('스쿼트','스쿼트'),('스쾃','스쿼트'),('스쿼드','스쿼트'),('맨몸스쿼트','스쿼트'),('squat','스쿼트'),('squats','스쿼트'),
  ('풀업','풀업'),('턱걸이','풀업'),('pull up','풀업'),('pullups','풀업'),
  ('줄넘기','줄넘기'),('jump rope','줄넘기'),('skipping','줄넘기'),
  ('러닝','러닝'),('런닝','러닝'),('달리기','러닝'),('조깅','러닝'),('뛰기','러닝'),('트레드밀','러닝'),('러닝머신','러닝'),('running','러닝'),('run','러닝'),('jogging','러닝'),
  ('자전거','자전거'),('자전거타기','자전거'),('사이클','자전거'),('싸이클','자전거'),('사이클링','자전거'),('라이딩','자전거'),('cycling','자전거'),('bike','자전거'),
  ('데드리프트','데드리프트'),('데드','데드리프트'),('데드립','데드리프트'),('deadlift','데드리프트'),
  ('벤치프레스','벤치프레스'),('벤치','벤치프레스'),('bench press','벤치프레스'),('bench','벤치프레스'),
  ('플랭크','플랭크'),('plank','플랭크'),
  ('버피','버피'),('버피테스트','버피'),('burpee','버피'),('burpees','버피'),
  ('런지','런지'),('lunge','런지'),('lunges','런지'),
  ('윗몸일으키기','윗몸일으키기'),('싯업','윗몸일으키기'),('시트업','윗몸일으키기'),('sit up','윗몸일으키기'),('situps','윗몸일으키기'),
  ('딥스','딥스'),('dips','딥스'),
  ('걷기','걷기'),('워킹','걷기'),('walking','걷기'),
  ('등산','등산'),('하이킹','등산'),('hiking','등산'),
  ('수영','수영'),('swimming','수영'),
  ('계단오르기','계단 오르기'),('계단','계단 오르기'),('천국의계단','계단 오르기'),('stairs','계단 오르기')
) as v(a, c)
on conflict (alias) do update set canonical = excluded.canonical;

-- 이름을 정리해서 돌려줌: 별칭이면 대표 이름, 이미 있는 종목이면 그 코드·단위
create or replace function public.resolve_exercise(p_name text) returns json
language plpgsql stable security definer set search_path = public as $$
declare k text := public.ex_norm(btrim(coalesce(p_name, ''))); canon text; e record;
begin
  select canonical into canon from public.exercise_aliases where alias = k;
  if canon is null then return json_build_object('name', btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 'code', null, 'unit', null); end if;
  select code, unit into e from public.exercises where norm = public.ex_norm(canon) order by is_preset desc, created_at limit 1;
  return json_build_object('name', canon, 'code', e.code, 'unit', e.unit);
end $$;
revoke execute on function public.resolve_exercise(text) from public, anon;
grant execute on function public.resolve_exercise(text) to authenticated;

-- 새 종목 만들기: 별칭이면 대표 이름으로 바꿔서 같은 종목에 묶음
create or replace function public.add_exercise(p_name text, p_unit text) returns text
language plpgsql security definer set search_path = public as $$
declare
  n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  k text;
  canon text;
  c text;
begin
  if auth.uid() is null then raise exception '로그인이 필요해요'; end if;
  if p_unit is null or p_unit not in ('회', 'km', '분', '초') then raise exception '단위는 회·분·초·km 중에서 골라 주세요'; end if;
  if char_length(n) < 1 or char_length(n) > 20 or n !~ '^[0-9A-Za-z가-힣 ]+$' then
    raise exception '종목 이름은 20자 이내 한글·영문·숫자로 써 주세요';
  end if;
  select canonical into canon from public.exercise_aliases where alias = public.ex_norm(n);
  if canon is not null then n := canon; end if;
  k := public.ex_norm(n);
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

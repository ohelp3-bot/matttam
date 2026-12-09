-- 17) 축하 카드 (오늘·어제 연속 기록을 달성한 사람을 피드 위에 띄움) ----------
-- 피드가 열린 사람(오늘 인증 또는 휴식일 패스)만 볼 수 있어요. 아니면 빈 목록.
create or replace function public.recent_highlights() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); res json;
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if not public.has_entered() then return '[]'::json; end if;
  select coalesce(json_agg(json_build_object(
           'user_id', x.id, 'nickname', x.nickname, 'n', x.n, 'day', x.day, 'me', x.id = me)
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
    ) x;
  return res;
end $$;
revoke execute on function public.recent_highlights() from public, anon;
grant execute on function public.recent_highlights() to authenticated;

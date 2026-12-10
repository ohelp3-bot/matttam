-- 022: 물들인 사람 목록 — 내 인증을 보고(또는 초대로) 같은 운동을 같은 양 이상 해낸 사람들
-- 남의 목록은 프로필과 같은 규칙: 오늘 입장한 사람만 볼 수 있음
create or replace function public.spread_list(p_user uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception '로그인이 필요해요'; end if;
  if p_user <> me and not public.has_entered() then
    raise exception '오늘 인증하거나 휴식일 패스를 쓰면 친구 프로필을 볼 수 있어요';
  end if;
  return coalesce((
    select json_agg(json_build_object('id', p.id, 'nickname', p.nickname, 'n', s.n, 'exercise', s.ex, 'last', s.last) order by s.last desc)
    from (
      select x.user_id, count(*) as n, max(x.created_at) as last,
             (array_agg(x.exercise order by x.created_at desc))[1] as ex
      from public.workouts x join public.workouts m on m.id = x.inspired_by
      where m.user_id = p_user and x.user_id <> p_user
      group by x.user_id
    ) s join public.profiles p on p.id = s.user_id
  ), '[]'::json);
end $$;
revoke execute on function public.spread_list(uuid) from public, anon;
grant execute on function public.spread_list(uuid) to authenticated;

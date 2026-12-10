-- 020: 프로필 사진
-- 사진은 로그인한 사람만 볼 수 있는 보관함(avatars)에 저장. 내 폴더({내 id}/...)에만 올리고 지울 수 있음.
-- 프로필에 어떤 사진을 걸지는 set_avatar() 로만 바꿀 수 있음 (남의 사진·없는 파일은 거절).

alter table public.profiles add column if not exists avatar_path text;
alter table public.profiles drop constraint if exists profiles_avatar_path_check;
alter table public.profiles add constraint profiles_avatar_path_check
  check (avatar_path is null or avatar_path ~ ('^' || id::text || '/[A-Za-z0-9_.-]{1,80}$'));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "avatars upload own" on storage.objects;
create policy "avatars upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "avatars read" on storage.objects;
create policy "avatars read" on storage.objects for select to authenticated
  using (bucket_id = 'avatars');
drop policy if exists "avatars delete own" on storage.objects;
create policy "avatars delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- 내 프로필 사진 바꾸기 (null 이면 사진 지우기). 이전 사진 경로를 돌려줘서 화면이 옛 파일을 지울 수 있게 함
create or replace function public.set_avatar(p_path text) returns text
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  old text;
begin
  if me is null then raise exception 'not logged in'; end if;
  if p_path is not null then
    if p_path !~ ('^' || me::text || '/[A-Za-z0-9_.-]{1,80}$') then raise exception 'bad avatar path'; end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'avatars' and o.name = p_path) then
      raise exception 'avatar file not found';
    end if;
  end if;
  select avatar_path into old from public.profiles where id = me;
  update public.profiles set avatar_path = p_path where id = me;
  return old;
end $$;
revoke execute on function public.set_avatar(text) from public, anon;
grant execute on function public.set_avatar(text) to authenticated;

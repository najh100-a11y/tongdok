-- 2027-01-01: 답글을 쓴 사람이 자기 답글을 고칠 수 있게 한다.
-- 고칠 수 있는 칸은 body 하나뿐이고, 고친 시각은 서버가 적는다.
alter table public.replies add column edited_at timestamptz;

create function private.stamp_reply_edit() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.body is distinct from old.body then new.edited_at := now(); end if;
  return new;
end $$;
revoke all on function private.stamp_reply_edit() from public, anon, authenticated;

create trigger replies_stamp_edit before update on public.replies
  for each row execute function private.stamp_reply_edit();

create policy replies_update on public.replies for update to authenticated
  using ((select public.is_member()) and user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
grant update (body) on public.replies to authenticated;

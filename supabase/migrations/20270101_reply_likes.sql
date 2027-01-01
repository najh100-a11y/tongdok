-- 2027-01-01: 답글에도 '좋아요'를 누른다. 짜임새와 까닭은 20270101_likes.sql과 같다.
create table public.reply_likes (
  reply_id bigint not null references public.replies (id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (reply_id, user_id)
);
create index reply_likes_user on public.reply_likes (user_id);

revoke all on public.reply_likes from anon, authenticated;
grant select, delete on public.reply_likes to authenticated;
grant insert (reply_id) on public.reply_likes to authenticated;

alter table public.reply_likes enable row level security;
create policy reply_likes_select on public.reply_likes for select to authenticated using ((select public.is_member()));
create policy reply_likes_insert on public.reply_likes for insert to authenticated
  with check ((select public.is_member()) and user_id = (select auth.uid()));
create policy reply_likes_delete on public.reply_likes for delete to authenticated
  using ((select public.is_member()) and user_id = (select auth.uid()));

-- 2027-01-01: 나눔과 질문에 교인이 '좋아요'를 누른다. 한 사람이 글 하나에 한 번만 누를 수 있다.
-- user_id를 public.members가 아니라 auth.users에 잇는다. members에 이으면 PostgREST가 이 표를
-- posts와 members를 잇는 다리로 여겨, 앱이 쓰는 posts(... members(name)) 조회가 모호해져 깨진다.
create table public.likes (
  post_id bigint not null references public.posts (id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
create index likes_user on public.likes (user_id);

revoke all on public.likes from anon, authenticated;
grant select, delete on public.likes to authenticated;
grant insert (post_id) on public.likes to authenticated;

alter table public.likes enable row level security;
create policy likes_select on public.likes for select to authenticated using ((select public.is_member()));
create policy likes_insert on public.likes for insert to authenticated
  with check ((select public.is_member()) and user_id = (select auth.uid()));
create policy likes_delete on public.likes for delete to authenticated
  using ((select public.is_member()) and user_id = (select auth.uid()));

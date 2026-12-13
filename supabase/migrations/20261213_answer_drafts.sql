-- 진실한숲 통독: Claude 답변 초안
-- 예약 작업(하루 세 번)이 답글 없는 새 질문을 읽고 답변 초안을 이 표에 남긴다.
-- 초안은 관리자만 보고, 관리자가 고치거나 그대로 승인할 때만 답글로 올라간다.
-- 승인해 올린 답글에는 from_draft 표시가 붙어, 앱에서 Claude 초안을 확인한 답글로 보인다.

create table public.answer_drafts (
  id bigint generated always as identity primary key,
  post_id bigint not null unique references public.posts (id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 1000),
  note text check (note is null or char_length(note) <= 400),   -- 관리자만 보는 메모(돌봄이 필요한 질문, 확인할 점)
  created_at timestamptz not null default now()
);

alter table public.answer_drafts enable row level security;
revoke all on public.answer_drafts from anon, authenticated;
grant select on public.answer_drafts to authenticated;
create policy answer_drafts_select on public.answer_drafts for select to authenticated
  using ((select public.is_admin()));
-- 초안을 넣는 쪽은 예약 작업(데이터베이스 관리 권한)뿐이라 insert 정책은 두지 않는다.

alter table public.replies add column from_draft boolean not null default false;

-- 교인이 직접 단 답글에는 초안 표시를 붙일 수 없다. 표시는 아래 승인 함수로만 붙는다.
drop policy replies_insert on public.replies;
create policy replies_insert on public.replies for insert to authenticated
  with check ((select public.is_member()) and user_id = (select auth.uid()) and not from_draft);

-- 관리자: 초안을(고친 글이면 고친 대로) 자기 이름의 답글로 올리고 초안을 지운다
create or replace function public.admin_post_draft(p_draft bigint, p_body text)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare d record; b text := btrim(coalesce(p_body, ''));
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'not_admin'); end if;
  if char_length(b) not between 1 and 1000 then return jsonb_build_object('ok', false, 'error', 'length'); end if;
  select id, post_id into d from public.answer_drafts where id = p_draft for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'gone'); end if;
  insert into public.replies (post_id, user_id, body, from_draft) values (d.post_id, auth.uid(), b, true);
  delete from public.answer_drafts where id = d.id;
  return jsonb_build_object('ok', true, 'post_id', d.post_id);
end;
$$;

-- 관리자: 초안을 버린다(같은 질문에 다시 초안을 쓰지 않도록, 버린 표시만 남긴다)
create table private.answer_drafts_dropped (
  post_id bigint primary key,
  dropped_at timestamptz not null default now()
);

create or replace function public.admin_drop_draft(p_draft bigint)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare pid bigint;
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'not_admin'); end if;
  delete from public.answer_drafts where id = p_draft returning post_id into pid;
  if pid is not null then
    insert into private.answer_drafts_dropped (post_id) values (pid) on conflict do nothing;
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- 예약 작업 전용: 초안이 필요한 질문(최근 14일, 답글도 초안도 없고 버린 적도 없는 질문)
create or replace function public.questions_needing_draft()
returns table (id bigint, day date, verse text, body text, created_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select p.id, p.day, p.verse, p.body, p.created_at
  from public.posts p
  where p.kind = 'question' and p.created_at > now() - interval '14 days'
    and not exists (select 1 from public.replies r where r.post_id = p.id)
    and not exists (select 1 from public.answer_drafts d where d.post_id = p.id)
    and not exists (select 1 from private.answer_drafts_dropped x where x.post_id = p.id)
  order by p.created_at
  limit 10;
$$;

revoke execute on function public.admin_post_draft(bigint, text), public.admin_drop_draft(bigint),
  public.questions_needing_draft() from public, anon, authenticated;
grant execute on function public.admin_post_draft(bigint, text), public.admin_drop_draft(bigint) to authenticated;
grant execute on function public.questions_needing_draft() to service_role;

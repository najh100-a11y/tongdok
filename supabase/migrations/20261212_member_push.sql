-- 진실한숲 통독: 나눔과 질문 알림을 모든 교인에게
-- 관리자만 받던 새 질문 알림을, 알림을 켠 교인 누구나 받게 한다.
-- 기기마다 나눔 알림과 질문 알림을 따로 켜고 끌 수 있고, 내가 쓴 글은 내게 알리지 않는다.

alter table private.push_subs add column want_share boolean not null default true;
alter table private.push_subs add column want_question boolean not null default true;

-- 교인 누구나: 이 기기를 알림 받을 기기로 등록하거나, 받을 알림 종류를 바꾼다
create or replace function public.save_my_push(p_endpoint text, p_p256dh text, p_auth text, p_share boolean, p_question boolean)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
begin
  if not public.is_member() then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p_endpoint is null or p_endpoint !~ '^https://' or length(p_endpoint) > 1000
     or coalesce(length(p_p256dh), 0) not between 40 and 200 or coalesce(length(p_auth), 0) not between 10 and 100 then
    return jsonb_build_object('ok', false, 'error', 'bad_sub');
  end if;
  insert into private.push_subs (user_id, endpoint, p256dh, auth, want_share, want_question)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, coalesce(p_share, true), coalesce(p_question, true))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
    want_share = excluded.want_share, want_question = excluded.want_question;
  return jsonb_build_object('ok', true);
end;
$$;

-- 교인 누구나: 이 기기의 알림 상태
create or replace function public.my_push(p_endpoint text)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select jsonb_build_object('on', true, 'share', s.want_share, 'question', s.want_question)
       from private.push_subs s where s.endpoint = p_endpoint and s.user_id = auth.uid()),
    jsonb_build_object('on', false));
$$;

-- push 함수 전용(service_role): 갓 올라온 나눔이나 질문이면 한 번만 보낼 대상과 내용을 돌려준다.
-- 10분이 지났거나 이미 보낸 글이면 null. 글쓴이 자신과 그 종류를 끈 기기는 빼고, 활동 중인 교인에게만 보낸다.
create or replace function public.push_post_targets(p_post bigint)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare p record; n int;
begin
  select po.id, po.day, po.kind, po.body, po.verse, po.user_id, coalesce(m.name, '교인') as name into p
  from public.posts po left join public.members m on m.user_id = po.user_id
  where po.id = p_post and po.created_at > now() - interval '10 minutes';
  if not found then return null; end if;
  insert into private.push_log (post_id) values (p.id) on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then return null; end if;
  return jsonb_build_object(
    'post', jsonb_build_object('id', p.id, 'day', p.day, 'kind', p.kind, 'body', p.body, 'verse', p.verse, 'name', p.name),
    'subs', coalesce((
      select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'keys', jsonb_build_object('p256dh', s.p256dh, 'auth', s.auth)))
      from private.push_subs s join public.members a on a.user_id = s.user_id
      where a.status = 'active' and s.user_id <> p.user_id
        and case p.kind when 'share' then s.want_share else s.want_question end), '[]'::jsonb));
end;
$$;

-- push 함수 전용(service_role): 시험 알림을 받을 한 사람의 기기들(활동 중인 교인)
create or replace function public.push_subs_of_member(p_user uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'keys', jsonb_build_object('p256dh', s.p256dh, 'auth', s.auth))), '[]'::jsonb)
  from private.push_subs s join public.members a on a.user_id = s.user_id
  where s.user_id = p_user and a.status = 'active';
$$;

-- 나눔이든 질문이든 올라오면 push 함수를 부른다(pg_net, 비동기).
create or replace function private.on_post_insert()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  perform net.http_post(
    url := 'https://khxwbstnhiimwcdchtjy.supabase.co/functions/v1/push',
    body := jsonb_build_object('post_id', new.id),
    headers := '{"Content-Type": "application/json"}'::jsonb,
    timeout_milliseconds := 10000);
  return new;
end;
$$;

drop trigger if exists posts_question_push on public.posts;
create trigger posts_push after insert on public.posts
for each row execute function private.on_post_insert();

revoke execute on function public.save_my_push(text, text, text, boolean, boolean), public.my_push(text),
  public.push_post_targets(bigint), public.push_subs_of_member(uuid) from public, anon, authenticated;
grant execute on function public.save_my_push(text, text, text, boolean, boolean), public.my_push(text) to authenticated;
grant execute on function public.push_post_targets(bigint), public.push_subs_of_member(uuid) to service_role;

-- 관리자 전용 알림에 쓰던 함수들은 위 함수들로 바뀌어 더는 쓰지 않으므로 지운다.
drop function if exists public.admin_save_push(text, text, text);
drop function if exists public.my_push_on(text);
drop function if exists public.push_question_targets(bigint);
drop function if exists public.push_subs_of_admin(uuid);
drop function if exists private.on_question_insert();

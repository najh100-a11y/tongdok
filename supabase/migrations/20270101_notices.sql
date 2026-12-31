-- 진실한숲 통독: 교회가 정한 시각에 한 번 보내는 알림
-- 알림을 켠 교인의 기기 모두에게 보낸다. 나눔 알림이나 질문 알림을 꺼 두었어도 간다.
-- 보낼 시각이 되면 pg_cron이 push 함수를 부르고, 함수는 번호만 받아 DB에서 다시 확인한다.
-- 시각이 안 됐거나, 두 시간이 지났거나, 이미 보낸 알림이면 보내지 않는다.

create extension if not exists pg_cron;

create table private.notices (
  id bigint generated always as identity primary key,
  title text not null check (length(title) between 1 and 60),
  body text not null check (length(body) between 1 and 200),
  url text not null default './' check (url like './%'),
  send_at timestamptz not null,
  only_user uuid,            -- 시험할 때 받을 한 사람. 비어 있으면 모두에게 보낸다
  sent_at timestamptz,
  devices int                -- 보낼 때 알림이 켜져 있던 기기 수
);
alter table private.notices enable row level security;

-- push 함수 전용(service_role): 보낼 때가 된 알림이면 한 번만 내용과 받을 기기를 돌려준다.
create or replace function public.push_notice_targets(p_notice bigint)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare n record; subs jsonb;
begin
  update private.notices set sent_at = now()
  where id = p_notice and sent_at is null and send_at <= now() and send_at > now() - interval '2 hours'
  returning * into n;
  if not found then return null; end if;
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'keys', jsonb_build_object('p256dh', s.p256dh, 'auth', s.auth))), '[]'::jsonb)
  into subs
  from private.push_subs s join public.members a on a.user_id = s.user_id
  where a.status = 'active' and (n.only_user is null or s.user_id = n.only_user);
  update private.notices set devices = jsonb_array_length(subs) where id = n.id;
  return jsonb_build_object('notice', jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body, 'url', n.url), 'subs', subs);
end;
$$;

-- 때가 된 알림마다 push 함수를 부른다. pg_cron이 부른다.
create or replace function private.send_due_notices()
returns int language plpgsql security definer set search_path = ''
as $$
declare r record; c int := 0;
begin
  for r in select id from private.notices
           where sent_at is null and send_at <= now() and send_at > now() - interval '2 hours' loop
    perform net.http_post(
      url := 'https://khxwbstnhiimwcdchtjy.supabase.co/functions/v1/push',
      body := jsonb_build_object('notice_id', r.id),
      headers := '{"Content-Type": "application/json"}'::jsonb,
      timeout_milliseconds := 20000);
    c := c + 1;
  end loop;
  return c;
end;
$$;

revoke execute on function public.push_notice_targets(bigint) from public, anon, authenticated;
grant execute on function public.push_notice_targets(bigint) to service_role;
revoke execute on function private.send_due_notices() from public, anon, authenticated;

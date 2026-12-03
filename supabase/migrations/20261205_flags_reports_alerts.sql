-- 동백(바로 공개 미션): 올릴 때 자동 점검, 방문자 신고, 묶음 알림 예약
-- 화면의 ED.camellia.openPublish·reports, public-gallery의 OPEN_EDITIONS와 짝. 다른 미션에는 flag가 붙지 않는다.

create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

alter table public.records add column flags_alerted_at timestamptz;          -- 묶음 알림(하루 두 번)을 보낸 때
alter table public.record_reports add column photo smallint check (photo between 1 and 6);  -- 몇 번째 사진을 보다가 신고했는지
create unique index record_reports_once on public.record_reports (record_id, device_id);   -- 같은 기기는 한 기록에 한 번

-- 1) 올릴 때 자동 점검 + flag·더 올린 사진 칸 지키기
--    INSERT: 올린 사람이 보낸 flags는 버리고 서버가 다시 정한다. extra_photos는 자기 폴더의 «기록id-x1~4.jpg»만 남긴다.
--    UPDATE: 운영진과 서버 함수(app.claiming)만 flags·extra_photos를 바꿀 수 있다. 올린 사람이 보낸 값은 예전 값으로 되돌린다.
create or replace function public.records_flags()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_f text[] := '{}'; v_paths text[]; v_m text[]; v_day date;
begin
  if tg_op = 'UPDATE' then
    if coalesce(current_setting('app.claiming', true), '') = '1'
       or public.has_edition_role(array['reviewer','admin','superadmin'], old.edition) then
      return new;
    end if;
    new.flags := old.flags; new.flags_alerted_at := old.flags_alerted_at; new.extra_photos := old.extra_photos;
    return new;
  end if;

  new.flags := '[]'::jsonb; new.flags_alerted_at := null;
  select coalesce(jsonb_agg(x.e order by x.n), '[]'::jsonb) into new.extra_photos
    from jsonb_array_elements(coalesce(new.extra_photos, '[]'::jsonb)) with ordinality as x(e, n)
   where jsonb_typeof(x.e) = 'object'
     and x.e->>'path' ~ ('^' || new.author::text || '/' || new.id::text || '-x[1-4]\.jpg$')
     and (x.e->>'preview' is null or x.e->>'preview' ~ ('^' || new.author::text || '/' || new.id::text || '-x[1-4]s\.jpg$'));
  if not (new.edition = any (array['camellia'])) then return new; end if;

  -- dup: 이 기록의 사진과 내용(eTag)이 같은 파일이 다른 기록에 이미 있다
  v_paths := array_remove(array[new.photo1_path, new.photo2_path] || array(select e->>'path' from jsonb_array_elements(new.extra_photos) e), null);
  if exists (select 1 from storage.objects a
               join storage.objects b on b.bucket_id = a.bucket_id and b.metadata->>'eTag' = a.metadata->>'eTag' and b.name <> a.name
              where a.bucket_id = 'record-photos' and a.name = any (v_paths)
                and b.name ~ '-(1|2|x[1-4])\.jpg$'
                and b.name !~ ('^' || new.author::text || '/' || new.id::text || '-')) then
    v_f := array_append(v_f, 'dup');
  end if;
  -- burst: 같은 기기에서 10분 안에 6번째부터
  if coalesce(new.device_id, '') <> '' and
     (select count(*) from public.records r where r.edition = new.edition and r.device_id = new.device_id and r.created_at > now() - interval '10 minutes') >= 5 then
    v_f := array_append(v_f, 'burst');
  end if;
  -- area: 위치가 사각형 [[33.0,125.8],[35.6,129.6]] 밖
  if new.lat is not null and new.lng is not null and not (new.lat between 33.0 and 35.6 and new.lng between 125.8 and 129.6) then
    v_f := array_append(v_f, 'area');
  end if;
  -- date: 찍은 때가 미션 기간(editions.period «2026. 12. 1 ~ 2027. 2. 28») 밖이거나 7일 넘게 전
  if new.taken_at is not null and coalesce(new.taken_src, '') <> 'unknown' then
    v_day := (new.taken_at at time zone 'Asia/Seoul')::date;
    select regexp_match(e.period, '(\d{4})\.\s*(\d{1,2})\.\s*(\d{1,2})\s*~\s*(\d{4})\.\s*(\d{1,2})\.\s*(\d{1,2})') into v_m from public.editions e where e.slug = new.edition;
    if new.taken_at < now() - interval '7 days'
       or (v_m is not null and (v_day < make_date(v_m[1]::int, v_m[2]::int, v_m[3]::int) or v_day > make_date(v_m[4]::int, v_m[5]::int, v_m[6]::int))) then
      v_f := array_append(v_f, 'date');
    end if;
  end if;
  new.flags := to_jsonb(v_f);
  return new;
end $$;
-- 이름 순서로 records_bi(작성자·올린 때) → records_bu → records_chip 다음에 돈다
create trigger records_flags before insert or update on public.records
  for each row execute function public.records_flags();

-- 2) 방문자 신고: 서버 함수(record-report)만 부른다. 숨기지 않고 flag만 붙인다(숨김은 올린 사람과 운영진만).
--    같은 기기 하루 5건, 한 기록에 한 번. notify = 이 기록에 그 사유의 flag가 처음 붙었다(슬랙으로 바로 알릴 것)
create or replace function public.record_report(p_record uuid, p_reason text, p_device text, p_photo integer default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.records; v_flag text; v_new boolean := false;
begin
  if p_reason is null or p_reason not in ('face','offtopic','inappropriate','other')
     or p_device is null or char_length(p_device) not between 8 and 64 then
    return jsonb_build_object('ok', false, 'error', 'bad request');
  end if;
  select * into v from public.records where id = p_record;
  if not found or not (v.edition = any (array['camellia'])) or not v.share
     or v.status not in ('approved','pending','held') or '숨김' = any (coalesce(v.review_reasons, '{}')) then
    return jsonb_build_object('ok', false, 'error', 'not found');
  end if;
  if exists (select 1 from public.record_reports where record_id = p_record and device_id = p_device) then
    return jsonb_build_object('ok', true, 'already', true, 'notify', false);
  end if;
  if (select count(*) from public.record_reports where device_id = p_device and created_at > now() - interval '1 day') >= 5 then
    return jsonb_build_object('ok', false, 'error', 'limit');
  end if;
  insert into public.record_reports (record_id, reason, device_id, photo)
    values (p_record, p_reason, p_device, case when p_photo between 1 and 6 then p_photo end);
  v_flag := 'report:' || p_reason;
  if not (v.flags ? v_flag) then
    perform set_config('app.claiming', '1', true);
    update public.records set flags = flags || to_jsonb(v_flag) where id = p_record;
    perform set_config('app.claiming', '', true);
    v_new := true;
  end if;
  return jsonb_build_object('ok', true, 'notify', v_new, 'id', v.id, 'edition', v.edition,
    'name', coalesce(nullif(v.local_name, ''), v.color_name), 'flag', v_flag,
    'photo', case when p_photo between 1 and 6 then p_photo end,
    'thumb', coalesce(v.photo2_preview, v.photo1_preview, v.photo2_path, v.photo1_path),
    'reports', (select count(*) from public.record_reports where record_id = p_record));
end $$;
revoke all on function public.record_report(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function public.record_report(uuid, text, text, integer) to service_role;

-- 3) 묶음 알림(자동 점검 flag): 아직 알리지 않은 기록을 꺼내고, 슬랙에 보낸 뒤 표시한다. 서버 함수(flag-digest)만 부른다
create or replace function public.flag_digest_list()
returns table (id uuid, edition text, name text, flags jsonb, thumb text, created_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select r.id, r.edition, coalesce(nullif(r.local_name, ''), r.color_name), r.flags,
         coalesce(r.photo2_preview, r.photo1_preview, r.photo2_path, r.photo1_path), r.created_at
    from public.records r
   where r.flags_alerted_at is null and r.status <> 'rejected'
     and exists (select 1 from jsonb_array_elements_text(r.flags) f where f in ('dup','burst','area','date'))
   order by r.created_at limit 40;
$$;
create or replace function public.flag_digest_mark(p_ids uuid[])
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform set_config('app.claiming', '1', true);
  update public.records set flags_alerted_at = now() where id = any (p_ids) and flags_alerted_at is null;
  perform set_config('app.claiming', '', true);
end $$;
revoke all on function public.flag_digest_list() from public, anon, authenticated;
revoke all on function public.flag_digest_mark(uuid[]) from public, anon, authenticated;
grant execute on function public.flag_digest_list() to service_role;
grant execute on function public.flag_digest_mark(uuid[]) to service_role;

-- 4) 하루 두 번(09시·18시 KST = 00시·09시 UTC) flag-digest를 부른다.
--    여기 적힌 키는 브라우저에도 들어 있는 공개 키다(비밀 아님). 함수는 이미 알린 기록을 다시 보내지 않으므로 누가 불러도 같은 알림이 반복되지 않는다.
select cron.schedule('flag-digest-0900kst', '0 0 * * *', $cron$
  select net.http_post(url := 'https://wyzgzidtholzrokhvzrr.supabase.co/functions/v1/flag-digest',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Ind5emd6aWR0aG9senJva2h2enJyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQxMTQ4MjksImV4cCI6MjEwOTY5MDgyOX0.amqEEP42UFeHhof4oxZpkz_GSj2_-bdQEa1rXhfNUPE', 'apikey', 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Ind5emd6aWR0aG9senJva2h2enJyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQxMTQ4MjksImV4cCI6MjEwOTY5MDgyOX0.amqEEP42UFeHhof4oxZpkz_GSj2_-bdQEa1rXhfNUPE'),
    body := '{}'::jsonb) $cron$);
select cron.schedule('flag-digest-1800kst', '0 9 * * *', $cron$
  select net.http_post(url := 'https://wyzgzidtholzrokhvzrr.supabase.co/functions/v1/flag-digest',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Ind5emd6aWR0aG9senJva2h2enJyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQxMTQ4MjksImV4cCI6MjEwOTY5MDgyOX0.amqEEP42UFeHhof4oxZpkz_GSj2_-bdQEa1rXhfNUPE', 'apikey', 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Ind5emd6aWR0aG9senJva2h2enJyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQxMTQ4MjksImV4cCI6MjEwOTY5MDgyOX0.amqEEP42UFeHhof4oxZpkz_GSj2_-bdQEa1rXhfNUPE'),
    body := '{}'::jsonb) $cron$);

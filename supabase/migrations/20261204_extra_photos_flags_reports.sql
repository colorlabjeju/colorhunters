-- 동백(바로 공개 미션): 추가 사진, 확인 필요 표시, 방문자 신고 기록
-- extra_photos: [{path, preview}] 최대 4장 (① ② 말고 더 올린 사진)
-- flags: ["face","dup","burst","area","date","report:face", …] — 운영진이 다시 볼 기록. 서버 함수와 운영진만 바꾼다
alter table public.records
  add column extra_photos jsonb not null default '[]'::jsonb
    check (jsonb_typeof(extra_photos) = 'array' and jsonb_array_length(extra_photos) <= 4),
  add column flags jsonb not null default '[]'::jsonb
    check (jsonb_typeof(flags) = 'array');

-- 방문자 신고(하루 5건 제한과 이력). 쓰기는 서버 함수만, 읽기는 그 미션 운영진만
create table public.record_reports (
  id uuid primary key default gen_random_uuid(),
  record_id uuid not null references public.records(id) on delete cascade,
  reason text not null check (reason in ('face','offtopic','inappropriate','other')),
  device_id text not null check (char_length(device_id) <= 64),
  created_at timestamptz not null default now()
);
create index record_reports_device_day on public.record_reports (device_id, created_at);
alter table public.record_reports enable row level security;
create policy "reports staff read" on public.record_reports
  for select to authenticated
  using (exists (select 1 from public.records r where r.id = record_reports.record_id
                 and public.has_edition_role(array['reviewer','admin','superadmin'], r.edition)));

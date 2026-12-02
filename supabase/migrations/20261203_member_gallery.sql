-- 수집단 기록: 초대형 미션(지금은 울릉)의 수집단원끼리 서로의 기록을 본다.
-- records 읽기 정책은 그대로 둔다(정책으로 열면 정확한 GPS·exif·device_id 칸까지 열리므로).
-- 대신 필요한 칸만 돌려주는 함수와, 미리보기 사진만 여는 storage 정책을 더한다.

-- 1) 필요한 칸만 돌려주는 함수
--    · 부를 수 있는 사람: 그 미션의 역할(surveyor·instructor·reviewer·admin·superadmin)이 있고, 미션이 초대형(invite)일 때만. 아니면 빈 결과.
--    · 내보내는 기록: 공유에 동의(share)했고, 반려가 아니고, «시험 기록»이 아니고, 이름이 zztest로 시작하지 않는 것.
--    · 내보내지 않는 칸: author(uuid), 정확한 lat/lng, exif1/2, device_id, user_agent, gps_accuracy_m, 원본 사진 경로, review_memo.
create or replace function public.member_gallery(p_edition text)
returns table (
  id uuid, is_mine boolean, nickname text, category text, subcat text, area text,
  local_name text, color_name text, usage text, story text, weather text,
  taken_at timestamptz, created_at timestamptz, lat_r numeric, lng_r numeric,
  colors jsonb, photo_preview text, status text
)
language sql stable security definer set search_path = ''
as $$
  select r.id,
         r.author = (select auth.uid()),
         coalesce(
           (select p.nickname from public.participations p where p.user_id = r.author and p.edition = r.edition limit 1),
           (select i.nickname from public.invites i where i.user_id = r.author order by i.redeemed_at desc nulls last limit 1)),
         r.category, r.subcat, r.area, r.local_name, r.color_name, r.usage, r.story, r.weather,
         date_trunc('hour', r.taken_at),            -- 찍은 때는 시까지만
         r.created_at,
         round(r.lat::numeric, 3), round(r.lng::numeric, 3),   -- 약 100m
         r.colors,
         coalesce(r.photo2_preview, r.photo1_preview),
         r.status
    from public.records r
   where r.edition = p_edition
     and r.share
     and r.status <> 'rejected'
     and not ('시험 기록' = any(coalesce(r.review_reasons, '{}')))
     and coalesce(r.color_name, '') not ilike 'zztest%'
     and public.has_edition_role(array['surveyor','instructor','reviewer','admin','superadmin'], p_edition)
     and exists (select 1 from public.editions e where e.slug = p_edition and e.status = 'invite')
   order by r.created_at desc;
$$;
revoke all on function public.member_gallery(text) from public, anon;
grant execute on function public.member_gallery(text) to authenticated;

-- 2) 미리보기 사진만 여는 storage 읽기 정책
--    정책 안에서 records를 바로 읽으면 부르는 사람의 records 읽기 정책(자기 기록만)이 적용되어 남의 미리보기를 찾지 못한다.
--    그래서 «이 파일이 수집단원이 볼 수 있는 미리보기인가»만 답하는 함수를 둔다. 원본(photo1_path·photo2_path·photo1_keyring_path)은 열지 않는다.
create or replace function public.is_member_preview(p_name text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
      from public.records r
      join public.editions e on e.slug = r.edition
     where (r.photo1_preview = p_name or r.photo2_preview = p_name)
       and r.share
       and r.status <> 'rejected'
       and e.status = 'invite'
       and public.has_edition_role(array['surveyor','instructor'], r.edition));
$$;
revoke all on function public.is_member_preview(text) from public, anon;
grant execute on function public.is_member_preview(text) to authenticated;

create policy "photos read member previews" on storage.objects
  for select to authenticated
  using (bucket_id = 'record-photos' and public.is_member_preview(name));

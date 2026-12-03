-- 수집단 기록(member_gallery)에 사진 미리보기 두 칸을 따로 더한다: photo1_preview(① 도구와 함께), photo2_preview(② 도구 없이).
--  · photo_preview(② 없으면 ①)는 그대로 둔다 — 다른 화면이 쓴다.
--  · 원본 경로(photo1_path, photo2_path, photo1_keyring_path)는 계속 넣지 않는다.
-- 돌려주는 칸이 바뀌므로 지우고 다시 만든다(같은 트랜잭션). 다른 칸·조건·권한은 그대로.
drop function public.member_gallery(text);
create function public.member_gallery(p_edition text)
returns table (
  id uuid, is_mine boolean, nickname text, category text, subcat text, area text,
  local_name text, color_name text, usage text, story text, weather text,
  taken_at timestamptz, created_at timestamptz, lat_r numeric, lng_r numeric,
  colors jsonb, photo_preview text, status text,
  comment_count integer, last_comment_at timestamptz, ask_open boolean, ask_note text,
  last_talk_body text, last_talk_nick text,
  photo1_preview text, photo2_preview text
)
language sql stable security definer set search_path = ''
as $$
  select r.id,
         r.author = (select auth.uid()),
         coalesce(
           (select p.nickname from public.participations p where p.user_id = r.author and p.edition = r.edition limit 1),
           (select i.nickname from public.invites i where i.user_id = r.author order by i.redeemed_at desc nulls last limit 1)),
         r.category, r.subcat, r.area, r.local_name, r.color_name, r.usage, r.story, r.weather,
         date_trunc('hour', r.taken_at),
         r.created_at,
         round(r.lat::numeric, 3), round(r.lng::numeric, 3),
         r.colors,
         coalesce(r.photo2_preview, r.photo1_preview),
         r.status,
         (select count(*)::int from public.record_comments c where c.record_id = r.id and not c.hidden),
         (select max(c.created_at) from public.record_comments c where c.record_id = r.id and not c.hidden),
         r.ask_open, r.ask_note,
         lt.body, lt.nick,
         r.photo1_preview, r.photo2_preview
    from public.records r
    left join lateral (
      select left(btrim(c.body), 60) as body,
             (select case when n.nick is null or n.nick ~ '^(수집단|참여자)\s*\d+\s*번?$' or n.nick ~ '^\d+$' then '수집단원' else n.nick end
                from (select btrim(coalesce(
                        (select p.nickname from public.participations p where p.user_id = c.author and p.edition = r.edition limit 1),
                        (select i.nickname from public.invites i where i.user_id = c.author order by i.redeemed_at desc nulls last limit 1))) as nick) n) as nick
        from public.record_comments c
       where c.record_id = r.id and not c.hidden and c.kind in ('story','name','question')
       order by c.created_at desc, c.id desc
       limit 1
    ) lt on true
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

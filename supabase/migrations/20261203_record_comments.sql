-- 주민 이야기: 초대형 미션(지금은 울릉)의 수집단원끼리 기록에 이야기를 보탠다.
-- 수집단원은 표를 직접 읽거나 쓰지 않고 아래 함수로만 쓴다. 표의 직접 읽기·쓰기는 그 미션 운영진만.

-- 1) 이야기 표
create table public.record_comments (
  id uuid primary key default gen_random_uuid(),
  record_id uuid not null references public.records(id) on delete cascade,
  author uuid not null default auth.uid(),
  kind text not null default 'story' check (kind in ('story','name','question','cheer')),  -- 이야기 보태기 / 다른 이름 / 물어보기 / 한마디
  body text not null check (char_length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  hidden boolean not null default false,
  hidden_by uuid
);
create index record_comments_record_created on public.record_comments (record_id, created_at);
alter table public.record_comments enable row level security;
create policy "comments staff all" on public.record_comments
  for all to authenticated
  using (exists (select 1 from public.records r where r.id = record_comments.record_id
                 and public.has_edition_role(array['reviewer','admin','superadmin'], r.edition)))
  with check (exists (select 1 from public.records r where r.id = record_comments.record_id
                 and public.has_edition_role(array['reviewer','admin','superadmin'], r.edition)));

-- 2) «주민 이야기를 기다려요» 칸
alter table public.records
  add column ask_open boolean not null default false,
  add column ask_note text;

-- 3) 이 기록을 볼 수 있는 사람인가: 작성자 본인, 그 미션 운영진, 또는 같은 초대형 미션의 수집단원(공유에 동의한, 반려·시험 기록이 아닌 기록)
create or replace function public.member_can_see(p_record uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.records r
     where r.id = p_record
       and ( r.author = (select auth.uid())
          or public.has_edition_role(array['reviewer','admin','superadmin'], r.edition)
          or ( public.has_edition_role(array['surveyor','instructor'], r.edition)
               and exists (select 1 from public.editions e where e.slug = r.edition and e.status = 'invite')
               and r.share
               and r.status <> 'rejected'
               and not ('시험 기록' = any(coalesce(r.review_reasons, '{}'))) ) ));
$$;
revoke all on function public.member_can_see(uuid) from public, anon;
grant execute on function public.member_can_see(uuid) to authenticated;

-- 4) 이야기 읽기: 숨긴 글은 그 미션 운영진에게만 보인다. 별칭이 없거나 번호뿐이면 «수집단원»
create or replace function public.comments_list(p_record uuid)
returns table (id uuid, kind text, body text, created_at timestamptz, edited_at timestamptz,
               is_mine boolean, is_record_author boolean, nickname text, hidden boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare v_ed text; v_author uuid; v_staff boolean;
begin
  if not public.member_can_see(p_record) then raise exception 'not allowed'; end if;
  select r.edition, r.author into v_ed, v_author from public.records r where r.id = p_record;
  v_staff := public.has_edition_role(array['reviewer','admin','superadmin'], v_ed);
  return query
    select c.id, c.kind, c.body, c.created_at, c.edited_at,
           c.author = auth.uid(), c.author = v_author,
           (select case when n.nick is null or n.nick ~ '^(수집단|참여자)\s*\d+\s*번?$' or n.nick ~ '^\d+$' then '수집단원' else n.nick end
              from (select btrim(coalesce(
                      (select p.nickname from public.participations p where p.user_id = c.author and p.edition = v_ed limit 1),
                      (select i.nickname from public.invites i where i.user_id = c.author order by i.redeemed_at desc nulls last limit 1))) as nick) n),
           c.hidden
      from public.record_comments c
     where c.record_id = p_record and (v_staff or not c.hidden)
     order by c.created_at, c.id;
end $$;
revoke all on function public.comments_list(uuid) from public, anon;
grant execute on function public.comments_list(uuid) to authenticated;

-- 이야기 남기기: 한 사람이 1분에 5개까지
create or replace function public.comment_add(p_record uuid, p_kind text, p_body text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_body text := btrim(coalesce(p_body, ''));
begin
  if auth.uid() is null or not public.member_can_see(p_record) then raise exception 'not allowed'; end if;
  if p_kind is null or p_kind not in ('story','name','question','cheer') then raise exception 'bad kind'; end if;
  if char_length(v_body) < 1 or char_length(v_body) > 1000 then raise exception 'bad body'; end if;
  if (select count(*) from public.record_comments c where c.author = auth.uid() and c.created_at > now() - interval '1 minute') >= 5 then
    raise exception 'too many';
  end if;
  insert into public.record_comments (record_id, author, kind, body) values (p_record, auth.uid(), p_kind, v_body) returning id into v_id;
  return v_id;
end $$;
revoke all on function public.comment_add(uuid, text, text) from public, anon;
grant execute on function public.comment_add(uuid, text, text) to authenticated;

-- 고치기: 쓴 사람만
create or replace function public.comment_edit(p_id uuid, p_body text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_body text := btrim(coalesce(p_body, '')); v_rec uuid;
begin
  select c.record_id into v_rec from public.record_comments c where c.id = p_id and c.author = auth.uid();
  if v_rec is null or not public.member_can_see(v_rec) then raise exception 'not allowed'; end if;
  if char_length(v_body) < 1 or char_length(v_body) > 1000 then raise exception 'bad body'; end if;
  update public.record_comments set body = v_body, edited_at = now() where id = p_id;
end $$;
revoke all on function public.comment_edit(uuid, text) from public, anon;
grant execute on function public.comment_edit(uuid, text) to authenticated;

-- 지우기: 쓴 사람 또는 그 미션 운영진
create or replace function public.comment_delete(p_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_author uuid; v_ed text;
begin
  select c.author, r.edition into v_author, v_ed from public.record_comments c join public.records r on r.id = c.record_id where c.id = p_id;
  if v_author is null or not (v_author = auth.uid() or public.has_edition_role(array['reviewer','admin','superadmin'], v_ed)) then
    raise exception 'not allowed';
  end if;
  delete from public.record_comments where id = p_id;
end $$;
revoke all on function public.comment_delete(uuid) from public, anon;
grant execute on function public.comment_delete(uuid) to authenticated;

-- 숨기기·보이기: 그 미션 운영진만
create or replace function public.comment_hide(p_id uuid, p_hidden boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_ed text;
begin
  select r.edition into v_ed from public.record_comments c join public.records r on r.id = c.record_id where c.id = p_id;
  if v_ed is null or not public.has_edition_role(array['reviewer','admin','superadmin'], v_ed) then raise exception 'not allowed'; end if;
  update public.record_comments set hidden = coalesce(p_hidden, false), hidden_by = case when coalesce(p_hidden, false) then auth.uid() end where id = p_id;
end $$;
revoke all on function public.comment_hide(uuid, boolean) from public, anon;
grant execute on function public.comment_hide(uuid, boolean) to authenticated;

-- 5) «이야기를 기다려요» 켜고 끄기: 올린 사람 또는 그 미션 운영진.
--    records의 수정 트리거(records_before_update)는 작성자가 바꿀 수 있는 칸만 받고 나머지는 예전 값으로 되돌리므로,
--    이 두 칸만 바꾸는 함수를 따로 둔다(트리거의 기존 «app.claiming» 통과 표시를 이 한 문장에만 쓴다).
create or replace function public.record_ask_set(p_record uuid, p_open boolean, p_note text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_author uuid; v_ed text;
begin
  select r.author, r.edition into v_author, v_ed from public.records r where r.id = p_record;
  if v_author is null or not (v_author = auth.uid() or public.has_edition_role(array['reviewer','admin','superadmin'], v_ed)) then
    raise exception 'not allowed';
  end if;
  perform set_config('app.claiming', '1', true);
  update public.records set ask_open = coalesce(p_open, false), ask_note = nullif(left(btrim(coalesce(p_note, '')), 200), '') where id = p_record;
  perform set_config('app.claiming', '', true);
end $$;
revoke all on function public.record_ask_set(uuid, boolean, text) from public, anon;
grant execute on function public.record_ask_set(uuid, boolean, text) to authenticated;

-- 6) 새 이야기 알림용 숫자: 그때(p_since) 뒤에 남이 쓴, 숨기지 않은 글
--    on_mine = 내 기록에 달린 글 · on_joined = 내가 이야기를 단 (남의) 기록에 달린 글
create or replace function public.comment_news(p_edition text, p_since timestamptz)
returns table (on_mine integer, on_joined integer)
language sql stable security definer set search_path = ''
as $$
  select
    (select count(*)::int from public.record_comments c join public.records r on r.id = c.record_id
      where r.edition = p_edition and r.author = (select auth.uid()) and c.author <> (select auth.uid())
        and not c.hidden and c.created_at > coalesce(p_since, '-infinity')),
    (select count(*)::int from public.record_comments c join public.records r on r.id = c.record_id
      where r.edition = p_edition and r.author <> (select auth.uid()) and c.author <> (select auth.uid())
        and not c.hidden and c.created_at > coalesce(p_since, '-infinity')
        and public.member_can_see(r.id)
        and exists (select 1 from public.record_comments m where m.record_id = c.record_id and m.author = (select auth.uid())));
$$;
revoke all on function public.comment_news(text, timestamptz) from public, anon;
grant execute on function public.comment_news(text, timestamptz) to authenticated;

-- 7) member_gallery에 칸 추가: comment_count(숨긴 것 제외), last_comment_at, ask_open, ask_note
--    돌려주는 칸이 바뀌므로 지우고 다시 만든다(같은 트랜잭션 안에서).
drop function public.member_gallery(text);
create function public.member_gallery(p_edition text)
returns table (
  id uuid, is_mine boolean, nickname text, category text, subcat text, area text,
  local_name text, color_name text, usage text, story text, weather text,
  taken_at timestamptz, created_at timestamptz, lat_r numeric, lng_r numeric,
  colors jsonb, photo_preview text, status text,
  comment_count integer, last_comment_at timestamptz, ask_open boolean, ask_note text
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
         r.ask_open, r.ask_note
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

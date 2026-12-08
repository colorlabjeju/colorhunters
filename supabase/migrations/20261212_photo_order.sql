-- 내 기록 «사진 정리»: 보여 줄 순서(photo_order)와 숨김(photo_hidden)
-- 사진 파일·색(colors)·짚은 자리(target_xy)는 건드리지 않는다. 이미 있는 기록은 값이 비어 있어 지금과 똑같이 보인다.
-- 사진 열쇠: 'p1'(도구와 함께) · 'p2'(대표/도구 없이) · 'x1'~'x4'(더 올린 사진 — 파일 이름 «…-x번호.jpg»의 번호)

alter table public.records
  add column if not exists photo_order text[],
  add column if not exists photo_hidden text[] not null default '{}',
  add column if not exists photo_edited_at timestamptz;

-- 기록에 실제로 있는 사진 열쇠 (기본 순서: p2 → p1 → x1…x4 = 지금 화면의 순서)
create or replace function public.record_photo_keys(r public.records)
returns text[] language sql stable set search_path to '' as $$
  select array_remove(array[
           case when r.photo2_path is not null then 'p2' end,
           case when r.photo1_path is not null then 'p1' end], null)
      || coalesce((select array_agg(t.k order by t.k)
                     from (select distinct 'x' || substring(e->>'path' from '-x([1-4])\.jpg$') as k
                             from jsonb_array_elements(case when jsonb_typeof(r.extra_photos) = 'array' then r.extra_photos else '[]'::jsonb end) e
                            where e->>'path' ~ '-x[1-4]\.jpg$') t), '{}');
$$;

-- 색을 읽은 사진(숨길 수 없는 사진)
--  · 색마다 적힌 사진 번호(colors.colors[].photo), 사진 속 색을 읽은 사진(colors.comp_src.photo), 예전 방식의 colors.roi.photo
--  · 짚은 자리(target_xy)가 놓인 사진: 도구와 함께 찍은 사진이 있으면 p1, 없으면 p2
create or replace function public.record_color_photos(r public.records)
returns text[] language sql stable set search_path to '' as $$
  select coalesce(array(
    select distinct t.k
      from (
        select 'p' || (c->>'photo') as k
          from jsonb_array_elements(case when jsonb_typeof(r.colors->'colors') = 'array' then r.colors->'colors' else '[]'::jsonb end) c
         where c->>'photo' in ('1','2')
        union all select 'p' || (r.colors->'comp_src'->>'photo') where r.colors->'comp_src'->>'photo' in ('1','2')
        union all select 'p' || (r.colors->'roi'->>'photo')      where r.colors->'roi'->>'photo' in ('1','2')
        union all select case when r.photo1_path is not null then 'p1' else 'p2' end
                   where r.target_xy is not null or r.colors is null
      ) t
     where t.k = any(public.record_photo_keys(r))
     order by t.k), '{}');
$$;

-- 보여 줄 순서: photo_order에 적힌 것(실제로 있는 열쇠만) 먼저, 적히지 않은 사진은 기본 순서로 뒤에
create or replace function public.record_photo_list(r public.records)
returns text[] language sql stable set search_path to '' as $$
  select coalesce(array(
    select k.key
      from unnest(public.record_photo_keys(r)) with ordinality as k(key, n)
     order by coalesce(array_position(r.photo_order, k.key), 1000), k.n), '{}');
$$;

-- 순서·숨김 값 점검. 괜찮으면 '', 아니면 까닭
create or replace function public.record_photo_err(r public.records, p_order text[], p_hidden text[])
returns text language plpgsql stable set search_path to '' as $$
declare v_keys text[] := public.record_photo_keys(r);
        v_hid text[] := coalesce(p_hidden, '{}');
begin
  if p_order is not null then
    if cardinality(p_order) > 6 or array_position(p_order, null) is not null
       or not (p_order <@ v_keys)
       or cardinality(p_order) <> (select count(distinct x) from unnest(p_order) x) then
      return 'bad photo order';
    end if;
  end if;
  if cardinality(v_hid) > 0 then
    if array_position(v_hid, null) is not null
       or not (v_hid <@ v_keys)
       or cardinality(v_hid) <> (select count(distinct x) from unnest(v_hid) x) then
      return 'bad photo hidden';
    end if;
    if v_hid && public.record_color_photos(r) then
      return 'color photo cannot be hidden';
    end if;
    if cardinality(v_hid) >= cardinality(v_keys) then
      return 'all photos hidden';
    end if;
  end if;
  return '';
end $$;

-- 수집단 갤러리의 카드 사진(표지): 숨기지 않은 ①·② 사진 가운데 순서가 가장 앞인 것의 미리보기
-- (수집단 갤러리는 ①·② 미리보기만 내보낸다. 값이 비어 있는 예전 기록은 지금처럼 ② → ①)
create or replace function public.record_cover_preview(r public.records)
returns text language sql stable set search_path to '' as $$
  select case k.key when 'p1' then r.photo1_preview else r.photo2_preview end
    from unnest(public.record_photo_list(r)) with ordinality as k(key, n)
   where k.key in ('p1','p2')
     and not (k.key = any(r.photo_hidden))
     and (case k.key when 'p1' then r.photo1_preview else r.photo2_preview end) is not null
   order by k.n
   limit 1;
$$;

revoke all on function public.record_photo_keys(public.records), public.record_color_photos(public.records),
  public.record_photo_list(public.records), public.record_photo_err(public.records, text[], text[]),
  public.record_cover_preview(public.records) from public, anon, authenticated;

-- 올릴 때: 고른 순서·숨김을 함께 받되 같은 점검을 거친다
create or replace function public.records_before_insert()
 returns trigger language plpgsql security definer set search_path to '' as $function$
declare v_err text;
begin
  new.author := auth.uid();
  new.status := 'pending';
  new.review_reasons := '{}';
  new.review_memo := '';
  new.reviewed_by := null;
  new.reviewed_at := null;
  new.created_at := now();
  new.light := coalesce(new.light, '');
  new.weather := coalesce(new.weather, '');
  new.photo_hidden := coalesce(new.photo_hidden, '{}');
  new.photo_edited_at := null;
  if new.photo_order is not null or cardinality(new.photo_hidden) > 0 then
    v_err := public.record_photo_err(new, new.photo_order, new.photo_hidden);
    if v_err <> '' then raise exception '%', v_err; end if;
  end if;
  return new;
end $function$;

-- 수집단원이 읽을 수 있는 미리보기: 숨긴 사진의 미리보기는 뺀다
create or replace function public.is_member_preview(p_name text)
 returns boolean language sql stable security definer set search_path to '' as $function$
  select exists (
    select 1
      from public.records r
      join public.editions e on e.slug = r.edition
     where ((r.photo1_preview = p_name and not ('p1' = any(r.photo_hidden)))
         or (r.photo2_preview = p_name and not ('p2' = any(r.photo_hidden))))
       and r.share
       and r.status <> 'rejected'
       and e.status = 'invite'
       and public.has_edition_role(array['surveyor','instructor'], r.edition));
$function$;

-- 지금 DB에 있는 함수 본문에서 필요한 곳만 바꾼다(찾는 글이 하나라도 없으면 아무것도 바꾸지 않고 멈춘다)
do $do$
declare d text; p text[]; i int;
  -- [찾을 글, 바꿀 글] 짝
  upd text[] := array[
    -- ① 변수
    $a$v_crop jsonb; v_prev text; v_sub text;$a$,
    $b$v_crop jsonb; v_prev text; v_sub text;
        v_po text[]; v_ph text[]; v_err text;$b$,
    -- ② 운영진: 순서·숨김을 바꾸면 같은 점검을 거치고 때를 남긴다
    $a$    new.author := old.author;
    new.created_at := old.created_at;
    return new;
  end if;
  if old.author is distinct from auth.uid() then$a$,
    $b$    new.photo_hidden := coalesce(new.photo_hidden, '{}');
    if new.photo_order is distinct from old.photo_order or new.photo_hidden is distinct from old.photo_hidden then
      v_err := public.record_photo_err(new, new.photo_order, new.photo_hidden);
      if v_err <> '' then raise exception '%', v_err; end if;
      new.photo_edited_at := now();
    end if;
    new.author := old.author;
    new.created_at := old.created_at;
    return new;
  end if;
  if old.author is distinct from auth.uid() then$b$,
    -- ③ 보완 요청(held)을 다시 낼 때: 순서·숨김은 그대로. 사진이 바뀌어 맞지 않게 되면 비운다
    $a$    new.edition := old.edition;
    new.created_at := old.created_at;
    return new;$a$,
    $b$    new.edition := old.edition;
    new.created_at := old.created_at;
    new.photo_order := old.photo_order; new.photo_hidden := old.photo_hidden; new.photo_edited_at := old.photo_edited_at;
    if public.record_photo_err(new, new.photo_order, new.photo_hidden) <> '' then
      new.photo_order := null; new.photo_hidden := '{}';
    end if;
    return new;$b$,
    -- ④ 작성자가 보낸 값을 따로 들어 둔다
    $a$  v_sub := btrim(coalesce(new.subcat, ''));
  new := old;$a$,
    $b$  v_sub := btrim(coalesce(new.subcat, ''));
  v_po := new.photo_order; v_ph := coalesce(new.photo_hidden, '{}');
  new := old;$b$,
    -- ⑤ 확인 중·인정 기록에서만: 사진 정리(보여 줄 순서·숨김). 사진 파일·색·짚은 자리는 그대로
    $a$    if v_f then new.fields_edited_at := now(); end if;$a$,
    $b$    if v_po is distinct from old.photo_order or v_ph is distinct from old.photo_hidden then
      v_err := public.record_photo_err(old, v_po, v_ph);
      if v_err <> '' then raise exception '%', v_err; end if;
      new.photo_order := v_po; new.photo_hidden := v_ph; new.photo_edited_at := now();
    end if;
    if v_f then new.fields_edited_at := now(); end if;$b$
  ];
  mg text[] := array[
    -- 카드 사진 = 표지(숨기지 않은 ①·② 가운데 순서가 앞인 것)
    $a$         coalesce(r.photo2_preview, r.photo1_preview),$a$,
    $b$         public.record_cover_preview(r),$b$,
    -- 숨긴 사진의 미리보기는 내보내지 않는다
    $a$         r.photo1_preview, r.photo2_preview
    from public.records r$a$,
    $b$         case when not ('p1' = any(r.photo_hidden)) then r.photo1_preview end,
         case when not ('p2' = any(r.photo_hidden)) then r.photo2_preview end
    from public.records r$b$
  ];
begin
  d := pg_get_functiondef('public.records_before_update()'::regprocedure);
  for i in 1 .. cardinality(upd) / 2 loop
    if (length(d) - length(replace(d, upd[2*i-1], ''))) <> length(upd[2*i-1]) then
      raise exception 'records_before_update: 찾는 글 %번이 정확히 한 번 있지 않습니다', i;
    end if;
    d := replace(d, upd[2*i-1], upd[2*i]);
  end loop;
  execute d;

  d := pg_get_functiondef('public.member_gallery(text)'::regprocedure);
  for i in 1 .. cardinality(mg) / 2 loop
    if (length(d) - length(replace(d, mg[2*i-1], ''))) <> length(mg[2*i-1]) then
      raise exception 'member_gallery: 찾는 글 %번이 정확히 한 번 있지 않습니다', i;
    end if;
    d := replace(d, mg[2*i-1], mg[2*i]);
  end loop;
  execute d;
end $do$;

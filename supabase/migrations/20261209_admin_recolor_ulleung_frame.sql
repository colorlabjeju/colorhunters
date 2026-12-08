-- 관리자 색 고치기: 울릉에도 켠다 + 관찰 프레임(frame-gray) 보정 값 보관.
-- 20261208_admin_recolor.sql의 함수를 그대로 다시 만든다. 바뀐 곳은 두 줄뿐:
--  1) 쓸 수 있는 미션: camellia → camellia, ulleung  (화면의 ED.ulleung.adminRecolor와 짝)
--  2) colors.cal 에 p_cal 의 kind('frame-gray')·white·wY·gray(회색 띠 자리와 읽은 L*)가 있으면 함께 남긴다
-- 표는 바꾸지 않는다. 기록의 글·상태·share는 건드리지 않는다.
create or replace function public.admin_recolor(
  p_record uuid, p_kind text,
  p_point jsonb default null, p_comp jsonb default null, p_cal jsonb default null, p_method jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.records; c jsonb; v_from jsonb; v_to jsonb; v_point jsonb; v_edits jsonb; hexre text := '^#[0-9A-Fa-f]{6}$';
begin
  select * into v from public.records where id = p_record for update;
  if not found or auth.uid() is null or not public.has_edition_role(array['admin','superadmin'], v.edition) then
    raise exception 'not allowed';
  end if;
  if not (v.edition = any (array['camellia','ulleung'])) then raise exception 'not enabled'; end if;
  if p_kind is null or p_kind not in ('point','comp','cal','revert') then raise exception 'bad kind'; end if;
  c := coalesce(v.colors, '{}'::jsonb);
  if jsonb_typeof(c->'colors') is distinct from 'array' or jsonb_array_length(c->'colors') = 0 then raise exception 'no colors'; end if;

  -- 값 검사
  if p_point is not null and (jsonb_typeof(p_point) <> 'object' or coalesce(p_point->>'hex', '') !~ hexre) then raise exception 'bad point'; end if;
  if p_comp is not null and (jsonb_typeof(p_comp) <> 'array' or jsonb_array_length(p_comp) > 12
     or exists (select 1 from jsonb_array_elements(p_comp) e where jsonb_typeof(e) <> 'object' or coalesce(e->>'hex', '') !~ hexre)) then
    raise exception 'bad comp';
  end if;
  if p_cal is not null and (jsonb_typeof(p_cal->'gain') is distinct from 'array' or jsonb_array_length(p_cal->'gain') <> 3
     or exists (select 1 from jsonb_array_elements(p_cal->'gain') g where jsonb_typeof(g) <> 'number' or (g::text)::numeric not between 0.2 and 5)) then
    raise exception 'bad cal';
  end if;
  if (p_kind = 'point' and p_point is null) or (p_kind = 'comp' and p_comp is null) or (p_kind = 'cal' and p_cal is null) then raise exception 'missing value'; end if;

  v_from := jsonb_build_object('point', c->'colors'->0, 'comp', c->'comp', 'cal', c->'cal');

  if p_kind = 'revert' then
    if not (c ? 'orig') then raise exception 'nothing to revert'; end if;
    c := jsonb_set(c, '{colors,0}', c->'orig'->'point');
    if jsonb_typeof(c->'orig'->'comp') = 'array' then c := jsonb_set(c, '{comp}', c->'orig'->'comp'); else c := c - 'comp'; end if;
    c := (c - 'cal') || jsonb_build_object('calibrated', false, 'adj', false);
  else
    if not (c ? 'orig') then
      c := c || jsonb_build_object('orig', jsonb_build_object('point', c->'colors'->0, 'comp', c->'comp', 'cal', null, 'v', c->'v'));
    end if;
    if p_point is not null and p_kind in ('point','cal') then
      -- 자리(x·y·photo)를 새로 주지 않으면 예전 자리를 그대로 둔다. 역할은 언제나 대표색(main)
      v_point := (c->'colors'->0) || p_point || jsonb_build_object('role', 'main', 'hex', upper(p_point->>'hex'));
      c := jsonb_set(c, '{colors,0}', v_point);
    end if;
    if p_comp is not null and p_kind in ('comp','cal') then c := jsonb_set(c, '{comp}', p_comp); end if;
    if p_kind = 'cal' then
      c := c || jsonb_build_object('cal',
        jsonb_build_object('gain', p_cal->'gain', 'src', 'admin', 'at', now())
        || case when p_cal->>'kind' = 'frame-gray'
                then jsonb_strip_nulls(jsonb_build_object('kind', 'frame-gray', 'white', p_cal->'white', 'wY', p_cal->'wY', 'gray', p_cal->'gray'))
                else '{}'::jsonb end,
        'calibrated', true);
    end if;
    c := c || jsonb_build_object('adj', true);
  end if;

  v_to := jsonb_build_object('point', c->'colors'->0, 'comp', c->'comp', 'cal', c->'cal');
  v_edits := coalesce(case when jsonb_typeof(c->'edits') = 'array' then c->'edits' end, '[]'::jsonb)
    || jsonb_build_array(jsonb_build_object('at', now(), 'by', auth.uid(), 'kind', p_kind, 'from', v_from, 'to', v_to, 'method', p_method));
  if jsonb_array_length(v_edits) > 50 then
    select jsonb_agg(e order by n) into v_edits from jsonb_array_elements(v_edits) with ordinality as x(e, n) where n > jsonb_array_length(v_edits) - 50;
  end if;
  c := jsonb_set(c, '{edits}', v_edits);

  update public.records set colors = c where id = p_record;
  return c;
end $$;
revoke all on function public.admin_recolor(uuid, text, jsonb, jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.admin_recolor(uuid, text, jsonb, jsonb, jsonb, jsonb) to authenticated;

-- 안동 한옥의 색(andong) 미션을 연다. 표 구조는 바꾸지 않는다.
-- 먼저 20261209_admin_recolor_ulleung_frame.sql 이 적용되어 있어야 한다(4번이 그 함수를 고친다).
--  1) editions 에 andong 한 줄 (누구나 참여 · 상시 · 색 잣대 = 관찰 프레임)
--  2) record_report(신고): 쓸 수 있는 미션 camellia → camellia, andong
--  3) records_flags(올릴 때 자동 표시): 쓸 수 있는 미션에 andong 추가 + «area»(지역 밖) 범위를 안동은 전국으로
--     (지금 범위 위도 33.0–35.6 은 제주·남부 기준이라 안동(위도 36.5–36.8)이 모두 걸린다)
--  4) admin_recolor(검수 색 고치기): camellia, ulleung → camellia, ulleung, andong
-- 2)–4)는 지금 DB에 있는 함수 본문을 읽어 그 줄만 바꿔 다시 만든다. 기대한 줄이 없으면 멈춘다(아무것도 바뀌지 않는다).

insert into public.editions (slug, name, partner, status, period, question, intro, tool, tool_where, tool_name, reward, photo2_required, mission_need, categories, places, sort)
values (
  'andong', '안동 한옥의 색', '', 'public', '상시',
  '한옥은 어떤 색으로 지어졌을까요?',
  '기와, 나무, 흙벽, 창호지, 단청. 관찰 프레임을 대고 한옥의 색을 찍어, 그 색에 나만의 이름을 붙여 보세요. 우리가 찾은 색이 모여 안동 한옥의 색 지도가 됩니다.',
  '관찰 프레임', '', '관찰 프레임', '', false, 1,
  array['지붕·기와','나무(기둥·마루·문)','벽·담장','창호','단청·문양','돌(기단·주춧돌)','마당·나무·꽃','생활·공예','기타'],
  '[{"id":"sujoldang","name":"수졸당"},{"id":"dosan","name":"도산서원","lat":36.7276,"lng":128.8456}]'::jsonb,
  2)
on conflict (slug) do nothing;

do $mig$
declare d text;
begin
  -- 2) 신고
  d := pg_get_functiondef('public.record_report(uuid,text,text,integer)'::regprocedure);
  if position($q$v.edition = any (array['camellia'])$q$ in d) = 0 then raise exception 'record_report: 기대한 줄이 없음'; end if;
  execute replace(d, $q$v.edition = any (array['camellia'])$q$, $q$v.edition = any (array['camellia','andong'])$q$);

  -- 3) 자동 표시
  d := pg_get_functiondef('public.records_flags()'::regprocedure);
  if position($q$new.edition = any (array['camellia'])$q$ in d) = 0
     or position($q$not (new.lat between 33.0 and 35.6 and new.lng between 125.8 and 129.6)$q$ in d) = 0 then
    raise exception 'records_flags: 기대한 줄이 없음';
  end if;
  d := replace(d, $q$new.edition = any (array['camellia'])$q$, $q$new.edition = any (array['camellia','andong'])$q$);
  d := replace(d, $q$not (new.lat between 33.0 and 35.6 and new.lng between 125.8 and 129.6)$q$,
                  $q$not (case when new.edition = 'andong' then new.lat between 33.0 and 38.7 and new.lng between 124.5 and 131.9
                            else new.lat between 33.0 and 35.6 and new.lng between 125.8 and 129.6 end)$q$);
  execute d;

  -- 4) 검수 색 고치기
  d := pg_get_functiondef('public.admin_recolor(uuid,text,jsonb,jsonb,jsonb,jsonb)'::regprocedure);
  if position($q$array['camellia','ulleung']$q$ in d) = 0 then raise exception 'admin_recolor: 20261209 마이그레이션을 먼저 적용'; end if;
  execute replace(d, $q$array['camellia','ulleung']$q$, $q$array['camellia','ulleung','andong']$q$);
end
$mig$;

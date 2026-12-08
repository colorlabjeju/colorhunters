-- 안동 한옥의 색: 참여 장소를 한옥 11곳으로 바꾼다(이름표 지도용 값 포함). 표 구조는 바꾸지 않는다 — editions.places(jsonb) 값만.
--  필드: id, name, en(영어 이름), sub(부제), kind(h 고택·전통마을 / s 서원 / t 사찰 / p 정자), lat, lng, r(자동 선택 반경 m),
--        lo(이름표 자리, 핀에서 px: d=PC [dx,dy], m=모바일 [dx,dy])
--  지금 값(수졸당·도산서원 2곳)의 id(sujoldang, dosan)는 그대로 둔다. 안동 기록은 아직 0건.
update public.editions set places = $j$[
  {"id":"nongam","name":"농암종택","en":"Nongam Head House","sub":"농암 이현보 종택","kind":"h","lat":36.763763,"lng":128.885061,"r":300,"lo":{"d":[150,-75],"m":[-10,-70]}},
  {"id":"sujoldang","name":"수졸당","en":"Sujoldang","sub":"수졸당 및 재사","kind":"h","lat":36.730789,"lng":128.860564,"r":300,"lo":{"d":[-150,-40],"m":[-70,-58]}},
  {"id":"dosan","name":"도산서원","en":"Dosan Seowon","sub":"도산서당 · 전교당","kind":"s","lat":36.72722,"lng":128.84333,"r":400,"lo":{"d":[40,30],"m":[-80,-10]}},
  {"id":"bongjeongsa","name":"봉정사","en":"Bongjeongsa Temple","sub":"극락전 · 대웅전","kind":"t","lat":36.653333,"lng":128.662556,"r":400,"lo":{"d":[-160,-70],"m":[-36,-40]}},
  {"id":"gunja","name":"군자마을","en":"Gunja Village","sub":"탁청정 등 고건축","kind":"h","lat":36.67357,"lng":128.801725,"r":400,"lo":{"d":[200,45],"m":[40,8]}},
  {"id":"hakbong","name":"학봉종택","en":"Hakbong Head House","sub":"의성김씨 종택","kind":"h","lat":36.610349,"lng":128.669665,"r":300,"lo":{"d":[-170,10],"m":[-30,22]}},
  {"id":"imcheonggak","name":"임청각","en":"Imcheonggak","sub":"고성 이씨 고택","kind":"h","lat":36.565863,"lng":128.744708,"r":250,"lo":{"d":[200,20],"m":[40,4]}},
  {"id":"hahoe","name":"하회마을","en":"Hahoe Village","sub":"양진당 · 충효당","kind":"h","lat":36.53917,"lng":128.51667,"r":900,"lo":{"d":[-150,0],"m":[6,80]}},
  {"id":"byeongsan","name":"병산서원","en":"Byeongsan Seowon","sub":"만대루 · 입교당","kind":"s","lat":36.540472,"lng":128.546028,"r":300,"lo":{"d":[-80,110],"m":[30,40]}},
  {"id":"jirye","name":"지례예술촌","en":"Jirye Artists'' Colony","sub":"전통 고택 건축군","kind":"h","lat":36.510003,"lng":128.950843,"r":300,"lo":{"d":[120,40],"m":[-20,40]}},
  {"id":"manhyujeong","name":"만휴정","en":"Manhyujeong Pavilion","sub":"계곡과 정자","kind":"p","lat":36.41042,"lng":128.909833,"r":250,"lo":{"d":[90,50],"m":[-30,30]}}
]$j$::jsonb
where slug = 'andong';

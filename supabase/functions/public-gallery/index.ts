import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

// 모인 기록 — 보는 사람에 따라 두 단계로 내보낸다.
//  · 바깥(누구나): 인정 + 공개 동의 + 운영진이 «공개 선정»한 기록만.
//  · 수집단 안(아이디로 로그인한 같은 미션 주민·운영진): 올리는 즉시 모두(확인 중·보완 요청·인정, 반려 제외).
//    공개 동의를 끈 기록은 수집단 안에서도 내보내지 않는다. 확인 전 기록은 작은 미리보기 사진만.
// 어느 쪽이든 필요한 칸만 내보내고, 원본 좌표·EXIF·작성자 정보는 내보내지 않는다.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
};
// 채취지가 드러나면 안 되는 분류: 동네 이름만 (수집단 안에서도 똑같이)
const HIDE_COORDS = new Set(["나물·약초", "식물·꽃·열매", "기억 카드"]);
// 올리면 바로 공개하는 미션(화면의 ED.*.openPublish와 짝): 운영진 확인 없이, 공개 동의한 기록 중 반려와 «숨김»을 뺀 모두를 누구에게나 내보낸다.
// 기록 목록(갤러리)·색 지도·최근 기록·요약이 모두 같은 범위. 다른 미션의 규칙은 바뀌지 않는다(인정 + 공개 선정).
//  · 숨김 = 운영진이 review_reasons에 «숨김»을 넣은 기록. 올린 사람이 고쳐 다시 내 상태가 바뀌어도 사유가 남아 있는 동안은 계속 빠진다.
//  · 올린 사람이 스스로 내리는 것은 공개 동의(share)를 끄는 것.
const OPEN_EDITIONS = new Set(["camellia", "andong"]);
// 요약 모드(?summary=1)에서만 쓴다 — 랜딩 지도의 핀(건수·색 고리)용.
// 여기 든 미션은 요약을 «인정 + 공개 동의»로 센다(운영진 «공개 선정» 여부와 상관없이). 시험 기록(이름이 zztest로 시작 · 사유 «시험 기록»)은 뺀다.
// 요약이 내보내는 것은 건수·마지막 날짜·색(hex)과, 여기 든 미션만 장소·분류가 «몇 가지»인지(places·categories 숫자)뿐이라 사진·이름·이야기·자리(장소 이름·좌표)는 나가지 않는다.
// 기록 목록(갤러리)·색 지도·최근 기록의 공개 범위는 이 Set과 상관없이 그대로다(울릉은 주민 전용).
const SUMMARY_MEMBER_EDITIONS = new Set(["ulleung"]);
const TEST_REASON = "시험 기록";
// 어디서든 기록하는 미션: 숫자 줄의 «장소»를 참여 장소 밖 기록까지 반경 500m 단위로 센다
const ANYWHERE_EDITIONS = new Set(["camellia", "andong"]);
const PLACE_M = 500;
const distM = (la1: number, ln1: number, la2: number, ln2: number) => {
  const R = 6371000, rad = Math.PI / 180, dLa = (la2 - la1) * rad, dLn = (ln2 - ln1) * rad;
  const a = Math.sin(dLa / 2) ** 2 + Math.cos(la1 * rad) * Math.cos(la2 * rad) * Math.sin(dLn / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
};
const HIDE_REASON = "숨김";
const openScope = (q: any) => q.eq("share", true).in("status", ["approved", "pending", "held"]).not("review_reasons", "cs", `{${HIDE_REASON}}`);

// 색·짚은 곳은 올린 사람이 보낸 값이라, 모양이 맞는 것만 골라 내보낸다
const HEX = /^#[0-9A-Fa-f]{6}$/;
const ROLES = new Set(["main", "accent", "sub"]);
const unit = (v: unknown) => (typeof v === "number" && v >= 0 && v <= 1 ? v : null);
const xy = (o: any) => (o && unit(o.x) != null && unit(o.y) != null ? { x: o.x, y: o.y } : null);
// 사진 맞추기: ② 사진을 보여 줄 틀 {ratio, x, y, w, h} (원본 대비 0~1). 모양이 맞을 때만 내보낸다
function cropOf(c: any) {
  if (!c || (c.ratio !== "4:3" && c.ratio !== "3:4")) return null;
  const v = [c.x, c.y, c.w, c.h];
  if (!v.every((n) => typeof n === "number" && n >= 0 && n <= 1.001) || c.w <= 0 || c.h <= 0) return null;
  return { ratio: c.ratio, x: c.x, y: c.y, w: c.w, h: c.h };
}
// 사진 정리: 사진 열쇠 p1(도구와 함께)·p2(도구 없이)·x1~x4(더 올린 사진). photo_order에 적힌 순서 먼저, 적히지 않은 사진은 기본 순서(p2 → p1 → x…)로 뒤에.
// 숨긴 사진(photo_hidden)은 바깥·수집단 응답에서 뺀다. 값이 비어 있는 예전 기록은 지금과 같은 순서 그대로다.
const PKEY = /^(p[12]|x[1-4])$/;
function orderKeys<T extends { key: string }>(list: T[], order: any, hidden: any): T[] {
  const ord: string[] = Array.isArray(order) ? order.filter((k: any) => typeof k === "string" && PKEY.test(k)) : [];
  const hid = new Set<string>(Array.isArray(hidden) ? hidden.filter((k: any) => typeof k === "string") : []);
  const at = (k: string) => { const i = ord.indexOf(k); return i < 0 ? 1000 : i; };
  return list.map((x, i) => ({ x, i })).filter((o) => !hid.has(o.x.key))
    .sort((a, b) => (at(a.x.key) - at(b.x.key)) || (a.i - b.i)).map((o) => o.x);
}
// 더 올린 사진(최대 4장): 올린 사람 폴더의 «기록id-x번호» 파일만 — 기록에 남의 경로가 적혀 있어도 서명하지 않는다
function extrasOf(r: Record<string, any>) {
  return (Array.isArray(r.extra_photos) ? r.extra_photos : [])
    .filter((e: any) => e && typeof e.path === "string" && new RegExp(`^${r.author}/${r.id}-x[1-4]\\.jpg$`).test(e.path)
      && (e.preview == null || (typeof e.preview === "string" && new RegExp(`^${r.author}/${r.id}-x[1-4]s\\.jpg$`).test(e.preview))))
    .slice(0, 4) as { path: string; preview?: string }[];
}
const xKey = (path: string) => "x" + path.slice(-5, -4);   // «…-x3.jpg» → x3
const labOf = (l: any) => (Array.isArray(l) && l.length === 3 && l.every((n: any) => typeof n === "number" && isFinite(n)) ? l : null);
function colorsOf(c: any) {
  const list = Array.isArray(c?.colors) ? c.colors.filter((x: any) => HEX.test(x?.hex ?? "")).slice(0, 3) : [];
  if (!list.length) return null;
  const at = xy(c.roi);
  // 방법 v3(두 점 짚기): 화면이 «내가 본 색 + 사진 속 색 2 + 강조색» 띠를 만들 수 있게 v, 사진 속 색(comp), Lab을 함께 내보낸다
  const v3 = Number(c.v) >= 3;
  return {
    calibrated: c.calibrated === true,
    // role: main(내가 본 색) · accent(포인트 색·강조색) · sub(함께 보인 색). 없거나 모르는 값이면 순서로 정한다
    colors: list.map((x: any, i: number) => ({ hex: x.hex.toUpperCase(), share: unit(x.share), role: ROLES.has(x.role) ? x.role : (i ? "sub" : "main"), ...(v3 ? { lab: labOf(x.lab) } : {}) })),
    roi: at ? { ...at, photo: c.roi.photo === 2 ? 2 : 1, r: unit(c.roi.r) ?? 0.24 } : null,
    ...(v3 ? { v: 3, comp: (Array.isArray(c.comp) ? c.comp : []).filter((x: any) => HEX.test(x?.hex ?? "")).slice(0, 5).map((x: any) => ({ hex: x.hex.toUpperCase(), lab: labOf(x.lab), share: unit(x.share) })) } : {}),
    // 운영진이 색을 고친 기록: 상세의 «색 보정됨» 표시와 원래 색(hex만). 고친 내역(edits)·보정 값(cal)은 내보내지 않는다
    ...(c.adj === true ? { adj: true, orig: { point: HEX.test(c.orig?.point?.hex ?? "") ? { hex: String(c.orig.point.hex).toUpperCase() } : null,
      comp: (Array.isArray(c.orig?.comp) ? c.orig.comp : []).filter((x: any) => HEX.test(x?.hex ?? "")).slice(0, 5).map((x: any) => ({ hex: x.hex.toUpperCase() })) } } : {}),
  };
}

// 찍은 때 이름표 — 해 높이(NOAA 근사식). 화면(index.html)의 sunPos·sunLabel과 같은 계산
const SUN_CENTER: Record<string, [number, number]> = { ulleung: [37.505, 130.865] };
function sunLabel(iso: string, lat: number, lng: number): string {
  const t = new Date(iso);
  if (isNaN(t.getTime())) return "";
  const rad = Math.PI / 180, y = t.getUTCFullYear(), leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const doy = Math.floor((Date.UTC(y, t.getUTCMonth(), t.getUTCDate()) - Date.UTC(y, 0, 0)) / 864e5);
  const hr = t.getUTCHours() + t.getUTCMinutes() / 60 + t.getUTCSeconds() / 3600;
  const g = (2 * Math.PI / (leap ? 366 : 365)) * (doy - 1 + (hr - 12) / 24);
  const eq = 229.18 * (0.000075 + 0.001868 * Math.cos(g) - 0.032077 * Math.sin(g) - 0.014615 * Math.cos(2 * g) - 0.040849 * Math.sin(2 * g));
  const dec = 0.006918 - 0.399912 * Math.cos(g) + 0.070257 * Math.sin(g) - 0.006758 * Math.cos(2 * g) + 0.000907 * Math.sin(2 * g) - 0.002697 * Math.cos(3 * g) + 0.00148 * Math.sin(3 * g);
  let tst = (hr * 60 + eq + 4 * lng) % 1440;
  if (tst < 0) tst += 1440;
  const cz = Math.sin(lat * rad) * Math.sin(dec) + Math.cos(lat * rad) * Math.cos(dec) * Math.cos((tst / 4 - 180) * rad);
  const e = 90 - Math.acos(Math.max(-1, Math.min(1, cz))) / rad, m = tst - 720;
  if (e < -6) return "밤";
  if (Math.abs(m) <= 60 && e > 0) return "한낮";
  if (m < 0) return e < 0 ? "새벽" : e < 15 ? "아침" : "오전";
  return e >= 15 ? "오후" : "해 질 녘";
}
// 새 기록은 저장된 이름표(light). 예전 기록(taken_src 없음)은 사진에 찍은 시각이 있었을 때만 계산해 보여 준다
function todOf(r: Record<string, any>, edition: string): string {
  if (r.is_memory) return "";
  if (r.taken_src) return r.taken_src === "unknown" ? "" : (r.light || "");
  const c = SUN_CENTER[edition];
  if (!c || !r.taken_at || !(r.d1 || r.d2)) return r.light || "";
  return sunLabel(r.taken_at, r.lat ?? c[0], r.lng ?? c[1]) || r.light || "";
}

function json(body: unknown, status = 200, extra: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json; charset=utf-8", ...extra },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "GET") return json({ error: "method not allowed" }, 405);
  const url = new URL(req.url);
  const edition = url.searchParams.get("edition") ?? "";
  const SLUG = /^[a-z][a-z0-9]{1,23}$/;

  // 요약 모드(?summary=1): 랜딩 지도용. 기록 대신 미션마다 {edition, total, last_at, colors, colors_at}만 내보낸다.
  //  · 공개 범위는 바깥(누구나)과 똑같다: 인정 + 공개 동의 + 운영진 «공개 선정». 로그인 여부와 상관없이 늘 이 범위(수집단 모드와 섞지 않는다).
  //    예외: SUMMARY_MEMBER_EDITIONS에 든 미션은 «인정 + 공개 동의»(공개 선정 상관없음, 시험 기록 제외). 이 예외는 요약 모드뿐이다.
  //  · colors: 최근 순 24건의 «내가 본 색»(colors.colors[0].hex). colors_at은 그 기록이 올라온 때(여러 미션의 색을 최근 순으로 합칠 때 쓴다).
  //  · ?edition=<slug> 이면 객체 하나, ?editions=a,b,c 이면 배열. 10분 캐시.
  if (url.searchParams.get("summary") === "1") {
    const many = url.searchParams.get("editions");
    const slugs = (many != null ? many.split(",") : [edition]).map((x) => x.trim()).filter(Boolean);
    if (!slugs.length || slugs.length > 8 || !slugs.every((x) => SLUG.test(x))) return json({ error: "bad edition" }, 400);
    const sbs = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
    const member = (q: any) => q.eq("share", true).eq("status", "approved")
      .or("color_name.is.null,color_name.not.ilike.zztest*").or("local_name.is.null,local_name.not.ilike.zztest*")
      .or(`review_reasons.is.null,review_reasons.not.cs.{"${TEST_REASON}"}`);
    const pub = (q: any, slug: string) => OPEN_EDITIONS.has(slug) ? openScope(q.eq("edition", slug))
      : SUMMARY_MEMBER_EDITIONS.has(slug) ? member(q.eq("edition", slug))
      : q.eq("edition", slug).eq("share", true).eq("status", "approved").eq("public_pick", true);
    const one = async (slug: string) => {
      const { count, error: e1 } = await pub(sbs.from("records").select("id", { count: "exact", head: true }), slug);
      const { data, error: e2 } = await pub(sbs.from("records").select("created_at,colors"), slug).order("created_at", { ascending: false }).order("id").limit(24);
      if (e1 || e2) throw new Error("load failed");
      const rows = data ?? [], colors: string[] = [], colors_at: string[] = [];
      rows.forEach((r: any) => { const hex = r.colors?.colors?.[0]?.hex; if (HEX.test(hex ?? "")) { colors.push(String(hex).toUpperCase()); colors_at.push(r.created_at); } });
      const base = { edition: slug, total: count ?? 0, last_at: rows[0]?.created_at ?? null, colors, colors_at };
      if (!SUMMARY_MEMBER_EDITIONS.has(slug)) return base;
      // 소개 페이지의 숫자 줄용: 장소와 분류가 몇 가지인지만 센다(이름은 내보내지 않는다). 예전 분류 «나물·약초»는 화면(catOf)과 같이 «식물·꽃·열매»로 친다
      const { data: kinds, error: e3 } = await pub(sbs.from("records").select("area,category"), slug).limit(5000);
      if (e3) throw new Error("load failed");
      const areas = new Set<string>(), cats = new Set<string>();
      (kinds ?? []).forEach((r: any) => { const a = String(r.area ?? "").trim(), c = r.category === "나물·약초" ? "식물·꽃·열매" : r.category; if (a) areas.add(a); if (c) cats.add(c); });
      return { ...base, places: areas.size, categories: cats.size };
    };
    try {
      const out = await Promise.all(slugs.map(one));
      return json(many != null ? out : out[0], 200, { "Cache-Control": "public, max-age=600" });
    } catch (_e) {
      return json({ error: "load failed" }, 500);
    }
  }

  // 색 지도 모드(?map=1&edition=<slug>)와 최근 기록(?recent=N&edition=<slug>): 소개 페이지의 «색 지도»·«최근 기록»용.
  //  · 보이는 범위: 보통은 바깥(누구나)과 같다(인정 + 공개 동의 + 운영진 «공개 선정»).
  //    OPEN_EDITIONS에 든 미션만 «올린 기록 모두»: 공개 동의한 기록 중 반려를 뺀 것(인정 + 확인 중 + 보완 요청). 로그인 여부와 상관없이 같다.
  //    어느 미션이 여기에 드는지는 주소가 아니라 이 목록으로만 정한다(화면 ED.*.showPending과 짝).
  //  · 상태는 approved / pending 두 가지로만 내보낸다(보완 요청도 바깥에는 pending). open = 기록 목록(갤러리)에서 열 수 있는 기록(OPEN_EDITIONS 미션은 모두, 그 밖에는 인정 + 공개 선정).
  //  · 2분 캐시.
  const mapMode = url.searchParams.get("map") === "1", recentN = url.searchParams.get("recent");
  if (mapMode || recentN != null) {
    if (!SLUG.test(edition)) return json({ error: "bad edition" }, 400);
    const sbm = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
    const all = OPEN_EDITIONS.has(edition);
    const scope = (q: any) => all ? openScope(q.eq("edition", edition)) : q.eq("edition", edition).eq("share", true).eq("status", "approved").eq("public_pick", true);
    const { data: ed, error: eErr } = await sbm.from("editions").select("places").eq("slug", edition).maybeSingle();
    if (eErr) return json({ error: "load failed" }, 500);
    const edPlaces: any[] = (Array.isArray(ed?.places) ? ed!.places : []).filter((p: any) => p?.id && p?.name);
    const hexOf = (r: any) => { const a = r.colors?.colors?.[0]?.hex, b = r.chip_hex; return HEX.test(a ?? "") ? String(a).toUpperCase() : HEX.test(b ?? "") ? String(b).toUpperCase() : null; };
    const stOf = (r: any) => ({ status: r.status === "approved" ? "approved" : "pending", open: all || (r.status === "approved" && r.public_pick === true) });
    const head = { "Cache-Control": "public, max-age=120" };

    // 최근 기록: 최신 N건(1~12) {id, photo(작은 미리보기 서명 주소), name, category, area, place_name, hex, comp, at(올린 때), status, open}
    if (!mapMode) {
      const n = /^\d{1,2}$/.test(recentN ?? "") ? Math.min(12, Math.max(1, parseInt(recentN!, 10))) : 4;
      const { data, error } = await scope(sbm.from("records")
        .select("id,author,status,public_pick,category,local_name,color_name,area,place_id,colors,chip_hex,created_at,photo1_path,photo2_path,photo1_preview,photo2_preview,extra_photos,photo_order,photo_hidden"))
        .order("created_at", { ascending: false }).order("id").limit(n);
      if (error) return json({ error: "load failed" }, 500);
      const rows = data ?? [];
      // 사진: 작은 미리보기를 먼저(장면 → 키링). 미리보기가 없는 예전 기록만 원래 사진으로 대신한다
      // 표지 = 보여 줄 순서에서 숨기지 않은 첫 사진. 순서를 정하지 않은 기록은 지금처럼 장면(②) → 도구와 함께(①)
      const thumb = (r: any) => {
        if (!Array.isArray(r.photo_order) && !(Array.isArray(r.photo_hidden) && r.photo_hidden.length))
          return r.photo2_preview || r.photo1_preview || r.photo2_path || r.photo1_path || null;
        const list = [{ key: "p2", path: r.photo2_preview || r.photo2_path }, { key: "p1", path: r.photo1_preview || r.photo1_path }]
          .concat(extrasOf(r).map((e) => ({ key: xKey(e.path), path: e.preview || e.path }))).filter((x) => x.path);
        return orderKeys(list, r.photo_order, r.photo_hidden)[0]?.path ?? null;
      };
      const paths = [...new Set(rows.map(thumb).filter(Boolean))] as string[];
      const signed: Record<string, string> = {};
      if (paths.length) {
        const { data: sg } = await sbm.storage.from("record-photos").createSignedUrls(paths, 60 * 60 * 6);
        (sg ?? []).forEach((x) => { if (x.path && x.signedUrl) signed[x.path] = x.signedUrl; });
      }
      const pname: Record<string, string> = {};
      edPlaces.forEach((p) => { pname[p.id] = p.name; });
      const records = rows.map((r: any) => ({
        id: r.id, photo: signed[thumb(r) ?? ""] ?? null, name: r.local_name || r.color_name, category: r.category,
        area: r.area, place_name: pname[r.place_id] ?? "", hex: hexOf(r),
        comp: (Array.isArray(r.colors?.comp) ? r.colors.comp : []).map((x: any) => x?.hex).filter((x: any) => HEX.test(x ?? "")).slice(0, 5).map((x: string) => x.toUpperCase()),
        at: r.created_at, ...stOf(r),
      }));
      return json({ edition, records }, 200, head);
    }

    // 색 지도: points {id, lat, lng, hex, at, place_id, cat, status, open(, area)} — lat·lng는 소수점 셋째 자리(약 100m)로 깎은 값만. 원래 좌표는 내보내지 않는다.
    //   색이 없는 기록과 채취지를 숨기는 분류(HIDE_COORDS)는 points에서 뺀다(장소 건수에는 넣는다).
    //   위치가 없는 기록은 참여 장소(place_id)가 있을 때만 lat·lng를 null로 내보낸다 — 화면이 그 장소 둘레에 놓는다. 둘 다 없으면 뺀다.
    //   hex = 기준 색 colors.colors[0](방법 v3의 «내가 본 색»), 없으면 예전 기록의 chip_hex. at = 찍은 때(taken_at), 없으면 올린 때.
    //   area는 참여 장소가 아닌 곳(place_id 없음)에서 올린 기록에만 — 올린 사람이 적은 곳 이름.
    // places: 미션의 참여 장소마다 {id, name, lat, lng, count, colors(최근 6색), last_at}. 좌표는 editions.places의 값, 없으면 null. 최근 순 3000건까지.
    const rows: any[] = [];
    for (let from = 0; from < 3000; from += 1000) {
      const { data, error } = await scope(sbm.from("records")
        .select("id,status,public_pick,lat,lng,colors,chip_hex,taken_at,created_at,place_id,category,area"))
        .order("created_at", { ascending: false }).order("id").range(from, from + 999);
      if (error) return json({ error: "load failed" }, 500);
      rows.push(...(data ?? []));
      if ((data ?? []).length < 1000) break;
    }
    const num = (v: unknown) => typeof v === "number" && isFinite(v);
    const r3 = (v: number) => Math.round(v * 1000) / 1000;
    const points: any[] = [];
    const agg: Record<string, { count: number; colors: { hex: string; t: number }[]; last: string | null }> = {};
    rows.forEach((r) => {
      const hex = hexOf(r), at = r.taken_at || r.created_at, t = Date.parse(at) || 0;
      if (r.place_id) {
        const a = (agg[r.place_id] ??= { count: 0, colors: [], last: null });
        a.count++;
        if (hex) a.colors.push({ hex, t });
        if (!a.last || t > (Date.parse(a.last) || 0)) a.last = at;
      }
      const has = num(r.lat) && num(r.lng);
      if (!hex || HIDE_COORDS.has(r.category) || (!has && !r.place_id)) return;
      points.push({ id: r.id, lat: has ? r3(r.lat) : null, lng: has ? r3(r.lng) : null, hex, at, place_id: r.place_id || "", cat: r.category, ...stOf(r),
        ...(!r.place_id && r.area ? { area: String(r.area).slice(0, 40) } : {}) });
    });
    const places = edPlaces.map((p: any) => {
      const a = agg[p.id];
      return { id: p.id, name: p.name, lat: num(p.lat) && num(p.lng) ? p.lat : null, lng: num(p.lat) && num(p.lng) ? p.lng : null,
        count: a?.count ?? 0, colors: (a?.colors ?? []).sort((x, y) => y.t - x.t).slice(0, 6).map((c) => c.hex), last_at: a?.last ?? null };
    });
    return json({ edition, points, places }, 200, head);
  }

  if (!SLUG.test(edition)) return json({ error: "bad edition" }, 400);
  // 나눠 받기: limit(1~100)·offset. limit이 없으면 예전 화면처럼 한 번에 300건까지. category로 분류 하나만 고를 수 있다
  const int = (k: string) => { const v = url.searchParams.get(k); return v != null && /^\d{1,6}$/.test(v) ? parseInt(v, 10) : null; };
  const limit = int("limit") != null ? Math.min(100, Math.max(1, int("limit")!)) : 300;
  const offset = int("offset") ?? 0;
  const category = (url.searchParams.get("category") ?? "").slice(0, 40);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  // 수집단원인지: 아이디로 로그인(익명 아님)했고 이 미션의 역할이 있거나 전체 관리자
  let group = false;
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (token && token !== Deno.env.get("SUPABASE_ANON_KEY")) {
    const { data: u } = await sb.auth.getUser(token);
    const user = u?.user;
    if (user && !user.is_anonymous) {
      const { data: roles } = await sb.from("user_roles").select("role,edition").eq("user_id", user.id);
      group = (roles ?? []).some((r) => r.edition === edition || (r.edition == null && (r.role === "admin" || r.role === "superadmin")));
    }
  }

  // 보여 줄 수 있는 기록의 조건 (건수 세기와 목록에 똑같이 쓴다)
  // 올리면 바로 공개하는 미션(OPEN_EDITIONS)은 바깥에도 반려를 뺀 모두
  const open = OPEN_EDITIONS.has(edition);
  const scoped = (q: any) => {
    if (open && !group) return openScope(q.eq("edition", edition));   // 숨김 제외. 운영진(group)에게는 숨긴 기록도 보인다
    q = q.eq("edition", edition).eq("share", true);
    return group ? q.in("status", ["pending", "held", "approved"]) : q.eq("status", "approved").eq("public_pick", true);
  };
  // 전체 건수와 분류별 건수 — 분류 칩에 쓴다 (사진 서명 없이 분류 칸만 읽는다)
  const { data: cats, error: cErr } = await scoped(sb.from("records").select("category,author,place_id,status,lat,lng,cs:colors->colors")).limit(5000);
  if (cErr) return json({ error: "load failed" }, 500);
  const counts: Record<string, number> = {};
  (cats ?? []).forEach((c: any) => { counts[c.category] = (counts[c.category] ?? 0) + 1; });
  const total = (cats ?? []).length;
  // 소개 페이지의 숫자 줄 — 위와 같은 범위(보는 사람에게 보이는 기록)에서만 센다. 사람·장소는 «몇»인지만 내보낸다.
  //  · colors: 기록에 남은 색의 수(기록마다 내가 본 색 + 강조색 등, 최대 3) · places: 기록이 있는 참여 장소 수 · verified: 인정된 기록 수
  //  · 어디서든 기록하는 미션(ANYWHERE_EDITIONS)의 places: 참여 장소가 아닌 곳의 기록도 센다 — 위치가 있는 기록을 반경 500m 단위로 묶어 한 곳으로.
  //    참여 장소에서 500m 안이면 그 장소로 치고, 아니면 먼저 나온 기록을 중심으로 500m 안의 기록을 한 곳으로 묶는다. 위치도 참여 장소도 없는 기록은 세지 않는다. 좌표는 내보내지 않는다.
  //  · hunters: 공개 미션은 참여(별칭)한 사람 수, 참여 목록이 없는 미션은 보이는 기록을 올린 사람 수
  const place_counts: Record<string, number> = {};
  const anywhere = ANYWHERE_EDITIONS.has(edition);
  const isNum = (v: unknown) => typeof v === "number" && isFinite(v);
  let spots: { id: string; lat: number; lng: number }[] = [];
  if (anywhere) {
    const { data: edp } = await sb.from("editions").select("places").eq("slug", edition).maybeSingle();
    spots = (Array.isArray(edp?.places) ? edp!.places : []).filter((p: any) => p?.id && isNum(p.lat) && isNum(p.lng));
  }
  const nearHit = new Set<string>();
  const others: [number, number][] = [];   // 참여 장소 밖 기록 묶음의 중심(먼저 나온 기록의 좌표)
  const who = new Set<string>();
  let nColors = 0, verified = 0;
  (cats ?? []).forEach((c: any) => {
    if (c.place_id) place_counts[c.place_id] = (place_counts[c.place_id] ?? 0) + 1;
    else if (anywhere && isNum(c.lat) && isNum(c.lng)) {
      const near = spots.find((p) => distM(p.lat, p.lng, c.lat, c.lng) <= PLACE_M);
      if (near) nearHit.add(near.id);   // 장소별 건수(place_counts)는 바꾸지 않는다 — 숫자 줄의 «장소»에만 쓴다
      else if (!others.some((o) => distM(o[0], o[1], c.lat, c.lng) <= PLACE_M)) others.push([c.lat, c.lng]);
    }
    if (c.author) who.add(c.author);
    if (c.status === "approved") verified++;
    if (Array.isArray(c.cs)) nColors += c.cs.filter((x: any) => HEX.test(x?.hex ?? "")).slice(0, 3).length;
  });
  const { count: joined } = await sb.from("participations").select("user_id", { count: "exact", head: true }).eq("edition", edition);
  const stats = { records: total, colors: nColors, hunters: joined || who.size, places: new Set([...Object.keys(place_counts), ...nearHit]).size + others.length, verified };

  let q = scoped(sb
    .from("records")
    .select("id,author,status,category,subcat,local_name,color_name,usage,story,keyring,tool_note,area,is_memory,photo1_path,photo2_path,photo1_preview,photo2_preview,extra_photos,photo_order,photo_hidden,created_at,lat,lng,colors,target_xy,photo2_crop,light,taken_at,taken_src,time_note,d1:exif1->>DateTimeOriginal,d2:exif2->>DateTimeOriginal"));
  if (category) q = q.eq("category", category);
  const { data, error } = await q.order("created_at", { ascending: false }).order("id").range(offset, offset + limit - 1);
  if (error) return json({ error: "load failed" }, 500);
  const rows = data ?? [];

  // 사진: 키링 없이 찍은 장면 사진을 우선, 없으면 키링 사진. 확인 전(인정 아님) 기록은 작은 미리보기를 쓴다.
  // 미리보기를 만들기 전에 올라온 예전 기록은 미리보기가 없으므로 원래 사진으로 대신한다.
  const pathOf = (r: Record<string, any>, n: 1 | 2) =>
    ((r.status === "approved" || open) ? r[`photo${n}_path`] : r[`photo${n}_preview`] || r[`photo${n}_path`]) || null;
  // 넘겨 볼 사진 두 장: ② 키링 없이(장면) 먼저, 그다음 ① 키링과 함께
  // ② 사진에 맞춘 틀이 있으면 함께 내보낸다. 미리보기 파일은 이미 맞춘 부분만 담겨 있으므로 cropped로 알린다
  // 사진마다 열쇠(key)를 붙이고, «사진 정리»의 순서대로 놓고 숨긴 사진은 뺀다
  const photosOf = (r: Record<string, any>) =>
    orderKeys(([[2, "scene"], [1, "keyring"]] as const)
      .map(([n, kind]) => {
        const path = pathOf(r, n), crop = n === 2 ? cropOf(r.photo2_crop) : null;
        return { key: `p${n}`, kind, path, ...(crop ? { crop, cropped: path !== r.photo2_path } : {}) };
      })
      .concat(extrasOf(r).map((e) => ({ key: xKey(e.path), kind: "extra", path: (r.status === "approved" || open) ? e.path : (e.preview || e.path) })) as any)
      .filter((x) => x.path) as { key: string; kind: string; path: string; crop?: any; cropped?: boolean }[], r.photo_order, r.photo_hidden);
  const paths = [...new Set(rows.flatMap((r: any) => photosOf(r).map((x) => x.path)))] as string[];
  const signed: Record<string, string> = {};
  if (paths.length) {
    const { data: s } = await sb.storage.from("record-photos").createSignedUrls(paths, 60 * 60 * 6);
    (s ?? []).forEach((x) => { if (x.path && x.signedUrl) signed[x.path] = x.signedUrl; });
  }
  // 기여자 별칭: 공개 에디션 참여 별칭 우선, 없으면 초대 별칭
  const authors = [...new Set(rows.map((r: any) => r.author))];
  const nick: Record<string, string> = {};
  if (authors.length) {
    const { data: inv } = await sb.from("invites").select("user_id,nickname").in("user_id", authors);
    (inv ?? []).forEach((i) => { if (i.user_id) nick[i.user_id] = i.nickname; });
    const { data: par } = await sb.from("participations").select("user_id,nickname").eq("edition", edition).in("user_id", authors);
    (par ?? []).forEach((p) => { if (p.user_id) nick[p.user_id] = p.nickname; });
  }

  const out = rows.map((r: Record<string, any>) => {
    const hide = HIDE_COORDS.has(r.category) || r.lat == null;
    const ph = photosOf(r).map((x) => ({ key: x.key, kind: x.kind, url: signed[x.path] ?? null, ...(x.crop ? { crop: x.crop, cropped: x.cropped } : {}) })).filter((x) => x.url);
    // 정사각 카드 기준점: 맞춘 틀이 있으면 틀의 가운데(이미 맞춘 미리보기면 그냥 가운데), 없으면 짚은 곳
    const first: any = ph[0];
    // 순서를 정한 기록: 짚은 곳은 그 사진이 표지일 때만 기준점으로 쓴다(다른 사진이 표지면 가운데)
    const ordered = Array.isArray(r.photo_order);
    const tKey = r.photo1_path ? "p1" : "p2", roiKey = r.colors?.roi ? `p${r.colors.roi.photo === 2 ? 2 : 1}` : null;
    const spot = !ordered ? (xy(r.target_xy) ?? xy(r.colors?.roi))
      : ((first?.key === tKey ? xy(r.target_xy) : null) ?? (first?.key === roiKey ? xy(r.colors?.roi) : null));
    const focus = first?.crop
      ? (first.cropped ? null : { x: first.crop.x + first.crop.w / 2, y: first.crop.y + first.crop.h / 2 })
      : spot;
    return {
      id: r.id,
      ...(group ? { status: r.status } : {}),
      // 바로 공개하는 미션: 운영진이 인정한 기록에만 «인정» 표시를 붙일 수 있게
      ...(open ? { verified: r.status === "approved" } : {}),
      category: r.category,
      // 세부 분류: 식물·꽃·열매의 «나물·약초», 바다의 «갯바위·해조류» (예전 분류 값 «나물·약초»도 같은 뜻)
      sub: r.subcat || (r.category === "나물·약초" ? "나물·약초" : ""),
      name: r.local_name || r.color_name,
      usage: r.usage,
      story: r.story,
      keyring: r.keyring,
      // «기타» 색 잣대일 때만 주민이 적은 도구 이름
      ...(r.keyring === "기타" && r.tool_note ? { tool_note: String(r.tool_note).slice(0, 30) } : {}),
      area: r.area,
      is_memory: r.is_memory,
      photo: ph[0]?.url ?? null,
      photos: ph,
      // 작성자가 «사진 정리»로 순서를 정한 기록 — 화면이 이 순서를 그대로 쓴다
      ...(ordered ? { ordered: true } : {}),
      // 뽑은 색(보정 전 표시 포함)과, 정사각 카드로 자를 때 기준이 되는 곳
      colors: colorsOf(r.colors),
      focus,
      // 찍은 때: 이름표와 «그때를 내 말로»만 (정확한 시각은 내보내지 않는다)
      tod: todOf(r, edition),
      time_note: r.time_note || "",
      by: nick[r.author] ?? "",
      at: r.created_at,
      // 좌표: 민감 분류는 없음, 나머지는 약 100m 단위로 뭉갬
      lat: hide ? null : Math.round(r.lat * 1000) / 1000,
      lng: hide ? null : Math.round(r.lng * 1000) / 1000,
    };
  });
  return json({ edition, scope: group ? "group" : "public", count: out.length, total, counts, stats, place_counts, offset, limit, records: out }, 200, {
    "Cache-Control": group ? "private, no-store" : "public, max-age=120",
  });
});

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

// 방문자 신고 — 바로 공개하는 미션(동백)의 기록 상세에서 누구나 부른다.
//  · POST {record_id, reason: face|offtopic|inappropriate|other, device_id, photo?(몇 번째 사진)}
//  · 기록을 숨기지 않는다. DB 함수 record_report가 신고를 남기고 기록에 flag «report:<사유>»를 붙인다(같은 기기 하루 5건, 한 기록에 한 번).
//  · 그 기록에 그 사유가 처음 붙었을 때만 슬랙으로 바로 알린다. 웹훅 주소는 비밀값 SLACK_WEBHOOK_URL(코드에 적지 않는다).
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const SITE = "https://colorhunters.app";
const MISSION: Record<string, string> = { camellia: "제주 동백의 색" };
const REASON: Record<string, string> = { face: "사람 얼굴 Face", offtopic: "동백과 관계없음 Off-topic", inappropriate: "부적절함 Inappropriate", other: "기타 Other" };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const esc = (s: unknown) => String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json; charset=utf-8" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ ok: false, error: "method not allowed" }, 405);
  let b: any = null;
  try { b = await req.json(); } catch (_e) { /* 아래에서 거른다 */ }
  const reason = String(b?.reason ?? ""), device = String(b?.device_id ?? ""), photo = Number.isInteger(b?.photo) ? b.photo : null;
  if (!b || !UUID.test(String(b.record_id ?? "")) || !REASON[reason] || device.length < 8 || device.length > 64) return json({ ok: false, error: "bad request" }, 400);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data: r, error } = await sb.rpc("record_report", { p_record: b.record_id, p_reason: reason, p_device: device, p_photo: photo });
  if (error || !r) return json({ ok: false, error: "failed" }, 500);
  if (!r.ok) return json({ ok: false, error: r.error }, r.error === "limit" ? 429 : r.error === "not found" ? 404 : 400);

  // 슬랙: 실패해도 신고는 이미 남았으므로 방문자에게는 성공으로 답한다
  const hook = Deno.env.get("SLACK_WEBHOOK_URL");
  if (r.notify && hook) {
    try {
      let thumb = "";
      if (r.thumb) { const { data: s } = await sb.storage.from("record-photos").createSignedUrl(r.thumb, 60 * 60 * 24 * 7); thumb = s?.signedUrl ?? ""; }
      const text = [
        `:triangular_flag_on_post: *신고* · ${esc(MISSION[r.edition] ?? r.edition)}`,
        `«${esc(r.name)}» — ${REASON[reason]} (\`${r.flag}\`)${r.photo ? ` · ${r.photo}번째 사진` : ""} · 이 기록 신고 ${r.reports}건`,
        thumb ? `<${thumb}|썸네일 보기(7일)>` : "썸네일 없음",
        `<${SITE}/#/admin/flags/${r.edition}/${r.id}|관리자 화면 «확인 필요»에서 보기>`,
      ].join("\n");
      await fetch(hook, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ text }) });
    } catch (_e) { /* 알림 실패는 묶어 두지 않는다 — 관리자 화면 «확인 필요»에는 그대로 보인다 */ }
  }
  return json({ ok: true, ...(r.already ? { already: true } : {}) });
});

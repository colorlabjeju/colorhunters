import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

// 자동 점검 묶음 알림 — 하루 두 번(09시·18시 KST) pg_cron이 부른다.
//  · 올릴 때 DB가 붙인 flag(dup·burst·area·date) 중 아직 알리지 않은 기록을 한 메시지로 슬랙에 보낸다.
//  · 보낸 기록은 flags_alerted_at으로 표시해 다시 보내지 않는다. 그래서 누가 여러 번 불러도 같은 알림이 반복되지 않는다.
//  · 신고(report:*)는 record-report가 바로 알리므로 여기서는 다루지 않는다. 웹훅 주소는 비밀값 SLACK_WEBHOOK_URL.
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type" };
const SITE = "https://colorhunters.app";
const MISSION: Record<string, string> = { camellia: "제주 동백의 색" };
const LABEL: Record<string, string> = { dup: "같은 사진", burst: "짧은 시간에 여러 건", area: "위치가 범위 밖", date: "찍은 때가 기간 밖" };
const esc = (s: unknown) => String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json; charset=utf-8" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const hook = Deno.env.get("SLACK_WEBHOOK_URL");
  if (!hook) return json({ ok: false, error: "no webhook" }, 503);
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data, error } = await sb.rpc("flag_digest_list");
  if (error) return json({ ok: false, error: "load failed" }, 500);
  const rows: any[] = data ?? [];
  if (!rows.length) return json({ ok: true, sent: 0 });

  const paths = [...new Set(rows.map((r) => r.thumb).filter(Boolean))] as string[];
  const signed: Record<string, string> = {};
  if (paths.length) {
    const { data: s } = await sb.storage.from("record-photos").createSignedUrls(paths, 60 * 60 * 24 * 7);
    (s ?? []).forEach((x: any) => { if (x.path && x.signedUrl) signed[x.path] = x.signedUrl; });
  }
  const line = (r: any) => {
    const fl = (Array.isArray(r.flags) ? r.flags : []).filter((f: string) => LABEL[f]).map((f: string) => `${LABEL[f]}(\`${f}\`)`).join(", ");
    return `• ${esc(MISSION[r.edition] ?? r.edition)} · «${esc(r.name)}» — ${fl} · ${signed[r.thumb] ? `<${signed[r.thumb]}|썸네일(7일)>` : "썸네일 없음"} · <${SITE}/#/admin/flags/${r.edition}/${r.id}|관리자 화면>`;
  };
  const text = [`:mag: *확인 필요 ${rows.length}건* (자동 점검)`, ...rows.map(line), `<${SITE}/#/admin/flags/${rows[0].edition}|«확인 필요» 모아 보기>`].join("\n");
  const res = await fetch(hook, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ text }) });
  if (!res.ok) return json({ ok: false, error: "slack failed" }, 502);   // 표시하지 않았으므로 다음 번에 다시 보낸다
  const { error: mErr } = await sb.rpc("flag_digest_mark", { p_ids: rows.map((r) => r.id) });
  return json({ ok: !mErr, sent: rows.length });
});

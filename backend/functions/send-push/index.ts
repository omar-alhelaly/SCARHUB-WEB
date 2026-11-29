// send-push: delivers a device notification (Web Push) when an in-site notification is created. Called only by the database trigger with a shared secret.
// The payload never holds chat message text. Dead subscriptions (404/410) are removed.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const s = (v: unknown, n = 60) => String(v ?? "").replace(/[\r\n]+/g, " ").slice(0, n);

function build(kind: string, m: Record<string, unknown>) {
  const f = s(m.from, 40) || "?", c = Number(m.count) > 1 ? ` (${Number(m.count)})` : "", v = !!m.voice, plan = m.plan ? ` (${s(m.plan)})` : "";
  const key = s(m.key, 80);
  switch (kind) {
    case "dm_message": return { en: `${v ? "Private voice message" : "Private message"} from ${f}${c}`, ar: `${v ? "رسالة صوتية خاصة" : "رسالة خاصة"} من ${f}${c}`, url: key ? `community.html#dm=${encodeURIComponent(key)}` : "community.html" };
    case "admins_message": return { en: `New message in the Admins room from ${f}${c}`, ar: `رسالة جديدة في غرفة الإدارة من ${f}${c}`, url: "community.html#chan=admins" };
    case "help_message": return { en: `New message in Help from ${f}${c}`, ar: `رسالة جديدة في المساعدة من ${f}${c}`, url: "community.html#chan=help" };
    case "free_plan_granted": return { en: `You received a free subscription${plan}`, ar: `حصلت على اشتراك مجاني${plan}`, url: "account.html#inbox" };
    case "free_plan_revoked": return { en: `Your free subscription${plan} ended`, ar: `اشتراكك المجاني${plan} خلص`, url: "account.html#inbox" };
    case "title_set": return { en: `The owner gave you the title: ${s(m.title)}`, ar: `المالك اداك لقب: ${s(m.title)}`, url: "account.html#inbox" };
    case "title_cleared": return { en: "The owner removed your title", ar: "المالك شال لقبك", url: "account.html#inbox" };
    case "new_user": return { en: `New user registered: ${s(m.user)}`, ar: `مستخدم جديد سجل: ${s(m.user)}`, url: "admin.html" };
    case "payment_pending": return { en: `Your payment${plan} was received, waiting for the team`, ar: `دفعتك${plan} اتسلمت، مستنية تأكيد الفريق`, url: "account.html#inbox" };
    case "payment_approved": return { en: `Your payment${plan} was approved. Your subscription is active`, ar: `دفعتك${plan} اتقبلت. اشتراكك اتفعّل`, url: "account.html#inbox" };
    case "payment_rejected": return { en: `Your payment${plan} was rejected`, ar: `دفعتك${plan} اترفضت`, url: "account.html#inbox" };
    case "payment_submitted": return { en: `New payment proof from ${s(m.user) || "a user"}`, ar: `إثبات دفع جديد من ${s(m.user) || "مستخدم"}`, url: "admin.html" };
    default: return null;
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("no", { status: 405 });
  const secret = Deno.env.get("PUSH_HOOK_SECRET");
  if (!secret || req.headers.get("x-push-secret") !== secret) return new Response("no", { status: 401 });
  const pub = Deno.env.get("VAPID_PUBLIC_KEY"), prv = Deno.env.get("VAPID_PRIVATE_KEY");
  if (!pub || !prv) return new Response("not configured", { status: 500 });
  webpush.setVapidDetails("mailto:omarzenoth@gmail.com", pub, prv);
  const b = await req.json().catch(() => null);
  if (!b || typeof b.user_id !== "string" || typeof b.kind !== "string") return new Response("bad", { status: 400 });
  const m = (b.meta && typeof b.meta === "object" ? b.meta : {}) as Record<string, unknown>;
  const t = build(b.kind, m);
  if (!t) return new Response(JSON.stringify({ skipped: true }), { headers: { "Content-Type": "application/json" } });
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: subs } = await admin.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("user_id", b.user_id);
  const payload = JSON.stringify({ title: "SCAR", body: `${t.en} | ${t.ar}`, tag: `scar-${b.kind}-${s(m.key, 60)}`, url: t.url });
  let sent = 0, gone = 0;
  for (const x of subs ?? []) {
    try { await webpush.sendNotification({ endpoint: x.endpoint, keys: { p256dh: x.p256dh, auth: x.auth } }, payload, { TTL: 3600, urgency: "high" }); sent++; }
    catch (e) { const c = (e as { statusCode?: number }).statusCode; if (c === 404 || c === 410) { await admin.from("push_subscriptions").delete().eq("id", x.id); gone++; } }
  }
  return new Response(JSON.stringify({ sent, gone }), { headers: { "Content-Type": "application/json" } });
});

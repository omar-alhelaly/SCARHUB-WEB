// send-push: delivers a device notification (Web Push) when a chat notification is created. Called only by the database trigger with a shared secret.
// The payload holds no message text, only who wrote and where. Dead subscriptions (404/410) are removed.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("no", { status: 405 });
  const secret = Deno.env.get("PUSH_HOOK_SECRET");
  if (!secret || req.headers.get("x-push-secret") !== secret) return new Response("no", { status: 401 });
  const pub = Deno.env.get("VAPID_PUBLIC_KEY"), prv = Deno.env.get("VAPID_PRIVATE_KEY");
  if (!pub || !prv) return new Response("not configured", { status: 500 });
  webpush.setVapidDetails("mailto:omarzenoth@gmail.com", pub, prv);
  const b = await req.json().catch(() => null);
  if (!b || typeof b.user_id !== "string") return new Response("bad", { status: 400 });
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: subs } = await admin.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("user_id", b.user_id);
  const from = String(b.from ?? "").slice(0, 40).replace(/[\r\n]/g, " ");
  const room = b.kind === "dm_message" ? "private" : b.kind === "admins_message" ? "admins" : "help";
  const roomAr = b.kind === "dm_message" ? "رسالة خاصة" : b.kind === "admins_message" ? "غرفة الأدمن" : "المساعدة";
  const link = b.kind === "dm_message" && b.key ? `community.html#dm=${encodeURIComponent(String(b.key))}` : b.kind === "admins_message" ? "community.html#chan=admins" : "community.html#chan=help";
  const payload = JSON.stringify({
    title: "SCAR",
    body: `${from}: ${b.voice ? "voice note" : "new message"} (${room}) | ${b.voice ? "رسالة صوتية" : "رسالة جديدة"} (${roomAr})`,
    tag: `scar-${b.kind}-${String(b.key ?? "")}`.slice(0, 80), url: link,
  });
  let sent = 0, gone = 0;
  for (const s of subs ?? []) {
    try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3600, urgency: "high" }); sent++; }
    catch (e) { const c = (e as { statusCode?: number }).statusCode; if (c === 404 || c === 410) { await admin.from("push_subscriptions").delete().eq("id", s.id); gone++; } }
  }
  return new Response(JSON.stringify({ sent, gone }), { headers: { "Content-Type": "application/json" } });
});

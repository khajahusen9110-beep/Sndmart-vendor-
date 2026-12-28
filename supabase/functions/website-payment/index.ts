import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// A vendor pays Sndmart for its own website: the monthly plan, extra AI credits, or WhatsApp messages. Same pattern as market-payment:
// the Razorpay secret never leaves this function and the amount always comes from the database, never from the app.
//   create {kind, quantity, tier?}   -> Razorpay order
//     plan: quantity = months, tier = growth|pro|enterprise;  ai_credits, wa_credits: quantity = one of the packs;
//     ai_amount, wa_amount: quantity = any whole rupees (Rs 50 to Rs 10000), the database says how many credits that buys
//   verify {payment_id, razorpay_order_id, razorpay_payment_id, razorpay_signature}
//   sync   {payment_id}                            -> asks Razorpay if a payment the app never reported was captured
// razorpay-webhook marks the same payment paid if the app is closed too early. Errors for the app are plain; details go to the log.

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const secret = (name: string) => (Deno.env.get(name) ?? "").trim();

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const RZP_ID = /^[A-Za-z0-9_]{6,40}$/;
const HEX64 = /^[0-9a-f]{64}$/i;
const MAX_PAISE = 5_000_000; // Rs 50,000

async function hmacSha256Hex(key: string, message: string): Promise<string> {
  const enc = new TextEncoder();
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", k, enc.encode(message));
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
// the database raises these short codes
const ERR: Record<string, [string, number]> = {
  NO_WEBSITE: ["Create your website first: choose its name.", 409],
  WEBSITE_SUSPENDED: ["Your website is stopped now. Please contact support.", 409],
  PLAN_NOT_AVAILABLE: ["This plan is not available in your city yet.", 409],
  CREDITS_NOT_AVAILABLE: ["AI credits are not available now.", 409],
  ALREADY_FREE: ["Your website already has this plan for free.", 409],
  AMOUNT_LIMIT: ["A recharge can be Rs 50 to Rs 10000.", 400],
  WA_NEEDS_PLAN: ["WhatsApp offers are in the Growth plan. Get the plan first.", 409],
  WA_NOT_READY: ["WhatsApp offers have not started yet. You can recharge as soon as they start.", 409],
  INVALID_REQUEST: ["This choice is not correct. Please try again.", 400],
};
const KINDS = ["plan", "ai_credits", "ai_amount", "wa_credits", "wa_amount"];
type Pay = { id: string; amount_paise: number; razorpay_order_id: string | null; status: string; credits?: number | null };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  try {
    const supabaseUrl = secret("SUPABASE_URL");
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) return reply({ error: "Please log in again." }, 401);
    const userClient = createClient(supabaseUrl, secret("SUPABASE_ANON_KEY"), { global: { headers: { Authorization: authHeader } } });
    const { data: userData, error: userErr } = await userClient.auth.getUser();
    if (userErr || !userData?.user) return reply({ error: "Please log in again." }, 401);
    const userId = userData.user.id;
    const admin = createClient(supabaseUrl, secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });

    const body = await req.json().catch(() => null);
    const action = String(body?.action ?? "");
    if (!["create", "verify", "sync"].includes(action)) return reply({ error: "Invalid request." }, 400);

    const guard = await admin.rpc("api_guard_check", { p_endpoint: action === "create" ? "razorpay_create_order" : "razorpay_verify", p_subject: userId, p_user_id: userId });
    if (guard.error) console.error("website-payment: guard check failed:", guard.error.code ?? "unknown");
    else if (!guard.data?.allowed) return reply({ error: guard.data?.message ?? "Too many requests. Please try again later." }, 429);

    const keyId = secret("RAZORPAY_KEY_ID"), keySecret = secret("RAZORPAY_KEY_SECRET");
    if (!keyId || !keySecret) { console.error("website-payment: Razorpay secrets are not configured"); return reply({ error: "Online payment is not available now." }, 503); }
    const auth = "Basic " + btoa(`${keyId}:${keySecret}`);
    const markPaid = (orderId: string, paymentId: string, paise: number) =>
      admin.rpc("website_payment_mark_paid", { p_order_id: orderId, p_payment_id: paymentId, p_amount_paise: paise });

    if (action === "create") {
      const kind = String(body?.kind ?? "");
      const quantity = Number(body?.quantity);
      if (!KINDS.includes(kind) || !Number.isInteger(quantity) || quantity < 1) return reply({ error: "Invalid request." }, 400);
      // which paid plan (Growth, Pro, Enterprise); an old app sends none and buys Growth
      const tier = body?.tier == null || body?.tier === "" ? "growth" : String(body.tier);
      if (!["growth", "pro", "enterprise"].includes(tier)) return reply({ error: "Invalid request." }, 400);
      const prep = await admin.rpc("website_payment_prepare", { p_user_id: userId, p_kind: kind, p_quantity: quantity, p_tier: tier });
      if (prep.error) {
        const known = Object.entries(ERR).find(([k]) => String(prep.error.message ?? "").includes(k));
        if (!known) console.error("website-payment: prepare failed", prep.error.code);
        return reply({ error: known ? known[1][0] : "The payment could not start." }, known ? known[1][1] : 500);
      }
      const pay = prep.data as Pay;
      if (!Number.isInteger(pay.amount_paise) || pay.amount_paise < 100 || pay.amount_paise > MAX_PAISE) {
        console.error("website-payment: amount out of range", pay.id);
        return reply({ error: "This payment cannot be made online. Please contact support." }, 400);
      }
      let orderId = pay.razorpay_order_id;
      if (!orderId) {
        const rp = await fetch("https://api.razorpay.com/v1/orders", {
          method: "POST",
          headers: { "Content-Type": "application/json", Authorization: auth },
          body: JSON.stringify({ amount: pay.amount_paise, currency: "INR", receipt: pay.id, notes: { sndmart_website_payment: pay.id } }),
          signal: AbortSignal.timeout(15000),
        });
        const rpBody = await rp.json().catch(() => null);
        if (!rp.ok || !rpBody?.id) { console.error("website-payment: razorpay order HTTP", rp.status); return reply({ error: "The payment could not start. Please try again." }, 502); }
        // two taps at once: the database keeps the first order and both screens open that one
        const set = await admin.rpc("website_payment_set_order", { p_id: pay.id, p_order_id: rpBody.id });
        if (set.error || !set.data) { console.error("website-payment: saving the order failed", set.error?.code); return reply({ error: "The payment could not start. Please try again." }, 500); }
        orderId = String(set.data);
      }
      return reply({ payment_id: pay.id, razorpay_order_id: orderId, amount: pay.amount_paise, currency: "INR", key_id: keyId, credits: pay.credits ?? null });
    }

    const paymentRow = String(body?.payment_id ?? "").trim();
    if (!UUID.test(paymentRow)) return reply({ error: "Invalid request." }, 400);
    const got = await admin.rpc("website_payment_get", { p_user_id: userId, p_id: paymentRow });
    if (got.error) { console.error("website-payment: read failed", got.error.code); return reply({ error: "The payment could not be checked. Please try again." }, 500); }
    const pay = got.data as Pay | null;
    if (!pay) return reply({ error: "Payment not found." }, 404);

    if (action === "verify") {
      const orderId = String(body?.razorpay_order_id ?? "").trim();
      const paymentId = String(body?.razorpay_payment_id ?? "").trim();
      const signature = String(body?.razorpay_signature ?? "").trim();
      if (!RZP_ID.test(orderId) || !RZP_ID.test(paymentId) || !HEX64.test(signature)) return reply({ error: "Invalid payment details." }, 400);
      if (pay.razorpay_order_id !== orderId) { console.error("website-payment: order mismatch", pay.id); return reply({ error: "The payment does not match. Please contact support." }, 400); }
      const expected = await hmacSha256Hex(keySecret, `${orderId}|${paymentId}`);
      if (!timingSafeEqual(expected, signature.toLowerCase())) return reply({ error: "The payment is not confirmed." }, 400);
      const { data, error } = await markPaid(orderId, paymentId, pay.amount_paise);
      if (error || !["paid", "already_paid"].includes(String(data))) { console.error("website-payment: mark paid failed", error?.code ?? data); return reply({ error: "The payment is not confirmed yet. It completes by itself in a few minutes." }, 500); }
      return reply({ success: true, result: data });
    }

    // sync: the money went through in the UPI app but this app never heard about it
    if (pay.status !== "created") return reply({ success: true, result: pay.status === "paid" ? "already_paid" : pay.status });
    if (!pay.razorpay_order_id) return reply({ success: true, result: "not_paid" });
    const r = await fetch(`https://api.razorpay.com/v1/orders/${encodeURIComponent(pay.razorpay_order_id)}/payments`, { headers: { Authorization: auth }, signal: AbortSignal.timeout(15000) });
    const j = r.ok ? await r.json().catch(() => null) : null;
    const hit = (j?.items ?? []).find((p: { status?: string; amount?: number }) => p.status === "captured" && Number(p.amount) === pay.amount_paise);
    if (!hit?.id) return reply({ success: true, result: "not_paid" });
    const m = await markPaid(pay.razorpay_order_id, String(hit.id), pay.amount_paise);
    if (m.error) { console.error("website-payment: mark paid failed", m.error.code); return reply({ success: true, result: "not_paid" }); }
    return reply({ success: true, result: m.data });
  } catch (e) {
    console.error("website-payment: unexpected error", e instanceof Error ? e.message : "unknown");
    return reply({ error: "The payment did not complete. Please try again." }, 500);
  }
});

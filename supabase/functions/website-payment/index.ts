import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// A vendor pays Sndmart for its own website: the monthly plan, extra AI credits, or WhatsApp messages. Same pattern as market-payment:
// the Razorpay secret never leaves this function and the amount always comes from the database, never from the app.
//   create {kind, quantity, tier?}   -> Razorpay order
//     plan: quantity = months, tier = growth|pro|enterprise;  ai_credits, wa_credits: quantity = one of the packs;
//     ai_amount, wa_amount: quantity = any whole rupees (Rs 50 to Rs 10000), the database says how many credits that buys
//   verify {payment_id, razorpay_order_id, razorpay_payment_id, razorpay_signature}
//   sync   {payment_id}                            -> asks Razorpay if a payment the app never reported was captured
// Auto pay for a plan (Razorpay Subscriptions, UPI or card). The bank pays every 1, 3, 6 or 12 months:
//   autopay_create {tier, months, pay_now, expect_paise?} -> a Razorpay subscription; or, when the first months have an offer price,
//                                                a normal order (mode pay_first): pay it, then call again with pay_now false
//   autopay_verify {autopay_id, razorpay_payment_id, razorpay_signature}   autopay_sync {autopay_id}   autopay_stop {}
//   sweep  only from pg_cron (x-push-secret): stops what must stop, asks about payments nobody told us of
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
  PRICE_CHANGED: ["The price has just changed. Please look at it again.", 409],
  AUTOPAY_ON: ["Auto pay is on for this plan, so your bank pays it. Turn auto pay off first to pay yourself.", 409],
  AUTOPAY_OFF: ["Auto pay has not started yet. Please pay by UPI for now.", 409],
  AUTOPAY_LIMIT: ["Auto pay can take at most Rs 15000 at a time. Choose fewer months.", 409],
};
const KINDS = ["plan", "ai_credits", "ai_amount", "wa_credits", "wa_amount"];
const AUTOPAY = ["autopay_create", "autopay_verify", "autopay_sync", "autopay_stop"];
const TIERS = ["growth", "pro", "enterprise"];
type Pay = { id: string; amount_paise: number; razorpay_order_id: string | null; status: string; credits?: number | null };

// deno-lint-ignore no-explicit-any
type Json = any;
type Db = ReturnType<typeof createClient>;

/** Razorpay with the secret key. Never throws: no answer is status 0. */
async function razorpay(method: string, path: string, body?: unknown): Promise<{ ok: boolean; status: number; json: Json }> {
  try {
    const r = await fetch(`https://api.razorpay.com/v1${path}`, {
      method, headers: { "Content-Type": "application/json", Authorization: "Basic " + btoa(`${secret("RAZORPAY_KEY_ID")}:${secret("RAZORPAY_KEY_SECRET")}`) },
      body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(15000),
    });
    return { ok: r.ok, status: r.status, json: await r.json().catch(() => null) };
  } catch (e) {
    console.error("website-payment: razorpay", method, path.split("/")[1], e instanceof Error ? e.name : "failed");
    return { ok: false, status: 0, json: null };
  }
}

/** Tells Razorpay to take no more money. The database already counts it as off; the timer tries again when this fails. */
async function stopAtRazorpay(admin: Db, sub: string): Promise<boolean> {
  await admin.rpc("website_autopay_tried", { p_subscription_id: sub });
  const r = await razorpay("POST", `/subscriptions/${encodeURIComponent(sub)}/cancel`, { cancel_at_cycle_end: 0 });
  if (!r.ok) {
    // it may have ended there on its own
    const now = await razorpay("GET", `/subscriptions/${encodeURIComponent(sub)}`);
    if (!["cancelled", "completed", "expired"].includes(String(now.json?.status))) {
      console.error("website-payment: auto pay not stopped yet", r.status, r.json?.error?.code ?? "");
      return false;
    }
  }
  await admin.rpc("website_autopay_event", { p_subscription_id: sub, p_event: "cancelled" });
  return true;
}

/** Asks Razorpay what happened with a subscription and writes it down. Safe to run at any time. Returns its state there. */
async function syncAutopay(admin: Db, sub: string): Promise<string | null> {
  const id = encodeURIComponent(sub);
  const [s, inv] = await Promise.all([razorpay("GET", `/subscriptions/${id}`), razorpay("GET", `/invoices?subscription_id=${id}`)]);
  if (!s.ok || !s.json?.status) return null;
  for (const i of ((inv.json?.items ?? []) as Json[]).slice().reverse()) {
    if (i?.status !== "paid" || typeof i.payment_id !== "string") continue;
    const { data, error } = await admin.rpc("website_autopay_charged", { p_subscription_id: sub, p_payment_id: i.payment_id, p_amount_paise: Number(i.amount_paid ?? i.amount), p_charge_at: s.json.charge_at ?? null });
    if (error) console.error("website-payment: auto pay not written", error.code);
    else if (data === "amount_mismatch") console.error("website-payment: auto pay amount mismatch", sub);
  }
  if (s.json.status !== "created") await admin.rpc("website_autopay_event", { p_subscription_id: sub, p_event: String(s.json.status), p_charge_at: s.json.charge_at ?? null });
  return String(s.json.status);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  try {
    const supabaseUrl = secret("SUPABASE_URL");
    const admin = createClient(supabaseUrl, secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });
    const body = await req.json().catch(() => null);
    const action = String(body?.action ?? "");
    if (action === "sweep") {
      const { data: ok } = await admin.rpc("verify_internal_push_secret", { p_secret: req.headers.get("x-push-secret") ?? "" });
      if (ok !== true) return reply({ error: "Not allowed" }, 401);
      if (!secret("RAZORPAY_KEY_ID") || !secret("RAZORPAY_KEY_SECRET")) return reply({ error: "Razorpay secrets are not set" }, 503);
      const { data: work, error } = await admin.rpc("website_autopay_work");
      if (error) { console.error("website-payment: no auto pay work", error.code); return reply({ error: "Sweep failed" }, 500); }
      let stopped = 0;
      for (const sub of work.cancel as string[]) if (await stopAtRazorpay(admin, sub)) stopped++;
      for (const sub of work.check as string[]) await syncAutopay(admin, sub);
      return reply({ stopped, checked: work.check.length });
    }
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) return reply({ error: "Please log in again." }, 401);
    const userClient = createClient(supabaseUrl, secret("SUPABASE_ANON_KEY"), { global: { headers: { Authorization: authHeader } } });
    const { data: userData, error: userErr } = await userClient.auth.getUser();
    if (userErr || !userData?.user) return reply({ error: "Please log in again." }, 401);
    const userId = userData.user.id;
    if (!["create", "verify", "sync", ...AUTOPAY].includes(action)) return reply({ error: "Invalid request." }, 400);

    const guard = await admin.rpc("api_guard_check", { p_endpoint: action === "create" || action === "autopay_create" ? "razorpay_create_order" : "razorpay_verify", p_subject: userId, p_user_id: userId });
    if (guard.error) console.error("website-payment: guard check failed:", guard.error.code ?? "unknown");
    else if (!guard.data?.allowed) return reply({ error: guard.data?.message ?? "Too many requests. Please try again later." }, 429);

    const keyId = secret("RAZORPAY_KEY_ID"), keySecret = secret("RAZORPAY_KEY_SECRET");
    if (!keyId || !keySecret) { console.error("website-payment: Razorpay secrets are not configured"); return reply({ error: "Online payment is not available now." }, 503); }
    const markPaid = (orderId: string, paymentId: string, paise: number) =>
      admin.rpc("website_payment_mark_paid", { p_order_id: orderId, p_payment_id: paymentId, p_amount_paise: paise });

    const refuse = (error: { message?: string; code?: string }) => {
      const known = Object.entries(ERR).find(([k]) => String(error.message ?? "").includes(k));
      if (!known) console.error("website-payment: prepare failed", error.code);
      return reply({ error: known ? known[1][0] : "The payment could not start.", code: known?.[0] }, known ? known[1][1] : 500);
    };
    // what the shop saw on its screen; the database refuses when the price is another one now
    const expect = Number.isInteger(body?.expect_paise) ? body.expect_paise as number : null;
    // a Razorpay order for one payment; the amount comes from the database
    const openOrder = async (kind: string, quantity: number, tier: string, more: Record<string, unknown> = {}) => {
      // p_expect_paise only when there is one: a database without the offers SQL does not know it
      const prep = await admin.rpc("website_payment_prepare", { p_user_id: userId, p_kind: kind, p_quantity: quantity, p_tier: tier, ...(expect === null ? {} : { p_expect_paise: expect }) });
      if (prep.error) return refuse(prep.error);
      const pay = prep.data as Pay;
      if (!Number.isInteger(pay.amount_paise) || pay.amount_paise < 100 || pay.amount_paise > MAX_PAISE) {
        console.error("website-payment: amount out of range", pay.id);
        return reply({ error: "This payment cannot be made online. Please contact support." }, 400);
      }
      let orderId = pay.razorpay_order_id;
      if (!orderId) {
        const rp = await razorpay("POST", "/orders", { amount: pay.amount_paise, currency: "INR", receipt: pay.id, notes: { sndmart_website_payment: pay.id } });
        if (!rp.ok || !rp.json?.id) { console.error("website-payment: razorpay order HTTP", rp.status); return reply({ error: "The payment could not start. Please try again." }, 502); }
        // two taps at once: the database keeps the first order and both screens open that one
        const set = await admin.rpc("website_payment_set_order", { p_id: pay.id, p_order_id: rp.json.id });
        if (set.error || !set.data) { console.error("website-payment: saving the order failed", set.error?.code); return reply({ error: "The payment could not start. Please try again." }, 500); }
        orderId = String(set.data);
      }
      return reply({ payment_id: pay.id, razorpay_order_id: orderId, amount: pay.amount_paise, currency: "INR", key_id: keyId, credits: pay.credits ?? null, ...more });
    };

    if (action === "create") {
      const kind = String(body?.kind ?? "");
      const quantity = Number(body?.quantity);
      if (!KINDS.includes(kind) || !Number.isInteger(quantity) || quantity < 1) return reply({ error: "Invalid request." }, 400);
      // which paid plan (Growth, Pro, Enterprise); an old app sends none and buys Growth
      const tier = body?.tier == null || body?.tier === "" ? "growth" : String(body.tier);
      if (!TIERS.includes(tier)) return reply({ error: "Invalid request." }, 400);
      return await openOrder(kind, quantity, tier);
    }

    // ---------------------------------------------------------------- auto pay
    if (action === "autopay_create") {
      const tier = String(body?.tier ?? ""), months = Number(body?.months);
      if (!TIERS.includes(tier) || !Number.isInteger(months)) return reply({ error: "Invalid request." }, 400);
      const prep = await admin.rpc("website_autopay_prepare", { p_user_id: userId, p_tier: tier, p_months: months, p_pay_now: body?.pay_now !== false, p_expect_paise: expect });
      if (prep.error) return refuse(prep.error);
      const a = prep.data as Json;
      if (a.mode === "pay_first") return await openOrder("plan", months, tier, { mode: "pay_first", renew: a.renew_paise });

      let sub = a.razorpay_subscription_id as string | null, url = a.pay_url as string | null;
      if (!sub) {
        let plan = a.razorpay_plan_id as string | null;
        if (!plan) {
          const every = months === 1 ? "every month" : `every ${months} months`;
          const p = await razorpay("POST", "/plans", { period: "monthly", interval: months, item: { name: `Sndmart ${a.name} plan, ${every}`, amount: a.amount_paise, currency: "INR" } });
          if (!p.ok || !p.json?.id) { console.error("website-payment: razorpay plan HTTP", p.status, p.json?.error?.code ?? ""); return reply({ error: "Auto pay could not start. Please try again or pay by UPI." }, 502); }
          plan = String((await admin.rpc("website_autopay_set_plan", { p_id: a.id, p_plan_id: p.json.id })).data ?? p.json.id);
        }
        const r = await razorpay("POST", "/subscriptions", {
          plan_id: plan, total_count: a.total_count, quantity: 1, customer_notify: 1, notes: { kind: "website_plan", autopay_id: a.id },
          // paid already: the first payment is when the plan ends. Otherwise now, and this price is for today only.
          ...(a.start_at ? { start_at: a.start_at } : { expire_by: Math.floor(Date.now() / 1000) + 24 * 3600 }),
        });
        if (!r.ok || !r.json?.id) { console.error("website-payment: razorpay subscription HTTP", r.status, r.json?.error?.code ?? "", r.json?.error?.description ?? ""); return reply({ error: "Auto pay could not start. Please try again or pay by UPI." }, 502); }
        const set = await admin.rpc("website_autopay_set_subscription", { p_id: a.id, p_subscription_id: r.json.id, p_pay_url: typeof r.json.short_url === "string" ? r.json.short_url : null });
        if (set.error || !set.data?.razorpay_subscription_id) { console.error("website-payment: saving the subscription failed", set.error?.code); return reply({ error: "Auto pay could not start. Please try again." }, 500); }
        sub = String(set.data.razorpay_subscription_id); url = set.data.pay_url ?? null;
      }
      return reply({ mode: a.mode, autopay_id: a.id, razorpay_subscription_id: sub, pay_url: url, amount: a.amount_paise, months, start_at: a.start_at ?? null, currency: "INR", key_id: keyId });
    }

    if (action === "autopay_stop") {
      const off = await admin.rpc("website_autopay_stop", { p_user_id: userId });
      if (off.error) { console.error("website-payment: auto pay stop failed", off.error.code); return reply({ error: "Auto pay could not be turned off. Please try again." }, 500); }
      const sub = off.data?.razorpay_subscription_id;
      return reply({ success: true, result: !sub ? "already_off" : await stopAtRazorpay(admin, sub) ? "off" : "off_soon" });
    }

    if (action === "autopay_verify" || action === "autopay_sync") {
      const id = String(body?.autopay_id ?? "").trim();
      if (!UUID.test(id)) return reply({ error: "Invalid request." }, 400);
      const got = await admin.rpc("website_autopay_get", { p_user_id: userId, p_id: id });
      const a = got.data as Json;
      if (got.error) { console.error("website-payment: auto pay read failed", got.error.code); return reply({ error: "Auto pay could not be checked. Please try again." }, 500); }
      if (!a?.razorpay_subscription_id) return reply({ error: "Auto pay not found." }, 404);
      const sub = String(a.razorpay_subscription_id);
      if (action === "autopay_verify") {
        const paymentId = String(body?.razorpay_payment_id ?? "").trim(), signature = String(body?.razorpay_signature ?? "").trim();
        if (!RZP_ID.test(paymentId) || !HEX64.test(signature)) return reply({ error: "Invalid payment details." }, 400);
        if (!timingSafeEqual(await hmacSha256Hex(keySecret, `${paymentId}|${sub}`), signature.toLowerCase())) return reply({ error: "The payment is not confirmed." }, 400);
        const p = await razorpay("GET", `/payments/${encodeURIComponent(paymentId)}`);
        if (a.start_at) {
          // nothing to pay today (Razorpay checks the account with a few rupees and gives them back)
          await admin.rpc("website_autopay_event", { p_subscription_id: sub, p_event: "authenticated" });
          return reply({ success: true, result: "on" });
        }
        if (p.ok && p.json?.status === "captured") {
          const { data, error } = await admin.rpc("website_autopay_charged", { p_subscription_id: sub, p_payment_id: paymentId, p_amount_paise: Number(p.json.amount) });
          if (!error && ["paid", "already_paid"].includes(String(data))) return reply({ success: true, result: "on" });
          console.error("website-payment: auto pay not written", error?.code ?? data);
        }
        return reply({ success: true, result: "waiting" }); // the webhook or the timer finishes it
      }
      const state = await syncAutopay(admin, sub);
      return reply({ success: true, result: state === null ? "waiting" : ["authenticated", "active"].includes(state) ? "on" : state === "created" ? "not_approved" : state });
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
    const r = await razorpay("GET", `/orders/${encodeURIComponent(pay.razorpay_order_id)}/payments`);
    const hit = (r.json?.items ?? []).find((p: { status?: string; amount?: number }) => p.status === "captured" && Number(p.amount) === pay.amount_paise);
    if (!hit?.id) return reply({ success: true, result: "not_paid" });
    const m = await markPaid(pay.razorpay_order_id, String(hit.id), pay.amount_paise);
    if (m.error) { console.error("website-payment: mark paid failed", m.error.code); return reply({ success: true, result: "not_paid" }); }
    return reply({ success: true, result: m.data });
  } catch (e) {
    console.error("website-payment: unexpected error", e instanceof Error ? e.message : "unknown");
    return reply({ error: "The payment did not complete. Please try again." }, 500);
  }
});

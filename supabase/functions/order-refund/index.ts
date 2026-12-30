import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Sends the refunds of cancelled orders to Razorpay. The list is in the table order_refunds (20261231200000_order_refunds.sql); the database
// decides what goes back and how much. Called every 2 minutes by the database (cron), only when there is work. Nobody else can call it.
//   send  : a refund that is due. Razorpay is asked first if it already has this refund (our number is the receipt), so that a call
//           that stopped in the middle can never pay twice. Never more than what is left of the payment.
//   look  : a refund that Razorpay accepted, but did not finish yet.
//   check : the order was cancelled before it was paid. Did the customer pay after all (the message got lost)?
// No amounts, numbers or names of customers go into the log.

const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });
const MAX_RUN_MS = 40_000;
const RZP_ID = /^[A-Za-z0-9_]{6,40}$/;

type Work = { id: string; task: "send" | "look" | "check"; amount_paise: number; payment_id: string | null; refund_id: string | null; razorpay_order_id: string | null };
type Refund = { id: string; amount: number; status: string; receipt?: string | null; created_at?: number };
// deno-lint-ignore no-explicit-any
type Any = any;

/** One call to Razorpay. status 0: no answer. */
async function rzp(path: string, auth: string, body?: unknown): Promise<{ status: number; data: Any }> {
  try {
    const r = await fetch(`https://api.razorpay.com/v1${path}`, {
      method: body ? "POST" : "GET",
      headers: { Authorization: auth, ...(body ? { "Content-Type": "application/json" } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(15000),
    });
    return { status: r.status, data: await r.json().catch(() => null) };
  } catch {
    return { status: 0, data: null };
  }
}
const ok = (r: { status: number; data: Any }) => r.status >= 200 && r.status < 300 && !!r.data;
const why = (r: { status: number; data: Any }) => String(r.data?.error?.description ?? (r.status ? `Razorpay answered ${r.status}` : "Razorpay did not answer")).slice(0, 300);
/** Trying again does not help. */
const hopeless = (text: string) => /6 months|six months|180 days|does not exist|not a valid id|should be captured|not supported/i.test(text);

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
    const { data: allowed } = await db.rpc("verify_internal_push_secret", { p_secret: req.headers.get("x-push-secret") ?? "" });
    if (allowed !== true) return json({ error: "Unauthorized" }, 401);

    const keyId = Deno.env.get("RAZORPAY_KEY_ID"), keySecret = Deno.env.get("RAZORPAY_KEY_SECRET");
    if (!keyId || !keySecret) { console.error("order-refund: Razorpay secrets are not configured"); return json({ error: "not configured" }, 503); }
    const auth = "Basic " + btoa(`${keyId}:${keySecret}`);

    const done = async (w: Work, r: Refund, paise: number) => {
      const { data, error } = await db.rpc("order_refund_done", { p_id: w.id, p_refund_id: r.id, p_finished: r.status === "processed", p_paise: paise });
      // the row stays "being sent": after 10 minutes it is looked up again at Razorpay by its receipt
      if (error) { console.error("order-refund: could not store a sent refund", w.id, error.code); return "not_stored"; }
      return String(data);
    };
    const failed = async (w: Work, text: string, stop = hopeless(text)) => {
      console.error("order-refund: not sent", w.id, text);
      const { data, error } = await db.rpc("order_refund_failed", { p_id: w.id, p_error: text, p_stop: stop });
      if (error) console.error("order-refund: could not store an error", w.id, error.code);
      return String(data ?? "error");
    };

    async function send(w: Work): Promise<string> {
      if (!w.payment_id || !RZP_ID.test(w.payment_id)) return failed(w, "The Razorpay payment number is missing.", true);
      const pay = await rzp(`/payments/${w.payment_id}`, auth);
      if (!ok(pay)) return failed(w, why(pay));
      const list = await rzp(`/payments/${w.payment_id}/refunds?count=100`, auth);
      if (!ok(list) || !Array.isArray(list.data.items)) return failed(w, why(list), false);
      const all = list.data.items as Refund[];

      const base = `or-${w.id.replace(/-/g, "")}`;
      const ours = all.filter((r) => r.receipt === base || r.receipt?.startsWith(base + "-"));
      const there = ours.find((r) => r.status !== "failed");
      if (there) return done(w, there, Number(there.amount));

      const left = Number(pay.data.amount) - Number(pay.data.amount_refunded ?? 0);
      if (left <= 0) {
        // somebody already returned the whole payment in the Razorpay dashboard
        const last = all.filter((r) => r.status !== "failed").sort((a, b) => Number(b.created_at ?? 0) - Number(a.created_at ?? 0))[0];
        return last ? done(w, last, Math.min(w.amount_paise, Number(last.amount))) : failed(w, "Razorpay says that this payment is already refunded, but has no refund for it.", true);
      }
      if (pay.data.status !== "captured") return failed(w, `The payment is "${pay.data.status}" at Razorpay.`);
      const paise = Math.min(Number(w.amount_paise), left);
      if (!Number.isInteger(paise) || paise < 100) return failed(w, "Less than Rs 1 is left of this payment.", true);

      const res = await rzp(`/payments/${w.payment_id}/refund`, auth, {
        amount: paise, speed: "normal", receipt: ours.length ? `${base}-${ours.length}` : base, notes: { sndmart_refund: w.id },
      });
      if (!ok(res) || !res.data.id) return failed(w, why(res));
      if (res.data.status === "failed") return failed(w, "Razorpay could not return the money.", false);
      return done(w, res.data as Refund, Number(res.data.amount ?? paise));
    }

    async function look(w: Work): Promise<string> {
      const r = await rzp(`/refunds/${encodeURIComponent(w.refund_id ?? "")}`, auth);
      if (!ok(r)) return "later";
      if (r.data.status === "failed") return failed(w, "The bank did not take the refund.", false);
      return done(w, r.data as Refund, Number(w.amount_paise));
    }

    async function check(w: Work): Promise<string> {
      const r = await rzp(`/orders/${encodeURIComponent(w.razorpay_order_id ?? "")}/payments`, auth);
      if (!ok(r) && r.status !== 400 && r.status !== 404) return "later";
      const p = (r.data?.items ?? []).find((x: Any) => x.status === "captured");
      const { data, error } = await db.rpc("order_refund_checked", { p_id: w.id, p_payment: p ? { id: p.id, status: p.status, method: p.method ?? null, amount: p.amount, vpa: p.vpa ?? null } : null });
      if (error) { console.error("order-refund: could not store a check", w.id, error.code); return "later"; }
      return String(data);
    }

    const started = Date.now();
    const result: Record<string, number> = {};
    while (Date.now() - started < MAX_RUN_MS) {
      const { data, error } = await db.rpc("order_refund_claim", { p_limit: 1 });
      if (error) { console.error("order-refund: no work list", error.code); return json({ error: "internal" }, 500); }
      const w = (data as Work[] | null)?.[0];
      if (!w) break;
      const r = w.task === "send" ? await send(w) : w.task === "look" ? await look(w) : await check(w);
      result[`${w.task}:${r}`] = (result[`${w.task}:${r}`] ?? 0) + 1;
    }
    return json({ ok: true, result });
  } catch (e) {
    console.error("order-refund:", e instanceof Error ? e.message : "error");
    return json({ error: "internal" }, 500);
  }
});

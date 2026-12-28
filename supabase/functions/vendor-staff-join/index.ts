import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// A new staff member joins a shop: their number, the 6-digit code the owner got, and a password they choose.
//   POST {phone, code, password}
// The code is checked first. Only a number with no account gets a new account here; a number that already has an account
// signs in as usual and enters the code in the app (staff_accept), so nobody can set the password of an account that exists.
// No login yet, so deploy with verify_jwt = false. Tries are limited per number (api_guard 'vendor_staff_join') and per code.

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const secret = (name: string) => (Deno.env.get(name) ?? "").trim();

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  try {
    const body = await req.json().catch(() => null);
    const phone = typeof body?.phone === "string" ? body.phone : "";
    const code = typeof body?.code === "string" ? body.code.trim() : "";
    const password = typeof body?.password === "string" ? body.password : "";
    if (!/^[0-9]{6}$/.test(code)) return reply({ error: "Enter the 6-digit code." }, 400);
    if (password.length < 8 || password.length > 72) return reply({ error: "The password needs at least 8 characters." }, 400);
    const admin = createClient(secret("SUPABASE_URL"), secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });

    const digits = phone.replace(/[^0-9]/g, "").slice(-10);
    const guard = await admin.rpc("api_guard_check", { p_endpoint: "vendor_staff_join", p_subject: digits || "none" });
    if (guard.error) console.error("vendor-staff-join: guard check failed:", guard.error.code ?? "unknown");
    else if (!guard.data?.allowed) return reply({ error: guard.data?.message ?? "Please try again in a few minutes." }, 429);

    const check = await admin.rpc("staff_join_check", { p_phone: phone, p_code: code });
    if (check.error) { console.error("vendor-staff-join: check failed:", check.error.code ?? "unknown"); return reply({ error: "That did not work. Please try again." }, 500); }
    if (check.data?.problem) return reply({ error: check.data.problem }, 400);
    if (check.data?.has_account) {
      return reply({ error: "This number already has an account. Log in with that password, then enter the code in the app.", code: "has_account" }, 409);
    }
    // Supabase keeps phone numbers without the +
    const made = await admin.auth.admin.createUser({ phone: String(check.data.phone).replace(/^\+/, ""), password, phone_confirm: true, user_metadata: { role: "vendor_staff" } });
    if (made.error || !made.data?.user) {
      console.error("vendor-staff-join: account not made:", made.error?.status ?? "unknown");
      return reply({ error: "The account could not be created. Please try again." }, 500);
    }
    const link = await admin.rpc("staff_link", { p_staff_id: check.data.staff_id, p_user_id: made.data.user.id });
    if (link.error) {
      // the account stays without a shop: the owner can send a new code and the person joins with staff_accept
      console.error("vendor-staff-join: link failed:", link.error.code ?? "unknown");
      return reply({ error: "Your account is ready, but it did not join the shop. Log in and enter the code again." }, 500);
    }
    return reply({ ok: true });
  } catch (e) {
    console.error("vendor-staff-join:", (e as Error).name);
    return reply({ error: "Something went wrong. Please try again." }, 500);
  }
});

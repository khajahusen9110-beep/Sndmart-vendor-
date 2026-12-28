import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Read-only API for a vendor's own software (billing, stock, accounts). Plan feature api_access (Enterprise).
//   GET /functions/v1/vendor-api?resource=orders|products&since=<ISO time>&limit=<1-500>
//   header  x-api-key: snd_live_...   (made in the vendor app, shown once; only its SHA-256 is stored)
// The key is the login, so deploy with verify_jwt = false. Orders carry no customer phone, address or notes.

const headers = { "Content-Type": "application/json", "Cache-Control": "no-store" };
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const secret = (name: string) => (Deno.env.get(name) ?? "").trim();

async function sha256(text: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method !== "GET") return reply({ error: "Only GET is allowed." }, 405);
  const key = (req.headers.get("x-api-key") ?? "").trim();
  if (!/^snd_live_[0-9a-f]{48}$/.test(key)) return reply({ error: "Missing or wrong x-api-key header." }, 401);
  const q = new URL(req.url).searchParams;
  const resource = q.get("resource") ?? "";
  if (resource !== "orders" && resource !== "products") return reply({ error: "resource must be orders or products." }, 400);
  const sinceRaw = q.get("since");
  const since = sinceRaw ? new Date(sinceRaw) : null;
  if (since && isNaN(since.getTime())) return reply({ error: "since must be an ISO date-time." }, 400);
  const limit = Math.min(Math.max(parseInt(q.get("limit") ?? "100", 10) || 100, 1), 500);
  try {
    const admin = createClient(secret("SUPABASE_URL"), secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });
    const hash = await sha256(key);
    const guard = await admin.rpc("api_guard_check", { p_endpoint: "vendor_api", p_subject: hash.slice(0, 16) });
    if (guard.error) console.error("vendor-api: guard check failed:", guard.error.code ?? "unknown");
    else if (!guard.data?.allowed) return reply({ error: "Too many requests. Try again later." }, 429);
    const { data, error } = await admin.rpc("vendor_api_read", { p_key_hash: hash, p_resource: resource, p_since: since?.toISOString() ?? null, p_limit: limit });
    if (error) { console.error("vendor-api:", error.code ?? "unknown"); return reply({ error: "Try again later." }, 503); }
    if (data?.error === "invalid_key") return reply({ error: "This API key is not valid or was turned off." }, 401);
    if (data?.error === "plan") return reply({ error: "API access is not in this website's plan." }, 403);
    if (data?.error) return reply({ error: "Bad request." }, 400);
    const rows = data?.data ?? [];
    return reply({ resource, count: rows.length, data: rows });
  } catch (e) {
    console.error("vendor-api:", (e as Error).name);
    return reply({ error: "Try again later." }, 503);
  }
});

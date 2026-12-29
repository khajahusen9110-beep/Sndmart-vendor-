import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Connects a vendor's own domain to its website through Cloudflare for SaaS (custom hostnames).
// The vendor adds ONE CNAME record (www -> stores.sndmart.in); Cloudflare checks the domain and makes the certificate over HTTP.
//   add    {domain}  the database checks the plan and the name, then the domain is registered at Cloudflare
//   check  {}        asks Cloudflare now
//   remove {}        takes the domain off the website and off Cloudflare
//   sweep  {}        only from pg_cron (x-push-secret): checks waiting domains, removes old registrations
//   health {}        only with x-push-secret: tells whether the Cloudflare token, the zone and the fallback origin work; changes nothing
// Secrets: CF_API_TOKEN (Zone > SSL and Certificates > Edit, only for sndmart.in) and CF_ZONE_ID. Spaces around them are ignored.
// Without these secrets the domain is still saved, and the Super Admin connects it by hand as before.

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const secret = (name: string) => (Deno.env.get(name) ?? "").trim();

type CfHost = {
  id: string;
  status?: string;
  ssl?: { status?: string; method?: string; validation_errors?: { message?: string }[] };
  verification_errors?: string[];
};
type Cf = { ok: boolean; result?: CfHost | CfHost[]; http?: number; code?: number; message?: string };
const SSL = { method: "http", type: "dv", settings: { min_tls_version: "1.2" } };
const DUPLICATE_HOST = 1406;

async function cf(method: string, path: string, body?: unknown): Promise<Cf> {
  try {
    const res = await fetch(`https://api.cloudflare.com/client/v4/zones/${secret("CF_ZONE_ID")}${path}`, {
      method,
      signal: AbortSignal.timeout(15_000),
      headers: { Authorization: `Bearer ${secret("CF_API_TOKEN")}`, "Content-Type": "application/json" },
      body: body ? JSON.stringify(body) : undefined,
    });
    const j = await res.json().catch(() => ({}));
    if (!j.success) return { ok: false, http: res.status, code: j.errors?.[0]?.code, message: j.errors?.[0]?.message };
    return { ok: true, result: j.result };
  } catch (e) {
    return { ok: false, message: (e as Error).name };
  }
}

/** Cloudflare's answer in our words. While DNS is still missing its messages only repeat that, so no note is saved then. */
function summary(h: CfHost): { status: "verified" | "failed" | "pending"; note: string | null } {
  if (h.status === "active" && h.ssl?.status === "active") return { status: "verified", note: null };
  const failed = ["blocked", "moved", "deleted"].includes(h.status ?? "") || ["deactivating", "timed_out_validation", "validation_timed_out"].includes(h.ssl?.status ?? "");
  if (!failed) return { status: "pending", note: null };
  const notes = [...(h.verification_errors ?? []), ...(h.ssl?.validation_errors ?? []).map((e) => e.message ?? "")].filter(Boolean);
  return { status: "failed", note: notes[0] ?? "The domain record was not found. Check the record and try again." };
}

// deno-lint-ignore no-explicit-any
type Db = any;

/** Registers the domain at Cloudflare (or finds it there) and saves the answer. */
async function register(admin: Db, id: string, host: string): Promise<{ data?: unknown; error?: string }> {
  let r = await cf("POST", "/custom_hostnames", { hostname: host, ssl: SSL });
  if (!r.ok && r.code === DUPLICATE_HOST) {
    const found = await cf("GET", `/custom_hostnames?hostname=${encodeURIComponent(host)}`);
    const hit = Array.isArray(found.result) ? found.result[0] : undefined;
    if (hit) r = { ok: true, result: hit };
  }
  if (!r.ok || !r.result || Array.isArray(r.result)) {
    console.error("website-domain: register failed", r.code ?? "", r.message ?? "");
    return { error: "The domain is not registered yet. Please try again in a few minutes." };
  }
  return await save(admin, id, host, r.result);
}

async function save(admin: Db, id: string, host: string, h: CfHost): Promise<{ data?: unknown; error?: string; status?: string }> {
  const s = summary(h);
  const { data, error } = await admin.rpc("website_domain_cf_set", { p_storefront_id: id, p_host: host, p_cf_id: h.id, p_status: s.status, p_note: s.note });
  if (error) { console.error("website-domain: save failed", error.code ?? "unknown"); return { error: "The domain was not saved. Please try again." }; }
  return { data, status: s.status };
}

/** Asks Cloudflare for the state of a registered domain; one that still waits is looked at again right away. */
async function check(admin: Db, id: string, host: string, cfId: string | null) {
  if (!cfId) return await register(admin, id, host);
  let r = await cf("GET", `/custom_hostnames/${cfId}`);
  if (!r.ok && r.http === 404) return await register(admin, id, host); // no longer known at Cloudflare
  if (!r.ok || !r.result) { console.error("website-domain: check failed", r.code ?? "", r.message ?? ""); return { error: "The check did not work. Please try again in a few minutes." }; }
  if (summary(r.result as CfHost).status !== "verified") {
    const again = await cf("PATCH", `/custom_hostnames/${cfId}`, { ssl: SSL });
    if (again.ok && again.result) r = again;
  }
  return await save(admin, id, host, r.result as CfHost);
}

/** Tries the token without changing anything. The POST has no hostname, so Cloudflare can only refuse it: 401/403 = no right to edit. */
async function health() {
  const say = (r: Cf) => ({ ok: r.ok, http: r.http, code: r.code, message: r.message });
  const [list, origin, edit] = await Promise.all([
    cf("GET", "/custom_hostnames?per_page=5"), cf("GET", "/custom_hostnames/fallback_origin"), cf("POST", "/custom_hostnames", {}),
  ]);
  const o = origin.result as { origin?: string; status?: string; errors?: string[] } | undefined;
  return {
    secrets: true,
    read: say(list), domains: Array.isArray(list.result) ? list.result.length : null,
    fallback_origin: { ...say(origin), origin: o?.origin, status: o?.status, errors: o?.errors },
    edit: { ...say(edit), ok: edit.http !== undefined && ![401, 403].includes(edit.http) },
  };
}

const drop = async (admin: Db, cfId: string) => {
  const r = await cf("DELETE", `/custom_hostnames/${cfId}`);
  if (r.ok || r.http === 404) await admin.rpc("website_domain_cleaned", { p_cf_id: cfId });
  else console.error("website-domain: remove failed", r.code ?? "", r.message ?? "");
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  try {
    const url = secret("SUPABASE_URL");
    const admin = createClient(url, secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });
    const ready = !!secret("CF_API_TOKEN") && !!secret("CF_ZONE_ID");
    const body = await req.json().catch(() => null);
    const action = String(body?.action ?? "");

    if (action === "sweep" || action === "health") {
      const { data: ok } = await admin.rpc("verify_internal_push_secret", { p_secret: req.headers.get("x-push-secret") ?? "" });
      if (ok !== true) return reply({ error: "Not allowed" }, 401);
      if (!ready) return reply({ checked: 0, note: "Cloudflare secrets are not set" });
      if (action === "health") return reply(await health());
      const { data: work, error } = await admin.rpc("website_domain_work");
      if (error) return reply({ error: "Sweep failed" }, 500);
      let connected = 0;
      for (const w of work.check as { id: string; host: string; cf_id: string | null }[]) {
        const r = await check(admin, w.id, w.host, w.cf_id) as { status?: string };
        if (r.status === "verified") connected++;
      }
      for (const id of work.remove as string[]) await drop(admin, id);
      return reply({ checked: work.check.length, connected, removed: work.remove.length });
    }
    if (!["add", "check", "remove"].includes(action)) return reply({ error: "Invalid request." }, 400);

    const authHeader = req.headers.get("Authorization");
    if (!authHeader) return reply({ error: "Please log in again." }, 401);
    const asVendor = createClient(url, secret("SUPABASE_ANON_KEY"), { global: { headers: { Authorization: authHeader } } });
    const { data: userData, error: userErr } = await asVendor.auth.getUser();
    if (userErr || !userData?.user) return reply({ error: "Please log in again." }, 401);

    const guard = await admin.rpc("api_guard_check", { p_endpoint: "website_domain", p_subject: userData.user.id, p_user_id: userData.user.id });
    if (guard.error) console.error("website-domain: guard check failed:", guard.error.code ?? "unknown");
    else if (!guard.data?.allowed) return reply({ error: guard.data?.message ?? "Too many requests. Please try again later." }, 429);

    const before = (await asVendor.rpc("website_domain_my")).data;
    if (!before) return reply({ error: "Create your website first." }, 409);

    if (action === "remove") {
      const { data, error } = await asVendor.rpc("vendor_remove_website_domain");
      if (error) return reply({ error: error.message }, 400);
      if (ready && before.cf_id) await drop(admin, before.cf_id);
      return reply(data);
    }

    if (action === "add") {
      if (typeof body.domain !== "string" || body.domain.length > 300) return reply({ error: "Write the domain like this: biryanihouse.in" }, 400);
      const { data, error } = await asVendor.rpc("vendor_set_website_domain", { p_domain: body.domain });
      if (error) return reply({ error: error.message }, 400);
      if (!ready) return reply(data);
      const now = (await asVendor.rpc("website_domain_my")).data;
      // the old domain of this website is not needed any more
      if (before.cf_id && before.cf_id !== now.cf_id) await drop(admin, before.cf_id);
      const r = await check(admin, now.id, now.host, now.cf_id);
      return r.error ? reply({ error: r.error }, 502) : reply(r.data ?? data);
    }

    // check
    if (!before.host) return reply({ error: "Add a domain first." }, 409);
    if (!before.allowed) return reply({ error: "Your own domain comes with the monthly plan. Start a plan first." }, 409);
    if (!ready) return reply((await asVendor.rpc("vendor_get_website_domain")).data);
    const r = await check(admin, before.id, before.host, before.cf_id);
    return r.error ? reply({ error: r.error }, 502) : reply(r.data);
  } catch (e) {
    console.error("website-domain:", (e as Error).name);
    return reply({ error: "Something went wrong. Please try again." }, 500);
  }
});

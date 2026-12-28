import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// The product feed of a vendor's website for Google Merchant Center (Google Shopping), as RSS 2.0 with Google's fields.
//   GET /functions/v1/website-feed?site=<the website's address name>
// Public: Google fetches it without a login, so deploy with verify_jwt = false. It lists only what the website shows anyway,
// and only when the vendor turned the feed on (plan feature integrations, Pro and up).

const secret = (name: string) => (Deno.env.get(name) ?? "").trim();
const esc = (v: unknown) => String(v ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;")
  // characters XML does not allow
  .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, "");
const money = (v: unknown) => `${Number(v).toFixed(2)} INR`;

// deno-lint-ignore no-explicit-any
function xml(feed: any): string {
  const items = (feed.items ?? []).map((p: Record<string, unknown>) => {
    const sale = p.mrp != null && Number(p.mrp) > Number(p.price);
    return [
      "<item>",
      `<g:id>${esc(p.id)}</g:id>`,
      `<title>${esc(String(p.title).slice(0, 150))}</title>`,
      `<description>${esc(String(p.description).slice(0, 5000))}</description>`,
      `<link>${esc(p.link)}</link>`,
      p.image ? `<g:image_link>${esc(p.image)}</g:image_link>` : "",
      `<g:availability>${p.in_stock ? "in_stock" : "out_of_stock"}</g:availability>`,
      sale ? `<g:price>${money(p.mrp)}</g:price><g:sale_price>${money(p.price)}</g:sale_price>` : `<g:price>${money(p.price)}</g:price>`,
      `<g:brand>${esc(p.brand)}</g:brand>`,
      "<g:condition>new</g:condition>",
      "<g:identifier_exists>no</g:identifier_exists>",
      p.category ? `<g:product_type>${esc(p.category)}</g:product_type>` : "",
      "</item>",
    ].filter(Boolean).join("");
  }).join("\n");
  return `<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0" xmlns:g="http://base.google.com/ns/1.0"><channel>` +
    `<title>${esc(feed.name)}</title><link>${esc(feed.url)}</link><description>${esc(feed.description)}</description>\n${items}\n</channel></rss>\n`;
}

Deno.serve(async (req) => {
  if (req.method !== "GET" && req.method !== "HEAD") return new Response("Method not allowed", { status: 405 });
  const site = (new URL(req.url).searchParams.get("site") ?? "").trim().toLowerCase();
  if (!/^[a-z0-9][a-z0-9-]{1,62}$/.test(site)) return new Response("Not found", { status: 404 });
  try {
    const admin = createClient(secret("SUPABASE_URL"), secret("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });
    const { data, error } = await admin.rpc("get_storefront_feed", { p_slug: site });
    if (error) { console.error("website-feed:", error.code ?? "unknown"); return new Response("Try again later", { status: 503 }); }
    if (!data) return new Response("Not found", { status: 404 });
    return new Response(req.method === "HEAD" ? null : xml(data), {
      headers: { "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "public, max-age=3600" },
    });
  } catch (e) {
    console.error("website-feed:", (e as Error).name);
    return new Response("Try again later", { status: 503 });
  }
});

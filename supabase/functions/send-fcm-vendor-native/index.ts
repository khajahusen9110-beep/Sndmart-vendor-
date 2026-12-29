import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

function base64UrlEncode(obj: unknown): string {
  const json = JSON.stringify(obj);
  const b64 = btoa(json);
  return b64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToBinaryDer(pem: string): ArrayBuffer {
  const cleaned = pem.replace(/\\n/g, "\n");
  const match = cleaned.match(/-----BEGIN PRIVATE KEY-----([\s\S]*?)-----END PRIVATE KEY-----/);
  const body = (match ? match[1] : cleaned).replace(/[\r\n\s]/g, "");
  const binary = atob(body);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}

async function importPrivateKey(pem: string): Promise<CryptoKey> {
  const derBuffer = pemToBinaryDer(pem);
  return crypto.subtle.importKey("pkcs8", derBuffer, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
}

async function getAccessToken(clientEmail: string, privateKeyPem: string): Promise<string> {
  const header = { alg: "RS256", typ: "JWT" };
  const now = Math.floor(Date.now() / 1000);
  const claimSet = {
    iss: clientEmail,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    exp: now + 3600,
    iat: now,
  };
  const signingInput = `${base64UrlEncode(header)}.${base64UrlEncode(claimSet)}`;
  const key = await importPrivateKey(privateKeyPem);
  const signatureBuffer = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(signingInput));
  const signature = btoa(String.fromCharCode(...new Uint8Array(signatureBuffer)))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${signingInput}.${signature}` }),
  });
  const tokenData = await tokenRes.json();
  if (!tokenRes.ok) throw new Error("OAuth token error: " + JSON.stringify(tokenData));
  return tokenData.access_token;
}

function serviceClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  return createClient(url, key, { auth: { persistSession: false } });
}

// FCM says this token will never work again (app uninstalled, garbage token, or token from another Firebase project).
function isDeadTokenError(status: number, body: string): string | null {
  if (status === 404 && /UNREGISTERED|NotRegistered/i.test(body)) return "UNREGISTERED";
  if (status === 400 && /registration token is not a valid FCM registration token/i.test(body)) return "INVALID_TOKEN";
  if (status === 403 && /SENDER_ID_MISMATCH/i.test(body)) return "SENDER_ID_MISMATCH";
  return null;
}

async function deactivateToken(token: string, reason: string) {
  try {
    const db = serviceClient();
    if (!db) return;
    const r1 = await db.from("vendor_fcm_tokens").update({ is_active: false, updated_at: new Date().toISOString() }).eq("fcm_token", token).select("id");
    const r2 = await db.from("device_tokens").update({ active: false, updated_at: new Date().toISOString() }).eq("fcm_token", token).select("id");
    console.warn(`Deactivated dead FCM token (${reason}): vendor_rows=${r1.data?.length ?? 0} device_rows=${r2.data?.length ?? 0}`);
  } catch (e) {
    console.error("deactivateToken failed:", e instanceof Error ? e.message : String(e));
  }
}

const jsonHeaders = { "Content-Type": "application/json" };

Deno.serve(async (req) => {
  try {
    // Only the database (auto_send_vendor_fcm_push / register_my_vendor_device_token) may call this.
    // They send x-push-secret from vault via internal_push_headers().
    const secret = req.headers.get("x-push-secret") ?? "";
    const db = serviceClient();
    if (!db) throw new Error("Server not configured");
    const { data: ok, error: vErr } = await db.rpc("verify_internal_push_secret", { p_secret: secret });
    if (vErr) console.error("verify_internal_push_secret failed:", vErr.message);
    if (ok !== true) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), { status: 401, headers: jsonHeaders });
    }

    const body = await req.json();
    const token = body.token;
    if (!token) throw new Error("token is required");

    const projectId = Deno.env.get("FIREBASE_VENDOR_PROJECT_ID");
    const clientEmail = Deno.env.get("FIREBASE_VENDOR_CLIENT_EMAIL");
    const privateKey = Deno.env.get("FIREBASE_VENDOR_PRIVATE_KEY");
    if (!projectId || !clientEmail || !privateKey) {
      throw new Error("Firebase vendor project secrets are not configured");
    }

    const accessToken = await getAccessToken(clientEmail, privateKey);

    const orderId = String(body.orderId ?? body.order_id ?? "");
    // Only a real delivery assignment carries an assignment id. Never substitute the order id.
    const rawAssignmentId = body.assignment_id ?? body.assignmentId;
    const assignmentId = rawAssignmentId === undefined || rawAssignmentId === null ? "" : String(rawAssignmentId);

    // DATA-ONLY message so the app's onMessageReceived() always runs (foreground, background, killed).
    const data: Record<string, string> = {
      orderId,
      order_id: orderId,
      title: String(body.title ?? "New Order"),
      message: String(body.message ?? "You have a new order"),
      full_screen: String(body.full_screen ?? "true"),
    };
    if (assignmentId !== "") {
      data.assignmentId = assignmentId;
      data.assignment_id = assignmentId;
    }
    const passthroughKeys = [
      "store_name", "store_address", "customer_address", "payment_mode",
      "total_amount", "delivery_fee", "pickup_distance", "drop_distance",
      "expires_at", "city_id", "status", "type",
      // customer order notifications (city_notification_templates): photo + event key
      "image_url", "event",
      // Quick Helper bookings and shop price quotes: the apps open the right screen from these
      "booking_id", "quote_id",
    ];
    for (const key of passthroughKeys) {
      if (body[key] !== undefined && body[key] !== null && body[key] !== "") {
        data[key] = String(body[key]);
      }
    }

    const fcmRes = await fetch(`https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`, {
      method: "POST",
      headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
      body: JSON.stringify({ message: { token, data, android: { priority: "high" } } }),
    });

    const fcmBody = await fcmRes.text();
    if (!fcmRes.ok) {
      console.error("FCM send failed:", fcmRes.status, fcmBody);
      const dead = isDeadTokenError(fcmRes.status, fcmBody);
      if (dead) await deactivateToken(String(token), dead);
      return new Response(JSON.stringify({ error: { http_code: 500, message: "FCM send failed: " + fcmBody }, token_deactivated: !!dead }),
        { status: 500, headers: jsonHeaders });
    }
    return new Response(JSON.stringify({ success: true, fcm_status: fcmRes.status }),
      { status: 200, headers: jsonHeaders });
  } catch (e) {
    console.error("send-fcm-vendor-native error:", e);
    return new Response(JSON.stringify({ error: { http_code: 500, message: e instanceof Error ? e.message : String(e) } }),
      { status: 500, headers: jsonHeaders });
  }
});

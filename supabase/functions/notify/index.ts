// Supabase Edge Function "notify": sends Firebase push notifications for material requests.
// Secrets needed (Edge Functions > Secrets): FCM_SERVICE_ACCOUNT (the whole Firebase key JSON) and PUSH_SECRET.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const sa = JSON.parse(Deno.env.get("FCM_SERVICE_ACCOUNT") ?? "{}");
const secret = Deno.env.get("PUSH_SECRET") ?? "";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

const b64u = (input: ArrayBuffer | string) => {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : new Uint8Array(input);
  let s = "";
  bytes.forEach((c) => (s += String.fromCharCode(c)));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

async function accessToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const head = b64u(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claim = b64u(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const pem = String(sa.private_key).replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${head}.${claim}`));
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${head}.${claim}.${b64u(sig)}`,
    }),
  });
  const j = await res.json();
  if (!j.access_token) throw new Error("Firebase sign-in failed: " + JSON.stringify(j));
  return j.access_token;
}

const areaLabel = (a: string) => (a === "centralize" ? "MH Centralize" : "MH Staging");

Deno.serve(async (req) => {
  if (!secret || req.headers.get("x-push-secret") !== secret) return new Response("forbidden", { status: 403 });
  const { op, order_id, area, status } = await req.json();

  const { data: order, error: oErr } = await db.from("orders").select("id,line,urgent,requested_by").eq("id", order_id).single();
  if (!order) return new Response("no order: " + (oErr?.message ?? "request " + order_id + " not found"));

  let users: string[] = [];
  let title = "";
  let body = "";
  if (op === "INSERT") {
    const role = area === "centralize" ? "centralize" : "store";
    const { data: staff, error: sErr } = await db.from("profiles").select("id").eq("role", role).eq("active", true).eq("approved", true);
    if (sErr) return new Response("profiles error: " + sErr.message);
    users = (staff ?? []).map((p) => p.id);
    const { count } = await db.from("order_items").select("id", { count: "exact", head: true })
      .eq("order_id", order_id).eq("area", area);
    title = `New request #${order.id}`;
    body = `${order.line} · ${count ?? 0} item${count === 1 ? "" : "s"}${order.urgent ? " · URGENT" : ""}`;
  } else if (status === "Picking" || status === "Delivered") {
    users = [order.requested_by];
    title = `Request #${order.id}`;
    body = `${areaLabel(area)} ${status === "Picking" ? "is picking your items" : "has delivered your items"}`;
  } else {
    return new Response("skip");
  }
  if (!users.length) return new Response("no users");

  const { data: devs, error: dErr } = await db.from("devices").select("token").in("user_id", users);
  if (dErr) return new Response("devices error: " + dErr.message);
  if (!devs?.length) return new Response("no devices");

  let at: string;
  try {
    at = await accessToken();
  } catch (e) {
    console.error(e);
    return new Response("auth error: " + String(e), { status: 500 });
  }
  const dead: string[] = [];
  const errors: string[] = [];
  let ok = 0;
  await Promise.all(devs.map(async (d) => {
    const r = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
      method: "POST",
      headers: { Authorization: `Bearer ${at}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        message: {
          token: d.token,
          notification: { title, body },
          android: { priority: "HIGH", notification: { channel_id: "orders2", sound: "alert" } },
        },
      }),
    });
    if (r.ok) {
      ok++;
    } else {
      const t = await r.text();
      console.error(r.status, t);
      errors.push(`${r.status} ${t.slice(0, 200)}`);
      if (r.status === 404) dead.push(d.token);
    }
  }));
  if (dead.length) await db.from("devices").delete().in("token", dead);
  return new Response(errors.length ? `sent ${ok}, failed ${errors.length}: ${errors[0]}` : `sent ${ok}`);
});

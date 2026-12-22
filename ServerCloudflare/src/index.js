import {
  enc, hmac, toHex, safeEqual, issueCard, verifyCard,
  signDeviceToken, verifyDeviceToken, randomId, normalizeCode,
} from "./crypto.js";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET,POST,PUT,OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type,Authorization,X-Admin-Token,If-None-Match",
  "Access-Control-Max-Age": "86400",
};

function json(data, status = 200, extra = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...CORS, ...extra },
  });
}

function error(status, code, message) {
  return json({ error: { code, message } }, status);
}

async function readJson(request) {
  try {
    return await request.json();
  } catch {
    return null;
  }
}

async function deviceIdFromCode(env, deviceCode) {
  const normalized = String(deviceCode).toUpperCase().replace(/[^A-Z0-9]/g, "");
  const digest = await hmac(env.TOKEN_SECRET, `device|${normalized}`);
  return `dev_${toHex(digest).slice(0, 24)}`;
}

async function requireDevice(request, env) {
  const auth = request.headers.get("Authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  return verifyDeviceToken(env.TOKEN_SECRET, token);
}

function requireAdmin(request, env) {
  const supplied = request.headers.get("X-Admin-Token") || "";
  return Boolean(env.ADMIN_TOKEN) && safeEqual(supplied, env.ADMIN_TOKEN);
}

async function activeEntitlement(env, deviceId) {
  const raw = await env.ENTITLEMENTS.get(deviceId);
  if (!raw) return null;
  const ent = JSON.parse(raw);
  const expired = Boolean(ent.expires_at) && Date.parse(ent.expires_at) <= Date.now();
  if (expired) {
    ent.status = "expired";
    ent.features = { authorized_catalog: false, location: false };
  }
  return ent;
}

function makeEntitlement(deviceId, orderId, plan, expiresAt) {
  return {
    device_id: deviceId,
    order_id: orderId,
    status: "active",
    plan,
    issued_at: new Date().toISOString(),
    expires_at: expiresAt,
    features: { authorized_catalog: true, location: true },
    server_time: new Date().toISOString(),
  };
}

async function handleApi(request, env, path) {
  const now = new Date().toISOString();

  if (path === "/config" && request.method === "GET") {
    const stored = await env.CONFIG.get("config");
    const base = stored ? JSON.parse(stored) : {};
    return json({
      api_version: env.API_VERSION || "1",
      catalog_url: "/api/v1/catalog",
      authorized_catalog_url: "/api/v1/catalog/authorized",
      min_client_version: "1.0.0",
      notice: "",
      ...base,
      server_time: now,
    });
  }

  if (path === "/device/register" && request.method === "POST") {
    const body = await readJson(request);
    if (!body || typeof body.device_code !== "string" || !/^[A-Za-z0-9-]{8,64}$/.test(body.device_code)) {
      return error(422, "INVALID_DEVICE_CODE", "device_code must be 8-64 chars of letters, digits or hyphen");
    }
    const deviceId = await deviceIdFromCode(env, body.device_code);
    const token = await signDeviceToken(env.TOKEN_SECRET, deviceId);
    const existing = await env.DEVICES.get(deviceId);
    const record = existing ? JSON.parse(existing) : {
      device_id: deviceId,
      created_at: now,
      last_seen_at: now,
      app_version: body.app_version || "",
    };
    record.last_seen_at = now;
    if (body.app_version) record.app_version = body.app_version;
    await env.DEVICES.put(deviceId, JSON.stringify(record));
    return json({ device_id: deviceId, device_token: token, registered_at: record.created_at });
  }

  if ((path === "/catalog" || path === "/catalog/authorized") && request.method === "GET") {
    if (path === "/catalog/authorized") {
      const deviceId = await requireDevice(request, env);
      if (!deviceId) return error(401, "UNAUTHORIZED", "valid device token required");
      const ent = await activeEntitlement(env, deviceId);
      if (!ent || ent.status !== "active") return error(403, "ENTITLEMENT_REQUIRED", "active card entitlement required");
    }
    const key = path === "/catalog" ? "public" : "authorized";
    const raw = await env.CATALOG.get(key);
    if (!raw) return error(404, "CATALOG_NOT_FOUND", "catalog not published");
    const catalog = JSON.parse(raw);
    const etag = `"${catalog.revision || "0"}"`;
    if (request.headers.get("If-None-Match") === etag) {
      return new Response(null, { status: 304, headers: { ETag: etag, ...CORS } });
    }
    return json(catalog, 200, { ETag: etag });
  }

  if (path === "/card/redeem" && request.method === "POST") {
    const deviceId = await requireDevice(request, env);
    if (!deviceId) return error(401, "UNAUTHORIZED", "valid device token required");
    const body = await readJson(request);
    if (!body || typeof body.card_code !== "string") return error(422, "INVALID_CARD", "card_code required");
    const parsed = await verifyCard(env.CARD_SECRET, body.card_code);
    if (!parsed) return error(422, "INVALID_CARD", "card code format or signature invalid");

    const card = await env.CARDS.get(parsed.code);
    if (!card) return error(422, "INVALID_CARD", "card does not exist");
    const rec = JSON.parse(card);
    if (rec.revoked) return error(410, "CARD_REVOKED", "card has been revoked");
    if (rec.used_by && rec.used_by !== deviceId) return error(409, "CARD_ALREADY_USED", "card is bound to another device");
    if (rec.used_by === deviceId) {
      const ent = await activeEntitlement(env, deviceId);
      if (ent && ent.status === "active" && ent.order_id === rec.order_id) return json(ent);
    }
    if (parsed.deviceCode) {
      const expected = await deviceIdFromCode(env, parsed.deviceCode);
      if (expected !== deviceId) return error(403, "DEVICE_MISMATCH", "card is bound to another device");
    }
    if (rec.expires_at && Date.parse(rec.expires_at) <= Date.now()) {
      return error(410, "CARD_EXPIRED", "card has expired");
    }
    if (parsed.expiresAt && Date.parse(parsed.expiresAt) <= Date.now()) {
      return error(410, "CARD_EXPIRED", "card has expired");
    }

    const orderId = rec.order_id || randomId("ord");
    const expiresAt = rec.expires_at || parsed.expiresAt || null;
    const plan = rec.plan || (expiresAt ? "timed" : "permanent");
    const ent = makeEntitlement(deviceId, orderId, plan, expiresAt);

    rec.used_by = deviceId;
    rec.order_id = orderId;
    rec.redeemed_at = now;
    await env.CARDS.put(parsed.code, JSON.stringify(rec));
    await env.ENTITLEMENTS.put(deviceId, JSON.stringify(ent));
    const order = {
      order_id: orderId,
      device_id: deviceId,
      card_code: parsed.code,
      plan,
      created_at: now,
      expires_at: expiresAt,
      status: "active",
    };
    await env.ORDERS.put(`${deviceId}:${orderId}`, JSON.stringify(order));
    return json(ent);
  }

  if (path === "/entitlement" && request.method === "GET") {
    const deviceId = await requireDevice(request, env);
    if (!deviceId) return error(401, "UNAUTHORIZED", "valid device token required");
    const ent = await activeEntitlement(env, deviceId);
    if (!ent) return error(404, "NOT_ACTIVATED", "no entitlement for this device");
    return json(ent);
  }

  if (path === "/order/recover" && request.method === "POST") {
    const deviceId = await requireDevice(request, env);
    if (!deviceId) return error(401, "UNAUTHORIZED", "valid device token required");
    const body = await readJson(request);
    if (!body || typeof body.order_id !== "string") return error(422, "INVALID_ORDER", "order_id required");
    const raw = await env.ORDERS.get(`${deviceId}:${body.order_id}`);
    if (!raw) return error(403, "ORDER_NOT_FOUND", "order does not belong to this device");
    const order = JSON.parse(raw);
    const ent = makeEntitlement(deviceId, order.order_id, order.plan, order.expires_at);
    await env.ENTITLEMENTS.put(deviceId, JSON.stringify(ent));
    return json(ent);
  }

  if (path === "/orders" && request.method === "GET") {
    const deviceId = await requireDevice(request, env);
    if (!deviceId) return error(401, "UNAUTHORIZED", "valid device token required");
    const list = await env.ORDERS.list({ prefix: `${deviceId}:`, limit: 100 });
    const orders = [];
    for (const k of list.keys) {
      const raw = await env.ORDERS.get(k.name);
      if (raw) orders.push(JSON.parse(raw));
    }
    orders.sort((a, b) => String(b.created_at).localeCompare(String(a.created_at)));
    return json({ orders });
  }

  return error(404, "NOT_FOUND", "endpoint not found");
}

async function handleAdmin(request, env, path) {
  if (!requireAdmin(request, env)) return error(401, "ADMIN_UNAUTHORIZED", "invalid admin token");

  if (path === "/admin/cards" && request.method === "POST") {
    const body = await readJson(request);
    const count = Math.min(Math.max(Number(body?.count) || 1, 1), 100);
    const cards = [];
    for (let i = 0; i < count; i++) {
      const code = await issueCard(env.CARD_SECRET, {
        days: body?.days ?? null,
        expires: body?.expires ?? null,
        deviceCode: body?.device_code ?? null,
      });
      const parsed = await verifyCard(env.CARD_SECRET, code);
      const record = {
        code,
        kind: parsed.kind,
        plan: body?.plan || (parsed.permanent ? "permanent" : "timed"),
        expires_at: parsed.expiresAt,
        device_code: parsed.deviceCode || null,
        used_by: null,
        order_id: null,
        revoked: false,
        created_at: new Date().toISOString(),
      };
      await env.CARDS.put(code, JSON.stringify(record));
      cards.push(code);
    }
    return json({ cards });
  }

  if (path === "/admin/config" && request.method === "PUT") {
    const body = await readJson(request);
    if (!body) return error(422, "INVALID_BODY", "JSON body required");
    await env.CONFIG.put("config", JSON.stringify(body));
    return json({ ok: true });
  }

  if ((path === "/admin/catalog/public" || path === "/admin/catalog/authorized") && request.method === "PUT") {
    const body = await readJson(request);
    if (!body || !Array.isArray(body.apps)) return error(422, "INVALID_CATALOG", "catalog must contain apps array");
    if (!body.revision) body.revision = new Date().toISOString();
    const key = path.endsWith("/public") ? "public" : "authorized";
    await env.CATALOG.put(key, JSON.stringify(body));
    return json({ ok: true, revision: body.revision });
  }

  if (path === "/admin/revoke" && request.method === "POST") {
    const body = await readJson(request);
    const code = normalizeCode(body?.card_code);
    const raw = await env.CARDS.get(code);
    if (!raw) return error(404, "CARD_NOT_FOUND", "card not found");
    const rec = JSON.parse(raw);
    rec.revoked = true;
    await env.CARDS.put(code, JSON.stringify(rec));
    return json({ ok: true, code });
  }

  return error(404, "NOT_FOUND", "admin endpoint not found");
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "");
    try {
      if (path.startsWith("/api/v1/")) return await handleApi(request, env, path.slice(7));
      if (path.startsWith("/admin/")) return await handleAdmin(request, env, path);
      if (path === "/health") return json({ ok: true, time: new Date().toISOString() });
      return error(404, "NOT_FOUND", "endpoint not found");
    } catch (e) {
      return error(500, "INTERNAL_ERROR", String(e?.message || e));
    }
  },
};

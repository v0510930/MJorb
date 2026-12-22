#!/usr/bin/env node
// Runs the Worker end-to-end against in-memory KV mocks (no Wrangler needed).
import worker from "../src/index.js";
import { issueCard, verifyCard } from "../src/crypto.js";
import fs from "node:fs";

function kv() {
  const m = new Map();
  return {
    get: async (k) => m.get(k) ?? null,
    put: async (k, v) => { m.set(k, v); },
    list: async ({ prefix = "" } = {}) => ({
      keys: [...m.keys()].filter((k) => k.startsWith(prefix)).map((name) => ({ name })),
    }),
  };
}

const env = {
  API_VERSION: "1",
  CARD_SECRET: "test-card-secret-0123456789abcdef",
  TOKEN_SECRET: "test-token-secret-0123456789abcdef",
  ADMIN_TOKEN: "test-admin-token",
  CONFIG: kv(), DEVICES: kv(), CARDS: kv(), ENTITLEMENTS: kv(), ORDERS: kv(), CATALOG: kv(),
};

const base = "https://example.workers.dev";
async function req(method, path, body, headers = {}) {
  const res = await worker.fetch(new Request(base + path, {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: body ? JSON.stringify(body) : undefined,
  }), env);
  const text = await res.text();
  let data;
  try { data = JSON.parse(text); } catch { data = text; }
  return { status: res.status, data, headers: res.headers };
}

function assert(cond, msg) {
  if (!cond) throw new Error("ASSERT FAILED: " + msg);
  console.log("  PASS:", msg);
}

console.log("1. card algorithm");
const bound = await issueCard(env.CARD_SECRET, { days: 30, deviceCode: "RLC-ABCD-EFGH-IJKL-MNOP" });
const parsed = await verifyCard(env.CARD_SECRET, bound);
assert(parsed && parsed.kind === "timed-device" && parsed.deviceCode === "RLCABCDEFGHIJKLMNOP", "device-bound card signs and verifies with hyphens normalized");
const tampered = await verifyCard(env.CARD_SECRET, bound.replace(/.$/, "A"));
assert(tampered === null, "tampered device-bound card rejected");

console.log("2. bootstrap");
const health = await req("GET", "/health");
assert(health.status === 200 && health.data.ok, "health");
const cfg = await req("PUT", "/admin/config", JSON.parse(fs.readFileSync(new URL("../config.example.json", import.meta.url), "utf8")), { "X-Admin-Token": env.ADMIN_TOKEN });
assert(cfg.status === 200, "admin config publish");
const c = await req("GET", "/api/v1/config");
assert(c.status === 200 && c.data.api_version === "1", "config fetch");
const pub = JSON.parse(fs.readFileSync(new URL("../catalog-public.example.json", import.meta.url), "utf8"));
const auth = JSON.parse(fs.readFileSync(new URL("../catalog-authorized.example.json", import.meta.url), "utf8"));
assert((await req("PUT", "/admin/catalog/public", pub, { "X-Admin-Token": env.ADMIN_TOKEN })).status === 200, "publish public catalog");
assert((await req("PUT", "/admin/catalog/authorized", auth, { "X-Admin-Token": env.ADMIN_TOKEN })).status === 200, "publish authorized catalog");

console.log("3. device register");
const dev = await req("POST", "/api/v1/device/register", { device_code: "RLC-ABCD-EFGH-IJKL-MNOP", app_version: "1.0.0" });
assert(dev.status === 200 && dev.data.device_token && dev.data.device_id.startsWith("dev_"), "device registered");
const authHeader = { Authorization: `Bearer ${dev.data.device_token}` };
assert((await req("GET", "/api/v1/catalog/authorized", null, authHeader)).status === 403, "authorized catalog blocked before redemption");
assert((await req("GET", "/api/v1/entitlement", null, authHeader)).status === 404, "no entitlement before redemption");

console.log("4. card issuance and redemption");
const issued = await req("POST", "/admin/cards", { count: 1, days: 30 }, { "X-Admin-Token": env.ADMIN_TOKEN });
assert(issued.status === 200 && issued.data.cards.length === 1, "issue timed voucher");
const code = issued.data.cards[0];
const redeem = await req("POST", "/api/v1/card/redeem", { card_code: code }, authHeader);
assert(redeem.status === 200 && redeem.data.features.location === true, "redeem grants location + authorized catalog");
const ent = await req("GET", "/api/v1/entitlement", null, authHeader);
assert(ent.status === 200 && ent.data.status === "active", "entitlement active");
const cat = await req("GET", "/api/v1/catalog/authorized", null, authHeader);
assert(cat.status === 200 && cat.data.apps.length === 1, "authorized catalog accessible");
const etag = cat.headers.get("ETag");
assert((await req("GET", "/api/v1/catalog/authorized", null, { ...authHeader, "If-None-Match": etag })).status === 304, "ETag cache returns 304");

console.log("5. device binding & recovery");
const dev2 = await req("POST", "/api/v1/device/register", { device_code: "RLC-ZZZZ-YYYY-XXXX-WWWW" });
const h2 = { Authorization: `Bearer ${dev2.data.device_token}` };
assert((await req("POST", "/api/v1/card/redeem", { card_code: code }, h2)).status === 409, "used card cannot be redeemed on another device");
const orders = await req("GET", "/api/v1/orders", null, authHeader);
assert(orders.status === 200 && orders.data.orders.length === 1, "order history");
const orderId = orders.data.orders[0].order_id;
assert((await req("POST", "/api/v1/order/recover", { order_id: orderId }, authHeader)).status === 200, "order recovery");
assert((await req("POST", "/admin/revoke", { card_code: code }, { "X-Admin-Token": env.ADMIN_TOKEN })).status === 200, "admin revoke");
assert((await req("GET", "/api/v1/entitlement", null, authHeader)).status === 200, "existing entitlement unaffected by card revoke");

console.log("ALL TESTS PASSED");

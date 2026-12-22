#!/usr/bin/env node
// Usage:
//   ADMIN_TOKEN=xxx BASE_URL=https://seal-custom-api.<subdomain>.workers.dev node scripts/admin.mjs <command> [args]
// Commands:
//   health
//   cards <count> [days|perm|YYYYMMDD] [device_code]
//   config <config.json>
//   catalog public|catalog.json
//   catalog authorized|authorized.json
//   revoke <card_code>

const base = (process.env.BASE_URL || "http://127.0.0.1:8787").replace(/\/+$/, "");
const token = process.env.ADMIN_TOKEN || "";
const [cmd, ...args] = process.argv.slice(2);

async function call(method, path, body) {
  const res = await fetch(base + path, {
    method,
    headers: {
      "X-Admin-Token": token,
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let data;
  try { data = JSON.parse(text); } catch { data = text; }
  if (!res.ok) throw new Error(`${res.status} ${JSON.stringify(data)}`);
  return data;
}

const fs = await import("node:fs");

try {
  if (cmd === "health") {
    console.log(JSON.stringify(await call("GET", "/health"), null, 2));
  } else if (cmd === "cards") {
    const count = Number(args[0] || 1);
    const term = args[1] || "30d";
    const payload = { count };
    if (/^\d+d$/.test(term)) payload.days = Number(term.slice(0, -1));
    else if (term === "perm" || term === "permanent") payload.days = null;
    else if (/^\d{8}$/.test(term)) payload.expires = term;
    else throw new Error("term must be 30d / perm / YYYYMMDD");
    if (args[2]) payload.device_code = args[2];
    console.log(JSON.stringify(await call("POST", "/admin/cards", payload), null, 2));
  } else if (cmd === "config") {
    const body = JSON.parse(fs.readFileSync(args[0], "utf8"));
    console.log(JSON.stringify(await call("PUT", "/admin/config", body), null, 2));
  } else if (cmd === "catalog") {
    const which = args[0] === "authorized" ? "authorized" : "public";
    const body = JSON.parse(fs.readFileSync(args[1], "utf8"));
    console.log(JSON.stringify(await call("PUT", `/admin/catalog/${which}`, body), null, 2));
  } else if (cmd === "revoke") {
    console.log(JSON.stringify(await call("POST", "/admin/revoke", { card_code: args[0] }), null, 2));
  } else {
    console.error("unknown command");
    process.exitCode = 1;
  }
} catch (e) {
  console.error("ERROR:", e.message);
  process.exitCode = 1;
}

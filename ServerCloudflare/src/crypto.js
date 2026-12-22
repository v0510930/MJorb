const BASE32_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

const enc = new TextEncoder();
const dec = new TextDecoder();

function toHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

function fromHex(hex) {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function toBase64Url(bytes) {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function fromBase64Url(str) {
  const pad = str.replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(pad + "=".repeat((4 - (pad.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

function base32(bytes) {
  let bits = 0;
  let value = 0;
  let out = "";
  for (const b of bytes) {
    value = (value << 8) | b;
    bits += 8;
    while (bits >= 5) {
      out += BASE32_ALPHABET[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += BASE32_ALPHABET[(value << (5 - bits)) & 31];
  return out;
}

async function hmac(secret, message) {
  const key = await crypto.subtle.importKey(
    "raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(message)));
}

function safeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function signCard(secret, payload) {
  return base32((await hmac(secret, payload)).slice(0, 10));
}

function yyyymmdd(date) {
  return date.toISOString().slice(0, 10).replace(/-/g, "");
}

function parseYyyymmdd(stamp) {
  if (!/^\d{8}$/.test(stamp)) return null;
  const y = Number(stamp.slice(0, 4));
  const m = Number(stamp.slice(4, 6));
  const d = Number(stamp.slice(6, 8));
  const dt = new Date(Date.UTC(y, m - 1, d, 23, 59, 59, 999));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 || dt.getUTCDate() !== d) return null;
  return dt;
}

function normalizeCode(input) {
  return String(input || "").toUpperCase().replace(/[^A-Z0-9-]/g, "");
}

// Card kinds:
//   SC-<SIG>                       permanent universal voucher
//   SC2-<YYYYMMDD>-<SIG>           timed universal voucher
//   SC2D-<YYYYMMDD>-<DEVICE>-<SIG> timed device-bound voucher
async function issueCard(secret, { days = null, expires = null, deviceCode = null } = {}) {
  const serial = toHex(crypto.getRandomValues(new Uint8Array(4))).toUpperCase();
  if (days === null && expires === null && !deviceCode) {
    const sig = await signCard(secret, `SC|${serial}`);
    return `SC-${sig}`;
  }
  let stamp;
  if (expires) {
    stamp = String(expires).replace(/-/g, "");
    if (!parseYyyymmdd(stamp)) throw new Error("invalid expires date");
  } else {
    const d = new Date(Date.now() + (Number(days) || 30) * 86400000);
    stamp = yyyymmdd(d);
  }
  if (deviceCode) {
    const safeDevice = String(deviceCode).toUpperCase().replace(/[^A-Z0-9]/g, "");
    const sig = await signCard(secret, `SC2D|${safeDevice}|${stamp}`);
    return `SC2D-${stamp}-${safeDevice}-${sig}`;
  }
  const sig = await signCard(secret, `SC2|${stamp}|${serial}`);
  return `SC2-${stamp}-${sig}`;
}

async function verifyCard(secret, rawInput) {
  const code = normalizeCode(rawInput);
  if (code.startsWith("SC2D-")) {
    const parts = code.split("-");
    if (parts.length !== 4) return null;
    const [, stamp, deviceCode, sig] = parts;
    const expiry = parseYyyymmdd(stamp);
    if (!expiry) return null;
    const expect = await signCard(secret, `SC2D|${deviceCode}|${stamp}`);
    if (!safeEqual(sig, expect)) return null;
    return { code, kind: "timed-device", deviceCode, expiresAt: expiry.toISOString(), permanent: false };
  }
  if (code.startsWith("SC2-")) {
    const parts = code.split("-");
    if (parts.length !== 3) return null;
    const [, stamp, sig] = parts;
    if (!/^[A-Z2-7]{16}$/.test(sig)) return null;
    const expiry = parseYyyymmdd(stamp);
    if (!expiry) return null;
    // Universal vouchers are verified by KV record existence + HMAC in the admin
    // issuance step; redemption additionally checks unused state and expiry.
    return { code, kind: "timed-voucher", expiresAt: expiry.toISOString(), permanent: false };
  }
  if (code.startsWith("SC-")) {
    return { code, kind: "permanent-voucher", permanent: true, expiresAt: null };
  }
  return null;
}

async function signDeviceToken(secret, deviceId) {
  const payload = toBase64Url(enc.encode(JSON.stringify({ d: deviceId, i: Date.now() })));
  const sig = toBase64Url(await hmac(secret, payload));
  return `${payload}.${sig}`;
}

async function verifyDeviceToken(secret, token) {
  const parts = String(token || "").split(".");
  if (parts.length !== 2) return null;
  const expect = toBase64Url(await hmac(secret, parts[0]));
  if (!safeEqual(parts[1], expect)) return null;
  try {
    const data = JSON.parse(dec.decode(fromBase64Url(parts[0])));
    return data && typeof data.d === "string" ? data.d : null;
  } catch {
    return null;
  }
}

function randomId(prefix) {
  return `${prefix}_${toHex(crypto.getRandomValues(new Uint8Array(12)))}`;
}

export {
  enc, dec, toHex, fromHex, toBase64Url, fromBase64Url, base32, hmac, safeEqual,
  issueCard, verifyCard, signDeviceToken, verifyDeviceToken, randomId, normalizeCode,
};

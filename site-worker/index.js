const MAX_BODY_BYTES = 4096;
const MAX_EMAIL_LENGTH = 254;
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const ALLOWED_SOURCES = new Set(["hero", "closing", "pro", "site"]);

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}

async function readBoundedText(request, maxBytes) {
  const contentLength = request.headers.get("content-length");
  if (contentLength !== null) {
    const parsed = Number(contentLength);
    if (Number.isFinite(parsed) && parsed > maxBytes) {
      return { tooLarge: true, text: "" };
    }
  }

  if (!request.body) {
    return { tooLarge: false, text: "" };
  }

  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;

  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      return { tooLarge: true, text: "" };
    }
    chunks.push(value);
  }

  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return { tooLarge: false, text: new TextDecoder().decode(merged) };
}

async function handleWaitlist(request, env) {
  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: {
        Allow: "POST, OPTIONS",
        "Cache-Control": "no-store",
      },
    });
  }

  if (request.method !== "POST") {
    return jsonResponse(
      { ok: false, error: "Method not allowed" },
      405,
      { Allow: "POST, OPTIONS" }
    );
  }

  const bodyResult = await readBoundedText(request, MAX_BODY_BYTES);
  if (bodyResult.tooLarge) {
    return jsonResponse({ ok: false, error: "Request body too large." }, 413);
  }

  let data;
  try {
    data = JSON.parse(bodyResult.text);
  } catch {
    return jsonResponse({ ok: false, error: "Invalid JSON payload." }, 400);
  }

  if (!data || typeof data !== "object") {
    return jsonResponse({ ok: false, error: "Invalid request payload." }, 400);
  }

  if (typeof data.website === "string" && data.website.trim().length > 0) {
    console.log(JSON.stringify({ event: "waitlist_honeypot" }));
    return jsonResponse({ ok: true, alreadyRegistered: false }, 200);
  }

  const rawEmail = typeof data.email === "string" ? data.email.trim().toLowerCase() : "";
  if (!rawEmail || rawEmail.length > MAX_EMAIL_LENGTH || !EMAIL_RE.test(rawEmail)) {
    return jsonResponse({ ok: false, error: "Please enter a valid email address." }, 400);
  }

  const rawSource = typeof data.source === "string" ? data.source.trim().toLowerCase() : "site";
  const source = ALLOWED_SOURCES.has(rawSource) ? rawSource : "site";

  if (!env.WAITLIST_DB) {
    console.log(JSON.stringify({ event: "waitlist_preview_disabled", source }));
    return jsonResponse(
      { ok: false, error: "Waitlist is disabled in preview deployments." },
      503
    );
  }

  try {
    const res = await env.WAITLIST_DB.prepare(
      "INSERT OR IGNORE INTO waitlist (email, source) VALUES (?, ?)"
    )
      .bind(rawEmail, source)
      .run();

    const duplicate = (res.meta?.changes ?? 0) === 0;
    console.log(JSON.stringify({ event: "waitlist_signup", source, duplicate }));
    return jsonResponse({ ok: true, alreadyRegistered: duplicate }, 200);
  } catch (err) {
    console.error(
      JSON.stringify({
        event: "waitlist_db_error",
        source,
        message: err instanceof Error ? err.message : String(err),
      })
    );
    return jsonResponse(
      { ok: false, error: "Could not save your email right now. Please try again." },
      500
    );
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/api/waitlist") {
      return handleWaitlist(request, env);
    }
    return env.ASSETS.fetch(request);
  },
};

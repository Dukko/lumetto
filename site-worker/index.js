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

function parseByteRange(rangeHeader, totalSize) {
  if (!rangeHeader || !Number.isFinite(totalSize) || totalSize <= 0) {
    return null;
  }
  const trimmed = rangeHeader.trim();
  if (!/^bytes=/i.test(trimmed) || trimmed.includes(",")) {
    return null;
  }
  const match = /^bytes=(\d*)-(\d*)$/i.exec(trimmed);
  if (!match) {
    return null;
  }
  const [, rawStart, rawEnd] = match;
  if (rawStart === "" && rawEnd === "") {
    return { unsatisfiable: true };
  }
  if (rawStart === "") {
    const suffix = Number(rawEnd);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) {
      return { unsatisfiable: true };
    }
    return { start: Math.max(0, totalSize - suffix), end: totalSize - 1 };
  }
  const start = Number(rawStart);
  if (!Number.isSafeInteger(start) || start >= totalSize) {
    return { unsatisfiable: true };
  }
  if (rawEnd === "") {
    return { start, end: totalSize - 1 };
  }
  const end = Number(rawEnd);
  if (!Number.isSafeInteger(end) || end < start) {
    return { unsatisfiable: true };
  }
  return { start, end: Math.min(end, totalSize - 1) };
}

function sliceReadableStream(body, start, end) {
  const reader = body.getReader();
  let pos = 0;
  let doneUpstream = false;

  return new ReadableStream({
    async pull(controller) {
      while (!doneUpstream) {
        const { done, value } = await reader.read();
        if (done) {
          doneUpstream = true;
          controller.close();
          return;
        }
        const chunk = value instanceof Uint8Array ? value : new Uint8Array(value);
        const chunkStart = pos;
        const chunkEnd = pos + chunk.byteLength - 1;
        pos += chunk.byteLength;

        if (chunkEnd < start) {
          continue;
        }

        const sliceStart = Math.max(0, start - chunkStart);
        const sliceEnd = Math.min(chunk.byteLength, end - chunkStart + 1);
        if (sliceEnd > sliceStart) {
          controller.enqueue(chunk.subarray(sliceStart, sliceEnd));
        }

        if (pos > end) {
          doneUpstream = true;
          reader.cancel().catch(() => {});
          controller.close();
        }
        return;
      }
    },
    cancel(reason) {
      doneUpstream = true;
      return reader.cancel(reason).catch(() => {});
    },
  });
}

function matchesIfNoneMatch(headerVal, etag) {
  if (!headerVal || !etag) return false;
  const normalized = etag.replace(/^W\//, "");
  return headerVal.split(",").some((token) => {
    const t = token.trim();
    return t === "*" || t === etag || t.replace(/^W\//, "") === normalized;
  });
}

async function handleVideoAsset(request, env) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method Not Allowed", {
      status: 405,
      headers: { Allow: "GET, HEAD" },
    });
  }

  // Strip Range so env.ASSETS returns 200 with full Content-Length and ETag.
  const assetRes = await env.ASSETS.fetch(new Request(request.url, { method: "GET" }));
  if (!assetRes.ok) {
    return assetRes;
  }

  const headers = new Headers();
  headers.set("Content-Type", "video/mp4");
  headers.set("Accept-Ranges", "bytes");
  headers.set("Cache-Control", "public, max-age=86400");
  const etag = assetRes.headers.get("etag");
  if (etag) {
    headers.set("ETag", etag);
  }

  const rawLen = assetRes.headers.get("content-length");
  const totalSize = rawLen !== null ? Number(rawLen) : NaN;
  const hasKnownSize = Number.isSafeInteger(totalSize) && totalSize > 0;

  if (request.method === "HEAD") {
    await assetRes.body?.cancel().catch(() => {});
    if (hasKnownSize) {
      headers.set("Content-Length", String(totalSize));
    }
    return new Response(null, { status: 200, headers });
  }

  const ifRange = request.headers.get("if-range");
  const ignoreRange = Boolean(ifRange && (!etag || ifRange.trim() !== etag));
  const rangeHeader = ignoreRange ? null : request.headers.get("range");

  if (!rangeHeader) {
    if (matchesIfNoneMatch(request.headers.get("if-none-match"), etag)) {
      await assetRes.body?.cancel().catch(() => {});
      return new Response(null, { status: 304, headers });
    }
    if (hasKnownSize) {
      headers.set("Content-Length", String(totalSize));
    }
    return new Response(assetRes.body, { status: 200, headers });
  }

  if (hasKnownSize && assetRes.body) {
    const parsed = parseByteRange(rangeHeader, totalSize);
    if (parsed === null) {
      headers.set("Content-Length", String(totalSize));
      return new Response(assetRes.body, { status: 200, headers });
    }
    if (parsed.unsatisfiable) {
      await assetRes.body.cancel().catch(() => {});
      headers.set("Content-Range", `bytes */${totalSize}`);
      return new Response("Range Not Satisfiable", { status: 416, headers });
    }
    const { start, end } = parsed;
    headers.set("Content-Range", `bytes ${start}-${end}/${totalSize}`);
    headers.set("Content-Length", String(end - start + 1));
    return new Response(sliceReadableStream(assetRes.body, start, end), {
      status: 206,
      headers,
    });
  }

  // Fallback when Content-Length is omitted by upstream.
  const bytes = new Uint8Array(await assetRes.arrayBuffer());
  const parsed = parseByteRange(rangeHeader, bytes.byteLength);
  if (parsed === null) {
    headers.set("Content-Length", String(bytes.byteLength));
    return new Response(bytes, { status: 200, headers });
  }
  if (parsed.unsatisfiable) {
    headers.set("Content-Range", `bytes */${bytes.byteLength}`);
    return new Response("Range Not Satisfiable", { status: 416, headers });
  }
  const { start, end } = parsed;
  headers.set("Content-Range", `bytes ${start}-${end}/${bytes.byteLength}`);
  headers.set("Content-Length", String(end - start + 1));
  return new Response(bytes.subarray(start, end + 1), { status: 206, headers });
}

async function handleVttAsset(request, env) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method Not Allowed", {
      status: 405,
      headers: { Allow: "GET, HEAD" },
    });
  }

  const assetRes = await env.ASSETS.fetch(new Request(request.url, { method: "GET" }));
  if (!assetRes.ok) {
    return assetRes;
  }

  const headers = new Headers();
  headers.set("Content-Type", "text/vtt; charset=utf-8");
  headers.set("Cache-Control", "public, max-age=3600");
  const etag = assetRes.headers.get("etag");
  if (etag) {
    headers.set("ETag", etag);
  }

  if (request.method === "HEAD") {
    await assetRes.body?.cancel().catch(() => {});
    return new Response(null, { status: 200, headers });
  }
  return new Response(assetRes.body, { status: 200, headers });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/api/waitlist") {
      return handleWaitlist(request, env);
    }
    if (url.pathname.startsWith("/assets/") && url.pathname.endsWith(".mp4")) {
      return handleVideoAsset(request, env);
    }
    if (url.pathname.startsWith("/assets/") && url.pathname.endsWith(".vtt")) {
      return handleVttAsset(request, env);
    }
    return env.ASSETS.fetch(request);
  },
};

// Server-side proxy for the community-maintained Freefireapi service.
export default async function handler(req, res) {
  res.setHeader("Cache-Control", "no-store, private, max-age=0");
  res.setHeader("Pragma", "no-cache");
  res.setHeader("X-Content-Type-Options", "nosniff");

  if (req.method !== "GET") {
    res.setHeader("Allow", "GET");
    return res.status(405).json({ ok: false, code: "METHOD_NOT_ALLOWED", message: "Use GET for profile lookup." });
  }

  const uid = String(req.query?.uid || "").trim();
  const requestedRegion = String(req.query?.region || "IND").trim().toUpperCase();
  const supportedRegions = new Set(["IND", "BD", "SG", "ID", "TH", "VN", "TW", "BR", "US", "SAC", "NA", "RU", "ME", "PK", "CIS", "EUROPE"]);
  if (!/^[0-9]{5,15}$/.test(uid)) {
    return res.status(400).json({ ok: false, code: "INVALID_UID", message: "Enter a 5–15 digit Free Fire UID." });
  }
  if (!supportedRegions.has(requestedRegion)) {
    return res.status(400).json({ ok: false, code: "INVALID_REGION", message: "Unsupported Free Fire region." });
  }

  const endpoint = new URL("https://api2.nftoken.info/get");
  endpoint.searchParams.set("uid", uid);
  endpoint.searchParams.set("region", requestedRegion);

  try {
    const upstream = await fetch(endpoint.toString(), {
      method: "GET",
      headers: { "Accept": "application/json", "User-Agent": "ScrimHub/1.0" },
      cache: "no-store",
      signal: AbortSignal.timeout(12000)
    });
    let body;
    try { body = await upstream.json(); }
    catch {
      return res.status(502).json({ ok: false, code: "UPSTREAM_INVALID_RESPONSE", message: "The profile provider returned an unreadable response. Try again later." });
    }

    const account = body?.AccountInfo;
    if (!upstream.ok || !account || !account.AccountName) {
      const providerCode = String(body?.code || body?.error_code || "UPSTREAM_UNAVAILABLE");
      const message = String(body?.error || body?.message || "The Free Fire profile provider could not complete this lookup.");
      return res.status(upstream.status >= 500 ? 503 : 502).json({
        ok: false,
        code: providerCode,
        message: message.slice(0, 240),
        retryable: upstream.status >= 500
      });
    }

    const guild = body?.GuildInfo || {};
    return res.status(200).json({
      ok: true,
      provider: "ravi252/Freefireapi (api2.nftoken.info)",
      profile: {
        uid,
        nickname: String(account.AccountName).slice(0, 40),
        level: Number.isFinite(Number(account.AccountLevel)) ? Number(account.AccountLevel) : null,
        region: String(account.AccountRegion || requestedRegion).toUpperCase(),
        guild: String(guild.GuildName || "").slice(0, 60),
        brRankPoints: Number.isFinite(Number(account.BrRankPoint)) ? Number(account.BrRankPoint) : null,
        csRankPoints: Number.isFinite(Number(account.CsRankPoint)) ? Number(account.CsRankPoint) : null,
        likes: Number.isFinite(Number(account.AccountLikes)) ? Number(account.AccountLikes) : null
      }
    });
  } catch (error) {
    const timeout = error?.name === "TimeoutError" || error?.name === "AbortError";
    return res.status(503).json({
      ok: false,
      code: timeout ? "UPSTREAM_TIMEOUT" : "UPSTREAM_NETWORK_ERROR",
      message: timeout ? "The profile provider took too long to respond. Try again later." : "The profile provider is temporarily unreachable. You can enter the IGN manually.",
      retryable: true
    });
  }
}

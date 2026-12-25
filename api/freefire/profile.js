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
  const region = String(req.query?.region || "IND").trim().toUpperCase();
  const supportedRegions = new Set(["IND", "BD", "SG", "ID", "TH", "VN", "TW", "BR", "US", "SAC", "NA", "RU", "ME", "PK", "CIS", "EUROPE"]);
  if (!/^[0-9]{5,15}$/.test(uid)) {
    return res.status(400).json({ ok: false, code: "INVALID_UID", message: "Enter a 5–15 digit Free Fire UID." });
  }
  if (!supportedRegions.has(region)) {
    return res.status(400).json({ ok: false, code: "INVALID_REGION", message: "Unsupported Free Fire region." });
  }

  const endpoints = [
    new URL("https://api2.nftoken.info/get"),
    new URL("https://api2.nftoken.info/player-info")
  ];
  endpoints[0].searchParams.set("uid", uid);
  endpoints[0].searchParams.set("region", region);
  endpoints[1].searchParams.set("uid", uid);

  let lastFailure = null;
  for (const endpoint of endpoints) {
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
        lastFailure = { code: "UPSTREAM_INVALID_RESPONSE", message: "The profile provider returned an unreadable response." };
        continue;
      }

      const account = body?.AccountInfo;
      if (upstream.ok && account?.AccountName) {
        const guild = body?.GuildInfo || {};
        return res.status(200).json({
          ok: true,
          provider: "ravi252/Freefireapi (api2.nftoken.info)",
          profile: {
            uid,
            nickname: String(account.AccountName).slice(0, 40),
            level: Number.isFinite(Number(account.AccountLevel)) ? Number(account.AccountLevel) : null,
            region: String(account.AccountRegion || region).toUpperCase(),
            guild: String(guild.GuildName || "").slice(0, 60),
            brRankPoints: Number.isFinite(Number(account.BrRankPoint)) ? Number(account.BrRankPoint) : null,
            csRankPoints: Number.isFinite(Number(account.CsRankPoint)) ? Number(account.CsRankPoint) : null,
            likes: Number.isFinite(Number(account.AccountLikes)) ? Number(account.AccountLikes) : null
          }
        });
      }
      lastFailure = {
        code: String(body?.code || body?.error_code || "UPSTREAM_UNAVAILABLE"),
        message: String(body?.error || body?.message || "The Free Fire profile provider could not complete this lookup.").slice(0, 240),
        retryable: upstream.status >= 500
      };
    } catch (error) {
      const timeout = error?.name === "TimeoutError" || error?.name === "AbortError";
      lastFailure = {
        code: timeout ? "UPSTREAM_TIMEOUT" : "UPSTREAM_NETWORK_ERROR",
        message: timeout ? "The profile provider took too long to respond." : "The profile provider is temporarily unreachable.",
        retryable: true
      };
    }
  }

  return res.status(503).json({
    ok: false,
    code: lastFailure?.code || "UPSTREAM_UNAVAILABLE",
    message: (lastFailure?.message || "The profile provider is temporarily unavailable.") + " You can still enter the IGN manually.",
    retryable: true
  });
}

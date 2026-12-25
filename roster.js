import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";

const supabase = createClient(
  "https://uzzrgwpagrcwspfbabnj.supabase.co",
  "sb_publishable_RxIR32A0kSyDvL9YNSzRCg_wguphfZX"
);
const $ = id => document.getElementById(id);
const escapeHtml = value => String(value ?? "").replace(/[&<>"']/g, ch => ({
  "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"
}[ch]));
const modeSize = mode => mode === "BR Solo" ? 1 : mode === "BR Duo" ? 2 : 4;
const norm = value => String(value || "").toLocaleLowerCase().normalize("NFKD")
  .replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9]/g, "");

async function signedInUser() {
  const { data } = await supabase.auth.getSession();
  return data?.session?.user || null;
}

window.openJoin = async function(scrimId) {
  const user = await signedInUser();
  if (!user) { window.openAuth?.(); return; }

  const { data: scrim, error } = await supabase.from("scrims")
    .select("id,title,mode,status,starts_at,check_in_closes_at")
    .eq("id", scrimId).maybeSingle();
  if (error || !scrim || scrim.status !== "open" ||
      new Date(scrim.starts_at).getTime() <= Date.now() ||
      (scrim.check_in_closes_at && new Date(scrim.check_in_closes_at).getTime() <= Date.now())) {
    window.toast?.("This scrim is no longer accepting registrations.");
    return;
  }

  const count = modeSize(scrim.mode);
  const rows = Array.from({length:count}, (_, index) => `
    <div class="panel" style="padding:13px;margin:10px 0">
      <b>Player ${index + 1}${index === 0 ? " · Captain's roster entry" : ""}</b>
      <div class="field"><label>In-game name</label>
        <input id="player-name-${index}" name="player_name_${index}" required minlength="2" maxlength="40" autocomplete="off">
      </div>
      <div class="field"><label>Free Fire UID</label>
        <input id="player-uid-${index}" name="player_uid_${index}" required inputmode="numeric" pattern="[0-9]{5,15}" maxlength="15" autocomplete="off">
        <button type="button" class="secondary" style="margin-top:8px" onclick="lookupFreeFireProfile(${index})">Look up Free Fire profile</button>
        <div id="player-lookup-${index}" class="small muted" role="status" aria-live="polite" style="margin-top:7px">Optional profile lookup · India region (IND)</div>
      </div>
    </div>`).join("");

  window.showModal("Register roster · " + scrim.title, `
    <div class="notice"><b>Optional Free Fire profile lookup</b><br>Use the lookup button after entering each UID to preview the returned IGN, level, region and guild. This uses an unofficial third-party service and may be unavailable. Profile data can be outdated and does not prove account ownership or ban status. Organisers must still compare the roster with the in-game lobby. Solo requires 1 player, Duo 2, and Squad 4.</div>
    <div class="field"><label>Squad / entry name</label>
      <input name="team" required minlength="2" maxlength="40" autocomplete="off">
    </div>
    ${rows}
    <div class="small muted">One captain account submits the complete roster. This is one team registration and uses one team slot.</div>
  `, "Submit complete roster");

  $("scrimForm").onsubmit = async event => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const players = Array.from({length:count}, (_, index) => ({
      in_game_name: String(form.get("player_name_" + index) || "").trim(),
      player_uid: String(form.get("player_uid_" + index) || "").trim()
    }));
    if (players.some(player => player.in_game_name.length < 2 ||
        player.in_game_name.length > 40 || !/^[0-9]{5,15}$/.test(player.player_uid))) {
      window.toast?.("Check every player name and 5–15 digit UID.");
      return;
    }
    if (new Set(players.map(player => player.player_uid)).size !== players.length) {
      window.toast?.("Each player must have a different UID.");
      return;
    }
    const { error: submitError } = await supabase.rpc("register_scrim_roster", {
      p_scrim_id: scrimId,
      p_team_name: String(form.get("team") || "").trim(),
      p_players: players
    });
    if (submitError) {
      window.toast?.(submitError.message || "Roster registration failed.");
      return;
    }
    window.closeModal?.();
    window.toast?.("Roster submitted. UID identity is awaiting manual lobby review; one team slot used.");
    window.render?.();
    window.switchView?.("registrations");
  };
};

window.lookupFreeFireProfile = async function(index) {
  const uidField = $("player-uid-" + index);
  const nameField = $("player-name-" + index);
  const output = $("player-lookup-" + index);
  const uid = String(uidField?.value || "").trim();
  if (!/^[0-9]{5,15}$/.test(uid)) {
    if (output) output.textContent = "Enter a valid 5–15 digit UID first.";
    uidField?.focus();
    return;
  }
  const button = output?.previousElementSibling;
  if (button) { button.disabled = true; button.textContent = "Looking up…"; }
  if (output) output.textContent = "Contacting the profile provider…";
  try {
    const response = await fetch("/api/freefire/profile?uid=" + encodeURIComponent(uid) + "&region=IND", {
      method: "GET",
      headers: { "Accept": "application/json" },
      cache: "no-store"
    });
    let payload;
    try { payload = await response.json(); }
    catch { throw new Error("The profile provider returned an unreadable response."); }
    if (!response.ok || !payload?.ok || !payload?.profile) {
      throw new Error(payload?.message || payload?.error || "Profile lookup is temporarily unavailable.");
    }
    const profile = payload.profile;
    if (String(profile.uid) !== uid || !profile.nickname) {
      throw new Error("The provider response did not contain a matching player profile.");
    }
    nameField.value = String(profile.nickname).slice(0, 40);
    const details = [
      "IGN: " + profile.nickname,
      "Level: " + (profile.level ?? "Not provided"),
      "Region: " + (profile.region || "Not provided"),
      "Guild: " + (profile.guild || "No guild / not provided")
    ];
    if (profile.brRankPoints != null) details.push("BR points: " + profile.brRankPoints);
    output.textContent = "Profile loaded. Confirm the IGN in-game before submitting. " + details.join(" · ");
    output.classList.remove("muted");
  } catch (error) {
    if (output) {
      output.textContent = (error?.message || "Profile lookup failed.") +
        " You can still enter the IGN manually; the organiser will review it in the lobby.";
    }
  } finally {
    if (button) { button.disabled = false; button.textContent = "Look up Free Fire profile"; }
  }
};

window.setRosterVerification = async function(playerId, status) {
  const user = await signedInUser();
  if (!user) { window.toast?.("Sign in again to verify players."); return; }
  if (!["matched","mismatch","missing","pending"].includes(status)) return;
  const verified = status !== "pending";
  const { error } = await supabase.from("registration_players").update({
    verification_status: status,
    verified_by: verified ? user.id : null,
    verified_at: verified ? new Date().toISOString() : null,
    verification_note: null
  }).eq("id", playerId);
  if (error) {
    window.toast?.("Could not save verification: " + error.message);
    return;
  }
  window.toast?.("Player verification updated.");
  renderRosterStudio();
};

async function renderRosterStudio() {
  const root = $("organizerList");
  if (!root) return;
  let panel = $("rosterStudio");
  if (!panel) {
    panel = document.createElement("section");
    panel.id = "rosterStudio";
    panel.className = "panel";
    panel.style.marginTop = "16px";
    root.appendChild(panel);
  }
  const user = await signedInUser();
  if (!user) { panel.innerHTML = ""; return; }

  const { data: scrims, error: scrimError } = await supabase.from("scrims")
    .select("id,title,mode,starts_at")
    .eq("created_by", user.id)
    .order("starts_at", {ascending:false});
  if (scrimError || !scrims?.length) { panel.innerHTML = ""; return; }

  const registrationIdsByScrim = {};
  const allRegistrationIds = [];
  const registrationsByScrim = {};
  for (const scrim of scrims) {
    const { data, error } = await supabase.from("registrations")
      .select("id,team_name,status")
      .eq("scrim_id", scrim.id)
      .order("created_at", {ascending:true});
    if (error) continue;
    registrationsByScrim[scrim.id] = data || [];
    registrationIdsByScrim[scrim.id] = (data || []).map(row => row.id);
    allRegistrationIds.push(...registrationIdsByScrim[scrim.id]);
  }

  let players = [];
  if (allRegistrationIds.length) {
    const { data, error } = await supabase.from("registration_players")
      .select("id,registration_id,scrim_id,slot_no,in_game_name,player_uid,verification_status")
      .in("registration_id", allRegistrationIds)
      .order("slot_no", {ascending:true});
    if (!error) players = data || [];
  }

  const scrimCards = scrims.map(scrim => {
    const regs = registrationsByScrim[scrim.id] || [];
    const rosterForScrim = players.filter(player => player.scrim_id === scrim.id);
    const playerRows = regs.map(reg => {
      const roster = rosterForScrim.filter(player => player.registration_id === reg.id);
      const rosterMarkup = roster.map(player => `
        <div class="matchrow" style="align-items:flex-start">
          <div style="min-width:0">
            <b>${player.slot_no}. ${escapeHtml(player.in_game_name)}</b>
            <div class="small muted">UID: ${escapeHtml(player.player_uid)}</div>
            <div class="small muted">Lobby review: ${escapeHtml(player.verification_status)} · profile preview is not retained</div>
          </div>
          <div style="display:flex;gap:5px;flex-wrap:wrap;justify-content:flex-end">
            <button class="secondary" onclick="setRosterVerification('${player.id}','matched')">Lobby matched</button>
            <button class="ghost" onclick="setRosterVerification('${player.id}','mismatch')">Lobby mismatch</button>
            <button class="ghost" onclick="setRosterVerification('${player.id}','missing')">Not in lobby</button>
          </div>
        </div>`).join("");
      return `
        <div class="panel" style="padding:13px;margin:10px 0">
          <div class="sectionhead">
            <div><b>${escapeHtml(reg.team_name)}</b>
              <div class="small muted">Registration: ${escapeHtml(reg.status)} · ${roster.length}/${modeSize(scrim.mode)} players</div>
            </div>
          </div>
          ${rosterMarkup || '<div class="notice">No roster rows found for this registration. Do not confirm this team until its roster is corrected.</div>'}
        </div>`;
    }).join("");

    return `
      <div style="border-top:1px solid var(--line);padding-top:14px;margin-top:14px">
        <div class="sectionhead">
          <div><h3 style="font-size:15px;margin:0">${escapeHtml(scrim.title)}</h3>
            <p>${escapeHtml(scrim.mode)} · ${regs.length} team registration(s)</p>
          </div>
          <span class="tag blue">MANUAL UID CHECK</span>
        </div>
        <div class="notice"><b>Profile lookup is optional and may be unavailable.</b> Captain profile previews are not saved as proof of identity. Compare each registered name and UID with the in-game lobby where visible. Mark a player as Matched only after manual review. A name match alone is not proof of account ownership. ScrimHub cannot inspect the live game or remove players from the room.</div>
        <div class="field">
          <label>Lobby screenshot (processed on this device)</label>
          <input id="lobbyShot-${scrim.id}" type="file" accept="image/*">
        </div>
        <button class="secondary" onclick="scanLobbyScreenshot('${scrim.id}')">Read lobby screenshot</button>
        <div id="lobbyResult-${scrim.id}" class="small muted" style="margin-top:10px"></div>
        ${playerRows || '<div class="empty">No team registrations yet.</div>'}
      </div>`;
  }).join("");

  panel.innerHTML = `
    <div class="sectionhead">
      <div><h2>Roster & Lobby Verification</h2>
        <p>Private team rosters, player UID checklist and screenshot-assisted name reading.</p>
      </div>
      <span class="tag green">ORGANISER</span>
    </div>
    <div class="notice">Lobby screenshots are read in your browser and are not uploaded to ScrimHub. OCR may misread stylised names; it only suggests possible matches. It cannot verify a UID that is not visible, prove identity, or automatically kick anyone. Use Free Fire's own room controls for any removal.</div>
    ${scrimCards}`;
}

let tesseractLoader;
function loadTesseract() {
  if (window.Tesseract) return Promise.resolve(window.Tesseract);
  if (!tesseractLoader) {
    tesseractLoader = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "https://cdn.jsdelivr.net/npm/tesseract.js@5/dist/tesseract.min.js";
      script.onload = () => window.Tesseract ? resolve(window.Tesseract) : reject(new Error("OCR library did not load."));
      script.onerror = () => reject(new Error("Could not load the OCR library. Check your connection or use the manual checklist."));
      document.head.appendChild(script);
    });
  }
  return tesseractLoader;
}

window.scanLobbyScreenshot = async function(scrimId) {
  const input = $("lobbyShot-" + scrimId);
  const output = $("lobbyResult-" + scrimId);
  const file = input?.files?.[0];
  if (!file) { window.toast?.("Choose a lobby screenshot first."); return; }
  if (!file.type.startsWith("image/") || file.size > 12 * 1024 * 1024) {
    window.toast?.("Choose an image under 12 MB.");
    return;
  }
  output.textContent = "Reading visible lobby text on this device…";
  try {
    const Tesseract = await loadTesseract();
    const result = await Tesseract.recognize(file, "eng");
    const lines = String(result?.data?.text || "").split(/\r?\n/)
      .map(line => line.trim()).filter(line => line.length >= 2);
    const user = await signedInUser();
    const { data: regs, error: regError } = await supabase.from("registrations")
      .select("id").eq("scrim_id", scrimId);
    if (regError) throw regError;
    const ids = (regs || []).map(row => row.id);
    const { data: roster, error: rosterError } = ids.length
      ? await supabase.from("registration_players")
          .select("id,in_game_name,player_uid,verification_status")
          .in("registration_id", ids)
      : {data:[],error:null};
    if (rosterError) throw rosterError;

    const candidates = [];
    const otherLines = [];
    for (const line of lines) {
      const compactLine = norm(line);
      const possible = (roster || []).find(player => {
        const name = norm(player.in_game_name);
        return name.length >= 3 && compactLine.includes(name);
      });
      if (possible) candidates.push({line, player:possible});
      else otherLines.push(line);
    }
    const seenIds = new Set(candidates.map(item => item.player.id));
    const notDetected = (roster || []).filter(player => !seenIds.has(player.id));

    output.innerHTML = `
      <div class="panel" style="padding:12px;margin-top:8px">
        <b>OCR suggestions — not identity verification</b>
        <p class="small muted">Possible name matches: ${candidates.length} · Registered names not detected: ${notDetected.length}</p>
        ${candidates.length ? candidates.map(item => '<div class="matchrow"><span>' + escapeHtml(item.line) + '</span><b>' + escapeHtml(item.player.in_game_name) + '</b></div>').join("") : '<div class="small muted">No reliable registered-name matches were found.</div>'}
        <div class="small muted" style="margin-top:10px">Registered names not detected: ${notDetected.map(player => escapeHtml(player.in_game_name)).join(", ") || "None"}</div>
        <details style="margin-top:10px"><summary>Other visible text (review for additional lobby names)</summary><div class="small muted" style="white-space:pre-wrap;margin-top:8px">${escapeHtml(otherLines.join("\n") || "No other text detected.")}</div></details>
        <p class="small muted" style="margin-top:10px">Review the screenshot and compare UIDs in-game where visible. A name match alone is not proof. Stylised, Hindi and other non-English names may be missed. Do not treat OCR omissions as evidence of cheating.</p>
      </div>`;
  } catch (error) {
    output.textContent = "Screenshot reading failed: " + (error?.message || "Unknown error") + " Use the manual roster checklist instead.";
  }
};

function installOrganizerObserver() {
  const root = $("organizerList");
  if (!root || root.dataset.rosterObserver === "yes") return;
  root.dataset.rosterObserver = "yes";
  const observer = new MutationObserver(() => {
    if (!$("rosterStudio")) renderRosterStudio();
  });
  observer.observe(root, {childList:true});
}
installOrganizerObserver();

async function renderCaptainRosterSummary() {
  const root = $("myRegs");
  if (!root) return;
  const user = await signedInUser();
  if (!user) return;
  const { data: registrations, error } = await supabase.from("registrations")
    .select("id,team_name,scrim_id")
    .eq("user_id", user.id);
  if (error || !registrations?.length) return;
  const ids = registrations.map(row => row.id);
  const { data: roster, error: rosterError } = await supabase.from("registration_players")
    .select("registration_id,slot_no,in_game_name,player_uid")
    .in("registration_id", ids)
    .order("slot_no", {ascending:true});
  if (rosterError) return;
  let summary = $("captainRosterSummary");
  if (!summary) {
    summary = document.createElement("div");
    summary.id = "captainRosterSummary";
    summary.className = "panel";
    summary.style.marginTop = "14px";
    root.appendChild(summary);
  }
  summary.innerHTML = '<div class="sectionhead"><div><h2>Your submitted rosters</h2><p>Private details visible to you and the relevant organiser. Optional profile lookup may be used during registration; it does not replace manual lobby review.</p></div></div>' +
    registrations.map(reg => {
      const teamPlayers = (roster || []).filter(player => player.registration_id === reg.id);
      return '<div class="matchrow"><div><b>' + escapeHtml(reg.team_name) + '</b>' +
        teamPlayers.map(player => '<div class="small muted">' + player.slot_no + '. ' +
          escapeHtml(player.in_game_name) + ' · UID ' + escapeHtml(player.player_uid) + '</div>').join("") +
        '</div><span class="tag">' + teamPlayers.length + ' player(s)</span></div>';
    }).join("");
}

function installCaptainRosterObserver() {
  const root = $("myRegs");
  if (!root || root.dataset.captainRosterObserver === "yes") return;
  root.dataset.captainRosterObserver = "yes";
  const observer = new MutationObserver(() => renderCaptainRosterSummary());
  observer.observe(root, {childList:true});
  renderCaptainRosterSummary();
}

installCaptainRosterObserver();
renderRosterStudio();
if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", installOrganizerObserver, {once:true});
}

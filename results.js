import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";

(() => {
  const supabase = createClient(
    "https://uzzrgwpagrcwspfbabnj.supabase.co",
    "sb_publishable_RxIR32A0kSyDv9L9NSzRCg_wguphfZX"
  );
  const DEFAULT_PLACEMENT = [12,9,8,7,6,5,4,3,2,1,0,0];
  const $ = (id) => document.getElementById(id);
  const esc = (value) => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const fmt = (value) => new Date(value).toLocaleString("en-IN",{day:"numeric",month:"short",year:"numeric",hour:"numeric",minute:"2-digit"});
  let currentUser = null;
  let currentProfile = null;
  let scrims = [];
  let publishedCards = [];

  function toast(message) {
    const node = $("toast");
    if (node) { node.textContent = message; node.style.display = "block"; setTimeout(() => node.style.display = "none", 3000); }
  }

  function ensureStyles() {
    if ($("shResultsStyles")) return;
    const style = document.createElement("style");
    style.id = "shResultsStyles";
    style.textContent = `
      .sh-results-wrap{margin-top:18px;border-top:1px solid #253548;padding-top:18px}
      .sh-results-card{border:1px solid #2c4054;border-radius:14px;padding:13px;margin:10px 0;background:#101a26}
      .sh-results-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px}
      .sh-results-form{display:grid;gap:10px;margin-top:12px}
      .sh-results-form input{width:100%;min-width:0;background:#0c141e;border:1px solid #2b3c4f;color:#f4f7fb;border-radius:9px;padding:9px}
      .sh-results-grid{width:100%;border-collapse:collapse;font-size:12px}
      .sh-results-grid th,.sh-results-grid td{padding:8px 5px;border-bottom:1px solid #253548;text-align:left}
      .sh-results-grid input{max-width:72px}
      .sh-results-muted{font-size:11px;color:#8ea0b5;line-height:1.5}
      .sh-score-actions{display:flex;gap:8px;flex-wrap:wrap}
      .sh-score-actions button{border:1px solid #344b62;border-radius:9px;padding:9px 12px;background:#243548;color:#eef6ff;font-weight:700}
      .sh-score-actions .primary{background:#b8f34a;color:#10170c;border:0}
      .sh-score-table{width:100%;border-collapse:collapse;font-size:12px;margin-top:12px}
      .sh-score-table th,.sh-score-table td{padding:9px 6px;border-bottom:1px solid #253548;text-align:left}
      .sh-rank{color:#b8f34a;font-weight:900}
      @media(max-width:520px){.sh-results-grid{font-size:10px}.sh-results-grid th,.sh-results-grid td{padding:6px 3px}.sh-results-grid input{max-width:55px;padding:7px}}
    `;
    document.head.appendChild(style);
  }

  function mountOrganizer() {
    const box = $("organizerList");
    if (!box || !$("shResultsHost")) {
      if (!box) return;
      const section = document.createElement("section");
      section.id = "shResultsHost";
      section.className = "sh-results-wrap";
      box.appendChild(section);
    }
    const host = $("shResultsHost");
    if (!host) return;
    if (!currentUser || !currentProfile?.organizer_approved) {
      host.innerHTML = "";
      return;
    }
    host.innerHTML = '<div class="sectionhead"><div><h2>Match results studio</h2><p>Enter placement and kills, calculate points, then publish a shareable scorecard.</p></div><span class="tag blue">RESULTS</span></div>' +
      (scrims.length ? scrims.map(s => '<div class="sh-results-card"><b>'+esc(s.title)+'</b><div class="sh-results-muted">'+esc(s.mode)+' · '+fmt(s.starts_at)+' · '+s.team_slots+' team slots</div><div class="sh-results-actions"><button class="primary" onclick="window.shOpenResultEditor(\''+s.id+'\')">Enter match results</button></div></div>').join("") : '<div class="empty">Create a scrim first. Its results tools will appear here.</div>');
  }

  async function refreshContext() {
    const {data:sessionData} = await supabase.auth.getSession();
    currentUser = sessionData.session?.user || null;
    currentProfile = null;
    scrims = [];
    if (currentUser) {
      const p = await supabase.from("profiles").select("role,organizer_approved").eq("id",currentUser.id).maybeSingle();
      currentProfile = p.data || null;
      if (currentProfile?.organizer_approved) {
        const s = await supabase.from("scrims").select("id,title,mode,starts_at,team_slots").eq("created_by",currentUser.id).order("starts_at",{ascending:false});
        if (!s.error) scrims = s.data || [];
      }
    }
    mountOrganizer();
    await refreshPublished();
  }

  function placementObject(csv) {
    const values = csv.split(",").map(v => Number(v.trim()));
    if (!values.length || values.some(v => !Number.isFinite(v) || v < 0 || v > 1000)) throw new Error("Placement points must be non-negative numbers separated by commas.");
    return Object.fromEntries(values.map((v,i) => [String(i+1),v]));
  }

  window.shOpenResultEditor = async function(scrimId) {
    const scrim = scrims.find(s => s.id === scrimId);
    if (!scrim || !currentUser) return;
    const {data:teams,error} = await supabase.from("registrations")
      .select("id,team_name,status")
      .eq("scrim_id",scrimId).eq("status","confirmed").order("created_at",{ascending:true});
    if (error) { toast("Could not load confirmed teams: "+error.message); return; }
    if (!teams?.length) { toast("No confirmed teams are available for results yet."); return; }
    const {data:existing} = await supabase.from("scrim_result_matches")
      .select("id,match_number,kill_point_value,placement_points,published")
      .eq("scrim_id",scrimId).eq("match_number",1).maybeSingle();
    const {data:entries} = existing ? await supabase.from("scrim_result_entries")
      .select("registration_id,placement,kills").eq("match_id",existing.id) : {data:[]};
    if (existing?.published) {
      let locked = $("shResultsEditor");
      if (!locked) { locked=document.createElement("div");locked.id="shResultsEditor";locked.className="sh-results-card";$("shResultsHost").appendChild(locked); }
      locked.innerHTML = '<div class="sectionhead"><div><h3 style="margin:0">Published scorecard</h3><p>Unlocking temporarily removes it from the public leaderboard while you correct the entries.</p></div><button class="ghost" onclick="document.getElementById(\\'shResultsEditor\\').remove()">Close</button></div><button class="primary" onclick="window.shUnlockResults(\\''+scrimId+'\\')">Correct published results</button>';
      locked.scrollIntoView({behavior:"smooth",block:"start"});
      return;
    }
    const byReg = new Map((entries||[]).map(e=>[e.registration_id,e]));
    const map = existing?.placement_points || Object.fromEntries(DEFAULT_PLACEMENT.map((v,i)=>[String(i+1),v]));
    const placementCSV = Array.from({length:12},(_,i)=>Number(map[String(i+1)] ?? 0)).join(",");
    const body = '<div class="notice">Enter each confirmed team once. ScrimHub calculates points as placement points + (kills × kill-point value). The default placement schedule is editable and is not represented as an official Garena scoring rule.</div>' +
      '<div class="formgrid"><div class="field"><label>Match number</label><input value="1" disabled></div><div class="field"><label>Points per kill</label><input id="shKillRate" type="number" min="0" max="100" step="0.5" value="'+esc(existing?.kill_point_value ?? 1)+'"></div></div>' +
      '<div class="field"><label>Placement points for places 1–12 (comma-separated)</label><input id="shPlacementCSV" value="'+esc(placementCSV)+'"></div>' +
      '<div class="sh-results-muted">Example default: 12,9,8,7,6,5,4,3,2,1,0,0. Places after 12 receive 0 unless added to this list.</div>' +
      '<div style="overflow-x:auto"><table class="sh-results-grid"><thead><tr><th>Team</th><th>Place</th><th>Kills</th></tr></thead><tbody>'+teams.map(t=>{const e=byReg.get(t.id);return '<tr><td>'+esc(t.team_name)+'</td><td><input class="shPlace" data-reg="'+t.id+'" type="number" min="1" max="'+scrim.team_slots+'" required value="'+esc(e?.placement ?? "")+'"></td><td><input class="shKills" data-reg="'+t.id+'" type="number" min="0" max="100" required value="'+esc(e?.kills ?? 0)+'"></td></tr>';}).join("")+'</tbody></table></div>' +
      '<div class="sh-results-actions"><button class="primary" onclick="window.shSaveResults(\''+scrimId+'\')">Save and publish scorecard</button></div>' +
      '<div class="sh-results-muted">Publishing makes this match's points table visible on the public leaderboard. You can correct results by reopening this editor before the match is published; published scorecards are read-only.</div>';
    let panel = $("shResultsEditor");
    if (!panel) { panel=document.createElement("div");panel.id="shResultsEditor";panel.className="sh-results-card";$("shResultsHost").appendChild(panel); }
    panel.innerHTML = '<div class="sectionhead"><div><h3 style="margin:0">Results · '+esc(scrim.title)+'</h3><p>Confirmed teams: '+teams.length+'</p></div><button class="ghost" onclick="document.getElementById(\'shResultsEditor\').remove()">Close</button></div>'+body;
    panel.scrollIntoView({behavior:"smooth",block:"start"});
  };

  window.shUnlockResults = async function(scrimId) {
    const {error}=await supabase.from("scrim_result_matches").update({published:false}).eq("scrim_id",scrimId).eq("match_number",1);
    if(error){toast("Could not unlock scorecard: "+error.message);return;}
    toast("Scorecard unlocked for correction.");
    await window.shOpenResultEditor(scrimId);
  };

  window.shSaveResults = async function(scrimId) {
    const scrim = scrims.find(s=>s.id===scrimId);
    if (!scrim || !currentUser || !currentProfile?.organizer_approved) { toast("Approved organizer access required."); return; }
    const rate = Number($("shKillRate")?.value);
    if (!Number.isFinite(rate) || rate < 0 || rate > 100) { toast("Enter a valid kill-point value."); return; }
    let placementMap;
    try { placementMap = placementObject($("shPlacementCSV")?.value || ""); }
    catch (error) { toast(error.message); return; }
    const places = [...document.querySelectorAll(".shPlace")];
    const kills = [...document.querySelectorAll(".shKills")];
    if (places.length < 2 || places.length !== kills.length) { toast("At least two confirmed teams need results."); return; }
    const seen = new Set();
    const rows = [];
    for (let i=0;i<places.length;i++) {
      const regId=places[i].dataset.reg;
      const place=Number(places[i].value);
      const kill=Number(kills[i].value);
      if (!Number.isInteger(place) || place < 1 || place > scrim.team_slots || !Number.isInteger(kill) || kill < 0 || kill > 100) { toast("Check every team's placement and kills."); return; }
      if (seen.has(place)) { toast("Each team must have a different placement."); return; }
      seen.add(place);
      rows.push({registration_id:regId,placement:place,kills:kill});
    }
    let match = await supabase.from("scrim_result_matches").select("id,published").eq("scrim_id",scrimId).eq("match_number",1).maybeSingle();
    if (match.error) { toast(match.error.message); return; }
    if (match.data?.published) { toast("This scorecard is already published and locked."); return; }
    let matchId = match.data?.id;
    if (!matchId) {
      const created = await supabase.from("scrim_result_matches").insert({
        scrim_id:scrimId,match_number:1,kill_point_value:rate,placement_points:placementMap,submitted_by:currentUser.id,published:false
      }).select("id").single();
      if (created.error) { toast("Could not create results: "+created.error.message); return; }
      matchId=created.data.id;
    } else {
      const changed = await supabase.from("scrim_result_matches").update({kill_point_value:rate,placement_points:placementMap}).eq("id",matchId);
      if (changed.error) { toast("Could not update scoring rules: "+changed.error.message); return; }
      const cleared = await supabase.from("scrim_result_entries").delete().eq("match_id",matchId);
      if (cleared.error) { toast("Could not replace previous draft entries: "+cleared.error.message); return; }
    }
    const inserted = await supabase.from("scrim_result_entries").insert(rows.map(r=>({...r,match_id:matchId,team_name:""})));
    if (inserted.error) { toast("Could not save team results: "+inserted.error.message); return; }
    const published = await supabase.from("scrim_result_matches").update({published:true}).eq("id",matchId);
    if (published.error) { toast("Results saved as draft, but publishing failed: "+published.error.message); return; }
    toast("Points table published.");
    const editor=$("shResultsEditor");if(editor)editor.remove();
    await refreshPublished();
  };

  async function refreshPublished() {
    const target=$("leaderboard");
    if (!target) return;
    publishedCards = [];
    const {data:matches,error}=await supabase.from("scrim_result_matches")
      .select("id,scrim_id,match_number,created_at,updated_at")
      .eq("published",true).order("updated_at",{ascending:false}).limit(30);
    if (error) {
      target.innerHTML='<div class="empty">Published scorecards could not be loaded.</div>';
      return;
    }
    if (!matches?.length) {
      target.innerHTML='<div class="empty">No verified community results have been published yet.</div>';
      return;
    }
    const ids=[...new Set(matches.map(m=>m.scrim_id))];
    const {data:scrimRows}=await supabase.from("scrims").select("id,title,mode,map,starts_at").in("id",ids);
    const byScrim=new Map((scrimRows||[]).map(s=>[s.id,s]));
    const cards=await Promise.all(matches.map(async m=>{
      const {data:entries}=await supabase.from("scrim_result_entries")
        .select("team_name,placement,kills,placement_points,kill_points,total_points")
        .eq("match_id",m.id).order("total_points",{ascending:false}).order("placement",{ascending:true});
      const s=byScrim.get(m.scrim_id);
      if (!s || !entries?.length) return "";
      const card={match:m,scrim:s,entries};
      publishedCards.push(card);
      return '<article class="sh-results-card"><div class="sectionhead"><div><h3 style="margin:0">'+esc(s.title)+'</h3><p>'+esc(s.mode)+' · '+esc(s.map)+' · '+fmt(s.starts_at)+' · Match '+m.match_number+'</p></div><span class="tag green">PUBLISHED</span></div><table class="sh-score-table"><thead><tr><th>#</th><th>Team</th><th>Place</th><th>Kills</th><th>Pts</th></tr></thead><tbody>'+entries.map((e,i)=>'<tr><td class="sh-rank">'+(i+1)+'</td><td>'+esc(e.team_name)+'</td><td>'+e.placement+'</td><td>'+e.kills+'</td><td><b>'+Number(e.total_points).toFixed(1).replace(/\.0$/,"")+'</b></td></tr>').join("")+'</tbody></table><div class="sh-score-actions" style="margin-top:12px"><button class="primary" onclick="window.shDownloadScorecard(\''+m.id+'\')">Download scorecard PNG</button><button onclick="window.shShareScorecard(\''+m.id+'\')">Share scorecard</button></div></article>';
    }));
    target.innerHTML=cards.join("")||'<div class="empty">No published scorecards yet.</div>';
  }

  function drawScorecard(card) {
    const canvas=document.createElement("canvas");
    canvas.width=1200;canvas.height=1400;
    const ctx=canvas.getContext("2d");
    const gradient=ctx.createLinearGradient(0,0,1200,1400);
    gradient.addColorStop(0,"#101c2b");gradient.addColorStop(1,"#071019");
    ctx.fillStyle=gradient;ctx.fillRect(0,0,1200,1400);
    ctx.fillStyle="#b8f34a";ctx.fillRect(64,64,1072,8);
    ctx.fillStyle="#b8f34a";ctx.font="900 34px Arial";ctx.fillText("SCRIMHUB",70,132);
    ctx.fillStyle="#f4f7fb";ctx.font="900 58px Arial";ctx.fillText("MATCH POINTS",70,220);
    ctx.fillStyle="#9fb0c4";ctx.font="26px Arial";
    ctx.fillText(String(card.scrim.title).slice(0,40),70,275);
    ctx.fillText(card.scrim.mode+" · "+card.scrim.map+" · MATCH "+card.match.match_number,70,320);
    ctx.fillStyle="#b8f34a";ctx.fillRect(70,370,1060,3);
    const top=420,rowH=Math.min(64,760/Math.max(card.entries.length,1));
    ctx.font="bold 22px Arial";ctx.fillStyle="#91a4b9";
    ctx.fillText("RANK",85,top);ctx.fillText("TEAM",205,top);ctx.fillText("PLACE",735,top);ctx.fillText("KILLS",875,top);ctx.fillText("POINTS",1000,top);
    card.entries.forEach((e,i)=>{
      const y=top+48+i*rowH;
      if(i===0){ctx.fillStyle="#26391c";ctx.fillRect(70,y-32,1060,rowH);}
      ctx.fillStyle=i===0?"#b8f34a":"#f4f7fb";ctx.font="bold 25px Arial";
      ctx.fillText(String(i+1).padStart(2,"0"),90,y+5);
      ctx.fillStyle="#f4f7fb";ctx.font="bold 24px Arial";
      ctx.fillText(String(e.team_name).slice(0,28),205,y+5);
      ctx.fillText(String(e.placement),760,y+5);
      ctx.fillText(String(e.kills),900,y+5);
      ctx.fillStyle="#b8f34a";ctx.font="900 26px Arial";
      ctx.fillText(Number(e.total_points).toFixed(1).replace(/\.0$/,""),1010,y+5);
    });
    ctx.fillStyle="#9fb0c4";ctx.font="22px Arial";
    ctx.fillText("Placement points + (kills × kill-point value)",70,1260);
    ctx.fillStyle="#b8f34a";ctx.font="bold 26px Arial";
    ctx.fillText("POWERED BY SCRIMHUB",70,1320);
    ctx.fillStyle="#70839a";ctx.font="18px Arial";
    ctx.fillText("Community results · Independent platform · Not affiliated with Garena",70,1360);
    return canvas;
  }

  window.shDownloadScorecard = async function(matchId) {
    const card=publishedCards.find(c=>c.match.id===matchId);
    if(!card){toast("Scorecard is not loaded. Refresh the leaderboard.");return;}
    const canvas=drawScorecard(card);
    const blob=await new Promise(resolve=>canvas.toBlob(resolve,"image/png"));
    if(!blob){toast("Could not create the PNG.");return;}
    const url=URL.createObjectURL(blob);
    const a=document.createElement("a");a.href=url;a.download="ScrimHub-"+card.scrim.title.replace(/[^a-z0-9]+/gi,"-")+"-match-"+card.match.match_number+".png";a.click();
    setTimeout(()=>URL.revokeObjectURL(url),10000);
  };

  window.shShareScorecard = async function(matchId) {
    const card=publishedCards.find(c=>c.match.id===matchId);
    if(!card){toast("Scorecard is not loaded. Refresh the leaderboard.");return;}
    const canvas=drawScorecard(card);
    const blob=await new Promise(resolve=>canvas.toBlob(resolve,"image/png"));
    if(!blob){toast("Could not create the PNG.");return;}
    const file=new File([blob],"ScrimHub-scorecard.png",{type:"image/png"});
    if(navigator.canShare?.({files:[file]}) && navigator.share) {
      try { await navigator.share({title:"ScrimHub match points",text:"Match points powered by ScrimHub",files:[file]}); }
      catch(error) { if(error.name!=="AbortError") toast("Sharing was not available. Use Download scorecard PNG."); }
    } else {
      window.shDownloadScorecard(matchId);
      toast("Sharing is unavailable in this browser. PNG downloaded instead.");
    }
  };

  ensureStyles();
  const organizer = $("organizerList");
  if (organizer) new MutationObserver(() => mountOrganizer()).observe(organizer,{childList:true,subtree:false});
  supabase.auth.onAuthStateChange(() => setTimeout(refreshContext,0));
  refreshContext();
  setInterval(()=>{if(document.visibilityState==="visible")refreshContext();},60000);
})();

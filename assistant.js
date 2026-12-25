import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";

const supabase = createClient(
  "https://uzzrgwpagrcwspfbabnj.supabase.co",
  "sb_publishable_RxIR32A0kSyDvL9YNSzRCg_wguphfZX"
);
const esc = value => String(value ?? "").replace(/[&<>"']/g, ch => ({
  "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"
}[ch]));
const fmt = value => value ? new Date(value).toLocaleString("en-IN", {
  day:"numeric",month:"short",hour:"numeric",minute:"2-digit"
}) : "not set";
const $ = id => document.getElementById(id);
let panelOpen = false;
let busy = false;

async function sessionContext() {
  const {data:{session}} = await supabase.auth.getSession();
  if (!session?.user) return {user:null,profile:null};
  const {data:profile} = await supabase.from("profiles")
    .select("display_name,role,organizer_approved").eq("id",session.user.id).maybeSingle();
  return {user:session.user,profile};
}
function addMessage(text, who="bot") {
  const log=$("scrimBotMessages");
  if(!log)return;
  const item=document.createElement("div");
  item.className="shbot-message "+(who==="user"?"shbot-user":"shbot-reply");
  item.textContent=text;
  log.appendChild(item);
  log.scrollTop=log.scrollHeight;
}
function setBusy(value) {
  busy=value;
  const send=$("scrimBotSend"), input=$("scrimBotInput");
  if(send)send.disabled=value;
  if(input)input.disabled=value;
}
function navigate(view) {
  const target=document.querySelector('[data-view="'+view+'"].tab') ||
    document.querySelector('.mobilebar [data-view="'+view+'"]');
  if(target)target.click();
}
function openBot() {
  const box=$("scrimBotPanel");
  if(!box)return;
  panelOpen=true;box.hidden=false;
  $("scrimBotInput")?.focus();
  if(!$("scrimBotMessages")?.children.length) {
    addMessage("Hi! I'm the ScrimHub Assistant. I can help players with registrations and check-in, and help organisers review rosters and match readiness. I only use information your account is allowed to see.");
    addMessage("Try: “My registration”, “How does check-in work?”, or “Organiser summary”.");
  }
}
function closeBot() { panelOpen=false;const box=$("scrimBotPanel");if(box)box.hidden=true; }
function botShell() {
  if($("scrimBotLauncher"))return;
  const style=document.createElement("style");
  style.textContent=`
  #scrimBotLauncher{position:fixed;right:18px;bottom:22px;z-index:90;border:0;border-radius:999px;padding:13px 17px;background:var(--lime,#c8f35a);color:#10140b;font-weight:800;box-shadow:0 8px 28px #0005}
  #scrimBotPanel{position:fixed;z-index:91;right:14px;bottom:82px;width:min(390px,calc(100vw - 28px));height:min(590px,calc(100dvh - 112px));background:var(--panel,#151a18);border:1px solid var(--line,#343a35);border-radius:18px;box-shadow:0 18px 55px #0009;display:flex;flex-direction:column;overflow:hidden;color:var(--text,#f2f5ed)}
  #scrimBotPanel[hidden]{display:none}
  .shbot-head{padding:14px 15px;border-bottom:1px solid var(--line);display:flex;align-items:center;justify-content:space-between;gap:10px}
  .shbot-head small{display:block;color:var(--muted,#a5ada3);font-size:11px;margin-top:3px}
  .shbot-close{border:0;background:transparent;color:inherit;font-size:24px;padding:2px 8px}
  #scrimBotMessages{flex:1;overflow:auto;padding:13px;display:flex;flex-direction:column;gap:9px}
  .shbot-message{max-width:91%;white-space:pre-wrap;overflow-wrap:anywhere;padding:10px 12px;border-radius:13px;font-size:13px;line-height:1.48}
  .shbot-reply{align-self:flex-start;background:var(--surface,#202722);border:1px solid var(--line)}
  .shbot-user{align-self:flex-end;background:var(--lime,#c8f35a);color:#11170d}
  .shbot-quick{display:flex;gap:6px;flex-wrap:wrap;padding:0 12px 10px}
  .shbot-quick button{font-size:11px;padding:7px 9px;border:1px solid var(--line);border-radius:999px;background:transparent;color:inherit}
  .shbot-compose{display:flex;gap:7px;padding:10px 12px;border-top:1px solid var(--line)}
  .shbot-compose input{min-width:0;flex:1}
  .shbot-compose button{flex:none}
  @media(max-width:440px){#scrimBotLauncher{right:13px;bottom:76px}#scrimBotPanel{bottom:132px;right:10px;width:calc(100vw - 20px);height:min(560px,calc(100dvh - 155px))}}
  `;
  document.head.appendChild(style);
  const launcher=document.createElement("button");
  launcher.id="scrimBotLauncher";launcher.type="button";launcher.textContent="✦ ScrimHub Bot";
  launcher.addEventListener("click",openBot);
  const panel=document.createElement("section");
  panel.id="scrimBotPanel";panel.hidden=true;panel.setAttribute("aria-label","ScrimHub Assistant chat");
  panel.innerHTML=`
    <div class="shbot-head"><div><b>✦ ScrimHub Assistant</b><small>Player + organiser help · Private account-aware guidance</small></div><button type="button" class="shbot-close" aria-label="Close assistant">×</button></div>
    <div id="scrimBotMessages" role="log" aria-live="polite"></div>
    <div class="shbot-quick">
      <button type="button" data-prompt="Show my registration status">My registration</button>
      <button type="button" data-prompt="How does check-in work?">Check-in help</button>
      <button type="button" data-prompt="Show organiser summary">Organiser summary</button>
      <button type="button" data-prompt="How does lobby verification work?">Lobby verification</button>
    </div>
    <form class="shbot-compose" id="scrimBotForm"><input id="scrimBotInput" maxlength="240" autocomplete="off" placeholder="Ask ScrimHub…" aria-label="Message ScrimHub Assistant" required><button class="primary" id="scrimBotSend" type="submit">Send</button></form>
  `;
  document.body.append(launcher,panel);
  panel.querySelector(".shbot-close").addEventListener("click",closeBot);
  panel.querySelectorAll("[data-prompt]").forEach(button=>button.addEventListener("click",()=>ask(button.dataset.prompt)));
  $("scrimBotForm").addEventListener("submit",event=>{
    event.preventDefault();const input=$("scrimBotInput");const value=input.value.trim();
    if(value&&!busy){input.value="";ask(value);}
  });
}

async function playerSummary(user) {
  const {data:regs,error}=await supabase.from("registrations")
    .select("id,scrim_id,team_name,status,created_at")
    .eq("user_id",user.id).order("created_at",{ascending:false}).limit(20);
  if(error)throw error;
  if(!regs?.length)return "You don't have a ScrimHub registration yet. Open Discover scrims, choose an open match, and submit the complete roster as captain. One team registration uses one team slot.";
  const ids=[...new Set(regs.map(row=>row.scrim_id))];
  const {data:scrims,error:scrimError}=await supabase.from("scrims")
    .select("id,title,mode,starts_at,check_in_opens_at,check_in_closes_at,room_release_at,status")
    .in("id",ids);
  if(scrimError)throw scrimError;
  const byId=new Map((scrims||[]).map(row=>[row.id,row]));
  const lines=regs.map(reg=>{
    const s=byId.get(reg.scrim_id);
    if(!s)return reg.team_name+": "+reg.status+" (match details unavailable).";
    const now=Date.now();
    const opens=s.check_in_opens_at?new Date(s.check_in_opens_at).getTime():new Date(s.starts_at).getTime()-60*60000;
    const closes=s.check_in_closes_at?new Date(s.check_in_closes_at).getTime():new Date(s.starts_at).getTime()-15*60000;
    let checkin=now<opens?"Check-in opens "+fmt(opens):now<closes?"Check-in window is open":"Check-in window has closed";
    return s.title+" · "+reg.team_name+" · "+reg.status+". Match: "+fmt(s.starts_at)+". "+checkin+".";
  });
  return "Your latest registrations:\n"+lines.join("\n")+
    "\nFor private room details, open My registrations. The bot intentionally does not display Room IDs or passwords in chat.";
}

async function organiserSummary(user,profile) {
  if(!profile?.organizer_approved || profile?.role!=="organizer")
    return "Organiser summary is available only to an approved organiser for their own scrims. You can still ask me about registration, check-in and lobby-verification steps.";
  const {data:scrims,error}=await supabase.from("scrims")
    .select("id,title,mode,starts_at,status")
    .eq("created_by",user.id).order("starts_at",{ascending:true}).limit(30);
  if(error)throw error;
  if(!scrims?.length)return "You don't have any scrims yet. Open Organizer studio to request access or create a scrim if your organiser access is approved.";
  const ids=scrims.map(s=>s.id);
  const {data:regs,error:regError}=await supabase.from("registrations")
    .select("id,scrim_id,team_name,status").in("scrim_id",ids);
  if(regError)throw regError;
  const regIds=(regs||[]).map(r=>r.id);
  let players=[];
  if(regIds.length){
    const {data,error:playerError}=await supabase.from("registration_players")
      .select("registration_id,verification_status").in("registration_id",regIds);
    if(playerError)throw playerError;
    players= data||[];
  }
  const lines=scrims.map(scrim=>{
    const teams=(regs||[]).filter(r=>r.scrim_id===scrim.id);
    const expected=scrim.mode==="BR Solo"?1:scrim.mode==="BR Duo"?2:4;
    let complete=0,needs=0,short=0;
    teams.forEach(team=>{
      const roster=players.filter(p=>p.registration_id===team.id);
      if(roster.length!==expected)short++;
      if(roster.length===expected&&roster.every(p=>p.verification_status==="matched"))complete++;
      else needs++;
    });
    return scrim.title+" ("+scrim.mode+"): "+teams.length+" team(s), "+complete+" fully matched, "+needs+" need review, "+short+" incomplete roster(s).";
  });
  return "Your organiser overview:\n"+lines.join("\n")+
    "\nOpen Organizer studio → Roster & Lobby Verification to compare each team with the lobby. Screenshot OCR is only a suggestion; manually check the in-game lobby and UIDs.";
}

function helpAnswer(message, user, profile) {
  const q=message.toLowerCase();
  if(/check.?in|confirm|waitlist|no.?show/.test(q))
    return "Check-in is mandatory. It opens 60 minutes before the match and closes 15 minutes before the start. Registration alone does not reserve a confirmed slot. Check in from My registrations during the window. Teams that don't check in may lose their slot, and the waitlist can be promoted automatically.";
  if(/room.?id|password|room detail|join room|play button/.test(q))
    return "After the organiser confirms your team and the room-details release time arrives, check My registrations for the private Room ID and password. If the room is missing or appears invalid, use Report a room or match issue in My registrations. ScrimHub cannot independently prove a room is live or join Free Fire for you; open the game yourself and enter the room. Never share room credentials publicly.";
  if(/roster|captain|uid|team registration|duo|squad|solo/.test(q))
    return "The captain submits the complete roster once: BR Solo = 1 player, BR Duo = 2, BR Squad = 4. Each player needs an in-game name and numeric UID. During registration, the captain can optionally look up a Free Fire profile to fill the IGN and preview level, region and guild. The lookup uses an unofficial third-party service and can fail when its upstream provider is unavailable. A profile preview does not prove account ownership or ban status; organisers must still compare the roster with the lobby manually. The entire team uses one registration slot.";
  if(/screenshot|lobby|verify|unregistered|mismatch|missing player|kick/.test(q))
    return "Organisers can open Organizer studio → Roster & Lobby Verification. Captains may have used the optional third-party profile lookup during registration, but ScrimHub does not treat that as identity verification. Use the manual checklist. Upload a lobby screenshot for local OCR suggestions, then compare the actual lobby and visible UIDs manually. OCR can misread names and cannot prove identity. For a fake or missing room, submit a room report from My registrations. ScrimHub cannot inspect or kick players from Free Fire; the room host uses Free Fire's own controls.";
  if(/organis|host|create scrim|my scrim|summary|dashboard/.test(q))
    return "Organisers can use Organizer studio for scrim setup, registrations, room-release reminders, roster verification and results. Ask “organiser summary” for a private overview of your own scrims.";
  if(/report|problem|issue|complaint/.test(q))
    return "Use the relevant report option in ScrimHub to describe a match or room issue. Share only the details needed for review. Do not put passwords, phone numbers, payment credentials or private account details into a report.";
  if(/payment|paid|entry fee|prize|payout|money/.test(q))
    return "ScrimHub's current build supports free-entry community coordination only. It does not collect entry fees, process payouts or handle organiser revenue shares.";
  if(/help|what can you do|commands|hi|hello/.test(q))
    return "I can help with registration status, roster rules, check-in timing, room-detail release, lobby verification, organiser summaries and reporting a problem. Try one of the quick prompts below.";
  return "I can help with ScrimHub registration, captain rosters, check-in, room-detail release, lobby screenshot verification and organiser tools. Try asking a specific question, or use a quick prompt below.";
}

async function respond(message) {
  const {user,profile}=await sessionContext();
  if(!user)return "Please sign in first. I can then show information belonging to your account.";
  const q=message.toLowerCase();
  if(/my registration|registration status|my status|show registration/.test(q))
    return playerSummary(user);
  if(/organiser summary|organizer summary|organiser overview|organizer overview/.test(q))
    return organiserSummary(user,profile);
  return helpAnswer(message,user,profile);
}
async function ask(message) {
  if(busy)return;
  addMessage(message,"user");setBusy(true);
  try { const answer=await respond(message);addMessage(answer,"bot"); }
  catch(error) { addMessage("I couldn't load that information just now. Please refresh ScrimHub and try again. ("+(error?.message||"Temporary error")+")","bot"); }
  finally { setBusy(false);$("scrimBotInput")?.focus(); }
}
botShell();

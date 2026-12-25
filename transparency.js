import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";

(() => {
  const supabase = createClient(
    "https://uzzrgwpagrcwspfbabnj.supabase.co",
    "sb_publishable_RxIR32A0kSyDvL9YNSzRCg_wguphfZX"
  );
  const $ = (id) => document.getElementById(id);
  const esc = (v) => String(v ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const fmt = (v) => new Date(v).toLocaleString("en-IN",{day:"numeric",month:"short",year:"numeric",hour:"numeric",minute:"2-digit"});
  let user = null, profile = null, busy = false;

  function styles() {
    if ($("shTransparencyStyles")) return;
    const style = document.createElement("style");
    style.id = "shTransparencyStyles";
    style.textContent = `
      .sh-transparency{border:1px solid #304257;border-radius:14px;padding:13px;margin:12px 0;background:#101a26}
      .sh-transparency h3{font-size:14px;margin:0 0 7px}
      .sh-transparency p,.sh-transparency small{color:#9aadc1;font-size:11px;line-height:1.5}
      .sh-transparency textarea{width:100%;background:#0c141e;border:1px solid #2b3c4f;color:#f4f7fb;border-radius:9px;padding:9px;margin:7px 0}
      .sh-transparency button{border:1px solid #344b62;border-radius:9px;padding:9px 11px;background:#243548;color:#eef6ff;font-weight:700;margin:3px 5px 3px 0}
      .sh-transparency button.primary{background:#b8f34a;color:#10170c;border:0}
      .sh-transparency .sh-report{border-top:1px solid #2b3c4f;padding:10px 0}
      .sh-transparency .sh-status{display:inline-block;border-radius:99px;background:#243548;padding:4px 8px;font-size:10px;color:#dce8f5}
    `;
    document.head.appendChild(style);
  }

  function toast(message) {
    if (window.toast) window.toast(message);
    else alert(message);
  }

  async function reportForm(scrimId, mount) {
    if (!user) { window.openAuth?.(); return; }
    mount.innerHTML = `
      <div class="sh-transparency">
        <h3>Report a room or match issue</h3>
        <small>Visible only to you, the organiser and moderators. Describe the advertised prize terms and what happened; do not include payment screenshots, bank details, UPI IDs, passwords or phone numbers.</small>
        <select data-report-type style="width:100%;margin-top:8px;background:#0c141e;color:#f4f7fb;border:1px solid #2b3c4f;border-radius:9px;padding:9px">
          <option value="result_correction">Incorrect or missing result</option>
          <option value="match_status">Match status or scheduling</option>
          <option value="missing_room">Room missing at match time</option>
          <option value="fake_room">Room ID/password appears invalid or misleading</option>
          <option value="organizer_conduct">Organiser conduct</option>
          <option value="prize_dispute">Advertised prize not distributed</option>
          <option value="other">Other concern</option>
        </select>
        <textarea data-report-message rows="3" maxlength="700" placeholder="Describe what happened (max 700 characters)"></textarea>
        <button class="primary" data-submit-report>Submit report</button>
        <button data-cancel-report>Cancel</button>
      </div>`;
    mount.querySelector("[data-cancel-report]").onclick = () => { mount.innerHTML = ""; };
    mount.querySelector("[data-submit-report]").onclick = async () => {
      const message = mount.querySelector("[data-report-message]").value.trim();
      const report_type = mount.querySelector("[data-report-type]").value;
      if (!message) { toast("Please describe the issue."); return; }
      const { error } = await supabase.from("match_feedback_reports").insert({
        scrim_id: scrimId, reporter_id: user.id, report_type, message
      });
      if (error) { toast("Report could not be submitted: " + error.message); return; }
      mount.innerHTML = '<div class="sh-transparency"><b>Report submitted.</b><small> The organiser and moderators can review it.</small></div>';
      toast("Report submitted.");
      renderAll();
    };
  }

  async function renderPlayerReports() {
    const host = $("myRegs");
    if (!host || !user) return;
    const { data, error } = await supabase.from("registrations")
      .select("scrim_id").eq("user_id", user.id).order("created_at",{ascending:false});
    if (error) return;
    const cards = [...host.querySelectorAll(":scope > .matchrow")];
    cards.forEach((card, index) => {
      if (card.querySelector("[data-sh-report-button]")) return;
      const registration = data?.[index];
      if (!registration) return;
      const mount = document.createElement("div");
      mount.style.marginTop = "8px";
      const button = document.createElement("button");
      button.className = "ghost";
      button.type = "button";
      button.dataset.shReportButton = "1";
      button.textContent = "Report a room or match issue";
      button.onclick = () => reportForm(registration.scrim_id, mount);
      mount.appendChild(button);
      card.firstElementChild?.appendChild(mount);
    });
    const ownReports = await supabase.from("match_feedback_reports")
      .select("id,report_type,message,status,organizer_response,created_at")
      .eq("reporter_id",user.id).order("created_at",{ascending:false}).limit(20);
    if (!ownReports.error && ownReports.data?.length) {
      let panel=host.querySelector("#shMyTransparencyReports");
      if(!panel){panel=document.createElement("section");panel.id="shMyTransparencyReports";host.appendChild(panel);}
      panel.className="sh-transparency";
      panel.innerHTML='<h3>My match reports</h3><small>Follow the organiser and moderator response here.</small>';
      ownReports.data.forEach(report=>{
        const type=({result_correction:"Result correction",match_status:"Match status",missing_room:"Room missing at match time",fake_room:"Room details appear invalid",organizer_conduct:"Organiser conduct",prize_dispute:"Advertised prize not distributed",other:"Other concern"})[report.report_type]||"Player concern";
        const item=document.createElement("div");
        item.className="sh-report";
        item.innerHTML='<b>'+esc(type)+'</b> <span class="sh-status">'+esc(report.status.replaceAll("_"," "))+'</span><p>'+esc(report.message)+' · '+fmt(report.created_at)+'</p>'+(report.organizer_response?'<small>Organiser response: '+esc(report.organizer_response)+'</small>':'<small>Awaiting organiser response or moderator review.</small>');
        panel.appendChild(item);
      });
    }
  }

  async function renderOrganizerTransparency() {
    const host = $("organizerList");
    if (!host) return;
    if (!user || !profile?.organizer_approved) {
      host.querySelector("#shOrganizerTransparency")?.remove();
      return;
    }
    const { data: scrims, error } = await supabase.from("scrims")
      .select("id,title,status,starts_at,created_by")
      .eq("created_by", user.id).order("starts_at",{ascending:false});
    if (error || !scrims?.length) return;
    let panel = host.querySelector("#shOrganizerTransparency");
    if(!panel){panel=document.createElement("section");panel.id="shOrganizerTransparency";host.appendChild(panel);}
    panel.className = "sh-transparency";
    panel.innerHTML = '<h3>Match Transparency Studio</h3><small>Track match completion, published results and player concerns. These are activity records, not independent verification of organiser conduct or external payments.</small>';
    for (const scrim of scrims) {
      const [regs, reports, results] = await Promise.all([
        supabase.from("registrations").select("id,status").eq("scrim_id",scrim.id),
        supabase.from("match_feedback_reports").select("id,report_type,message,status,organizer_response,created_at").eq("scrim_id",scrim.id).order("created_at",{ascending:false}),
        supabase.from("scrim_result_matches").select("id,published").eq("scrim_id",scrim.id)
      ]);
      const rows = regs.data || [];
      const concerns = reports.data || [];
      const open = concerns.filter(r => r.status !== "resolved");
      const published = (results.data || []).filter(r => r.published).length;
      const stage = scrim.status === "completed" ? (published ? "Completed · results published" : "Completed · results pending") : scrim.status === "cancelled" ? "Cancelled" : scrim.status === "closed" ? "Registration closed" : "Upcoming / registration open";
      const card = document.createElement("div");
      card.className = "sh-report";
      card.innerHTML = '<b>'+esc(scrim.title)+'</b><p>Match: '+esc(stage)+' · Registrations: '+rows.length+' · Confirmed: '+rows.filter(r=>r.status==="confirmed").length+' · Published scorecards: '+published+' · Open reports: '+open.length+'</p>';
      if (open.length) {
        for (const report of open) {
          const type = ({result_correction:"Result correction",match_status:"Match status",missing_room:"Room missing at match time",fake_room:"Room details appear invalid",organizer_conduct:"Organiser conduct",prize_dispute:"Advertised prize not distributed",other:"Other concern"})[report.report_type] || "Player concern";
          const item = document.createElement("div");
          item.className = "sh-report";
          item.innerHTML = '<b>'+esc(type)+'</b> <span class="sh-status">'+esc(report.status.replaceAll("_"," "))+'</span><p>'+esc(report.message)+' · '+fmt(report.created_at)+'</p>';
          if (report.organizer_response) {
            item.insertAdjacentHTML("beforeend",'<small>Organiser response: '+esc(report.organizer_response)+'</small>');
          } else {
            const input = document.createElement("textarea");
            input.rows = 2; input.maxLength = 700; input.placeholder = "Write a response (max 700 characters)";
            const send = document.createElement("button");
            send.className = "primary"; send.textContent = "Send response";
            send.onclick = async () => {
              const response = input.value.trim();
              if (!response) { toast("Enter a response first."); return; }
              const {error} = await supabase.from("match_feedback_reports").update({
                status:"organizer_responded",organizer_response:response,
                responded_at:new Date().toISOString(),updated_at:new Date().toISOString()
              }).eq("id",report.id);
              if (error) { toast("Could not save response: "+error.message); return; }
              toast("Response saved."); renderAll();
            };
            item.append(input,send);
          }
          card.appendChild(item);
        }
      }
      panel.appendChild(card);
    }
  }

  async function renderModeratorReview() {
    const host = $("moderatorPanel");
    if (!host) return;
    if (profile?.role !== "moderator") {
      host.querySelector("#shModeratorTransparency")?.remove();
      return;
    }
    const {data:reports,error} = await supabase.from("match_feedback_reports")
      .select("id,scrim_id,report_type,message,status,organizer_response,created_at")
      .neq("status","resolved").order("created_at",{ascending:false}).limit(50);
    if (error) {
      const existing=host.querySelector("#shModeratorTransparency");
      if(existing) existing.innerHTML='<h3>Match transparency review</h3><small>Could not load reports. Refresh and try again.</small>';
      return;
    }
    if (!reports?.length) {
      host.querySelector("#shModeratorTransparency")?.remove();
      return;
    }
    const ids=[...new Set(reports.map(r=>r.scrim_id))];
    const {data:scrims}=await supabase.from("scrims").select("id,title,created_by").in("id",ids);
    const titles=new Map((scrims||[]).map(s=>[s.id,s.title]));
    const owners=new Map((scrims||[]).map(s=>[s.id,s.created_by]));
    let panel=host.querySelector("#shModeratorTransparency");
    if(!panel){panel=document.createElement("section");panel.id="shModeratorTransparency";host.appendChild(panel);}
    panel.className="sh-transparency";
    panel.innerHTML='<h3>Match transparency review · '+reports.length+' open</h3><small>Reports are visible only to the reporter, relevant organiser and moderators.</small>';
    for(const report of reports) {
      const type=({result_correction:"Result correction",match_status:"Match status",organizer_conduct:"Organiser conduct",prize_dispute:"Advertised prize not distributed",other:"Other concern"})[report.report_type]||"Player concern";
      const item=document.createElement("div"); item.className="sh-report";
      item.innerHTML='<b>'+esc(titles.get(report.scrim_id)||"Scrim")+' · '+esc(type)+'</b><p>'+esc(report.message)+' · '+fmt(report.created_at)+'</p>'+(report.organizer_response?'<small>Organiser response: '+esc(report.organizer_response)+'</small>':'<small>Awaiting organiser response</small>');
      const review=document.createElement("button"); review.textContent="Mark under review";
      review.onclick=()=>updateStatus(report.id,"under_review");
      const resolve=document.createElement("button"); resolve.className="primary"; resolve.textContent="Resolve report";
      resolve.onclick=()=>updateStatus(report.id,"resolved");
      item.append(review,resolve);
      if(report.report_type==="prize_dispute" && report.status==="under_review" && owners.get(report.scrim_id)){
        const suspend=document.createElement("button");
        suspend.textContent="Revoke organiser approval";
        suspend.onclick=()=>suspendOrganizerForPrizeDispute(report.scrim_id);
        item.appendChild(suspend);
        const note=document.createElement("small");
        note.textContent="Use only after reviewing the report and organiser response. Revoking approval also removes access to manage all existing scrims and room details; check upcoming matches first. This does not decide whether a prize was owed or paid.";
        item.appendChild(note);
      }
      panel.appendChild(item);
    }
  }

  async function suspendOrganizerForPrizeDispute(scrimId) {
    if(!user || profile?.role!=="moderator"){toast("Moderator access required.");return;}
    if(!window.confirm("Revoke this organiser's approval after reviewing the prize-dispute report and their response? This removes their ability to create or manage all scrims, including existing room details. Check upcoming matches first. This does not resolve any external payment dispute."))return;
    const {data:scrim,error:lookupError}=await supabase.from("scrims").select("created_by").eq("id",scrimId).maybeSingle();
    if(lookupError || !scrim?.created_by){toast("Could not identify the organiser.");return;}
    const {data:changed,error}=await supabase.from("profiles")
      .update({role:"player",organizer_approved:false,organizer_requested:false})
      .eq("id",scrim.created_by).eq("role","organizer").eq("organizer_approved",true)
      .select("id").maybeSingle();
    if(error){toast("Could not suspend organiser access: "+error.message);return;}
    if(!changed){toast("Organiser approval is already inactive or could not be changed.");return;}
    toast("Organiser approval revoked. The report remains under moderator review.");
    await renderAll();
  }

  async function updateStatus(id,status) {
    const {error}=await supabase.from("match_feedback_reports").update({status,updated_at:new Date().toISOString()}).eq("id",id);
    if(error){toast("Could not update report: "+error.message);return;}
    toast("Report status updated."); renderAll();
  }

  async function renderAll() {
    if (busy) return;
    busy = true;
    try {
      const {data:session}=await supabase.auth.getSession();
      user=session.session?.user||null;
      profile=null;
      if(user) {
        const p=await supabase.from("profiles").select("role,organizer_approved").eq("id",user.id).maybeSingle();
        profile=p.data||null;
      }
      styles();
      await renderPlayerReports();
      await renderOrganizerTransparency();
      await renderModeratorReview();
    } finally { busy=false; }
  }

  const observe = (id) => {
    const node=$(id); if(!node || !("MutationObserver" in window)) return;
    new MutationObserver(()=>{if(!busy)renderAll();}).observe(node,{childList:true,subtree:false});
  };
  observe("myRegs"); observe("organizerList"); observe("moderatorPanel");
  supabase.auth.onAuthStateChange(()=>setTimeout(renderAll,0));
  window.addEventListener("load",()=>renderAll());
  setInterval(()=>{if(document.visibilityState==="visible")renderAll();},60000);
  setTimeout(renderAll,1500);
})();

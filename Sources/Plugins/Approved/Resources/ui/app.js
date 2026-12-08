/* Approved: the interface. ES2017 only (the WebKit of Safari 11 on macOS 10.13 High Sierra).
   Everything the page shows comes from the backend; nothing here touches files. */
(function () {
  "use strict";
  var HT = window.HT;
  var S = { tab: "work", sess: null, drives: [], settings: null, sessions: [], search: { running: false, sources: [], stage: "", compare: null, cursor: 0 },
            previews: {}, shotFilter: "", interrupted: [], audit: { kind: "transactions" }, exiftool: null, elvisTest: null, discover: null };

  // ------------------------------------------------------------------ helpers
  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function $(sel, root) { return (root || document).querySelector(sel); }
  function $$(sel, root) { return Array.prototype.slice.call((root || document).querySelectorAll(sel)); }
  function rpc(method, params) { return HT.backend(method, params || {}); }
  function bytes(n) {
    if (n == null) return "unavailable";
    var u = ["bytes", "KB", "MB", "GB", "TB"], i = 0, v = Number(n);
    while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
    return (i === 0 ? v : v.toFixed(v >= 100 ? 0 : 1)) + " " + u[i];
  }
  function when(t) {
    if (t == null || t === "") return "unavailable";
    var d;
    if (typeof t === "number") d = new Date(t > 1e12 ? t : t * 1000); else d = new Date(String(t).replace(" ", "T"));
    if (isNaN(d.getTime())) return String(t);
    function p(n) { return (n < 10 ? "0" : "") + n; }
    return p(d.getMonth() + 1) + "/" + p(d.getDate()) + "/" + d.getFullYear() + " " + p(d.getHours()) + ":" + p(d.getMinutes());
  }
  function todayMDY() { var d = new Date(); function p(n) { return (n < 10 ? "0" : "") + n; } return p(d.getMonth() + 1) + "/" + p(d.getDate()) + "/" + d.getFullYear(); }
  function isoToMDY(s) { var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s || ""); return m ? m[2] + "/" + m[3] + "/" + m[1] : (s || ""); }
  function mdyToISO(s) {
    s = (s || "").trim();
    var m = /^(\d{1,2})\/(\d{1,2})\/(\d{4})$/.exec(s);
    if (m) return m[3] + "-" + ("0" + m[1]).slice(-2) + "-" + ("0" + m[2]).slice(-2);
    return s;
  }
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  var toastTimer;
  function toast(t) { var el = $("#toast"); el.textContent = t; el.classList.add("on"); clearTimeout(toastTimer); toastTimer = setTimeout(function () { el.classList.remove("on"); }, 3600); }
  function fail(e) { toast(e && e.message ? e.message : String(e)); }

  // ------------------------------------------------------------------ dialogs
  var overlay = $("#overlay"), modalKeyHandler = null;
  function closeModal() { overlay.classList.remove("on"); overlay.innerHTML = ""; if (modalKeyHandler) { document.removeEventListener("keydown", modalKeyHandler, true); modalKeyHandler = null; } }
  // modal({title, html, narrow, buttons:[{label, primary, danger, id, value(body)->v|false(stay)}], cancel}) -> Promise(value)
  function modal(spec) {
    return new Promise(function (resolve) {
      closeModal();
      overlay.innerHTML = '<div class="modal' + (spec.narrow ? " narrow" : "") + '"><h2>' + esc(spec.title) + '</h2><div class="bd">' + (spec.html || "") + '</div><div class="ft"></div></div>';
      var box = $(".modal", overlay), ft = $(".ft", box), bd = $(".bd", box), primary = null, focusBtn = null;
      function done(v) { closeModal(); resolve(v); }
      (spec.buttons || []).forEach(function (b) {
        var el = document.createElement("button");
        el.textContent = b.label;
        if (b.id) el.id = b.id;
        if (b.primary) { el.className = "primary"; primary = b; focusBtn = el; }
        if (b.danger) el.className = "danger";
        el.onclick = function () { var v = b.value ? b.value(bd) : true; if (v !== false) done(v); };
        ft.appendChild(el);
      });
      if (!(spec.buttons || []).length) ft.style.display = "none";
      modalKeyHandler = function (e) {
        if (e.key === "Escape" && spec.cancel !== false) { e.preventDefault(); done(spec.cancel === undefined ? null : spec.cancel); }
        else if (e.key === "Enter" && primary && !(e.target && e.target.tagName === "TEXTAREA") && !(e.target && e.target.tagName === "BUTTON")) {
          e.preventDefault(); var v = primary.value ? primary.value(bd) : true; if (v !== false) done(v);
        }
      };
      document.addEventListener("keydown", modalKeyHandler, true);
      overlay.classList.add("on");
      var inp = $("input[type=text],input[type=password]", box);
      if (inp) { inp.focus(); } else if (focusBtn) { focusBtn.focus(); }
      if (spec.onOpen) spec.onOpen(bd, done);
    });
  }
  function info(title, html) { return modal({ title: title, html: html, buttons: [{ label: "OK", primary: true, value: function () { return true; } }] }); }

  // a job (long operation) with a progress dialog that can be cancelled
  function dur(sec) {
    sec = Math.max(0, Math.round(sec));
    if (sec < 60) return sec + " s";
    if (sec < 3600) return Math.floor(sec / 60) + " min " + (sec % 60) + " s";
    return Math.floor(sec / 3600) + " h " + Math.floor((sec % 3600) / 60) + " min";
  }
  function getDiagPref() { try { return localStorage.getItem("approved.diag") === "1"; } catch (e) { return false; } }
  function setDiagPref(v) { try { localStorage.setItem("approved.diag", v ? "1" : "0"); } catch (e) {} }
  // Progress window for every long job. Copy-type jobs also show files done/total, bytes, speed, time left, a bar for the
  // file in progress and (optionally) a live diagnostics log.  opts.overall = "bytes" makes the main bar follow bytes copied.
  async function runJob(title, start, opts) {
    opts = opts || {};
    var res = await start;
    var cancelled = false, logFrom = 0;
    closeModal();
    overlay.innerHTML = '<div class="modal ' + (opts.wide ? "" : "narrow") + '"><h2>' + esc(title) + '</h2><div class="bd"><p id="jmsg">Working…</p><div class="bar"><div id="jbar"></div></div>' +
      '<div id="jxfer" style="display:none"><div class="jstats"><span id="jfiles"></span><span id="jbytes"></span><span id="jspeed"></span><span id="jeta"></span><span id="jel"></span></div>' +
      '<div class="jcur"><span id="jcurname" class="sel"></span><span id="jcurphase" class="note"></span></div><div class="bar thin"><div id="jbar2"></div></div></div>' +
      '<label class="chk jdiag"><input type="checkbox" id="jdiag"> Show diagnostics</label><pre id="jlog" class="mono" style="display:none"></pre></div>' +
      (opts.cancellable ? '<div class="ft"><button id="jcancel">Stop</button></div>' : "") + "</div>";
    overlay.classList.add("on");
    var cb = $("#jcancel");
    if (cb) cb.onclick = function () { cancelled = true; cb.disabled = true; cb.textContent = "Stopping…"; rpc("job_cancel", { job: res.job }).catch(function () {}); };
    var dg = $("#jdiag"), lg = $("#jlog");
    dg.checked = getDiagPref();
    function showLog() { lg.style.display = dg.checked ? "block" : "none"; if (dg.checked) lg.scrollTop = lg.scrollHeight; }
    dg.onchange = function () { setDiagPref(dg.checked); showLog(); };
    showLog();
    for (;;) {
      var r = await rpc("job_poll", { job: res.job, log_from: logFrom });
      var m = $("#jmsg"), b = $("#jbar");
      if (m && r.message) m.textContent = r.message;
      var d = r.detail, frac = r.frac;
      if (d) {
        $("#jxfer").style.display = "block";
        if (opts.overall === "bytes" && d.bytes_total > 0) frac = d.bytes_done / d.bytes_total;
        else if (opts.overall === "bytes" && d.files_total > 0) frac = d.files_done / d.files_total;
        $("#jfiles").textContent = "File " + Math.min(d.files_done + (d.cur ? 1 : 0), d.files_total || d.files_done + 1) + " of " + d.files_total;
        $("#jbytes").textContent = d.bytes_total > 0 ? bytes(d.bytes_done) + " of " + bytes(d.bytes_total) : "";
        $("#jspeed").textContent = d.speed > 1 ? bytes(d.speed) + "/s" : "";
        $("#jeta").textContent = d.eta != null ? "about " + dur(d.eta) + " left" : "";
        $("#jel").textContent = "elapsed " + dur(d.elapsed);
        $("#jcurname").textContent = d.cur ? d.cur.name : "";
        $("#jcurphase").textContent = d.cur ? d.cur.phase : "";
        $("#jbar2").style.width = d.cur && d.cur.total ? Math.round(Math.min(1, d.cur.done / d.cur.total) * 100) + "%" : "0%";
      }
      if (b && frac != null) b.style.width = Math.round(Math.max(0, Math.min(1, frac)) * 100) + "%";
      if (r.log && r.log.length) {
        var atEnd = lg.scrollTop + lg.clientHeight >= lg.scrollHeight - 8;
        lg.textContent += r.log.map(function (x) { return "[" + x[0].toFixed(1) + " s] " + x[1]; }).join("\n") + "\n";
        if (atEnd) lg.scrollTop = lg.scrollHeight;
      }
      if (r.log_next != null) logFrom = r.log_next;
      if (r.done) {
        closeModal();
        if (r.error) throw new Error(r.error);
        return r.result;
      }
      await sleep(250);
    }
  }

  // ------------------------------------------------------------------ session data
  function applySession(v) {
    S.sess = v || null;
    $("#sessname").textContent = v ? v.name : "";
  }
  async function refreshSession() { applySession(await rpc("session_get")); }
  function assets() { return S.sess ? S.sess.assets : []; }
  function assetById(id) { return assets().filter(function (a) { return a.id === id; })[0]; }
  function shots() { var o = {}; assets().forEach(function (a) { if (a.shot) o[a.shot] = 1; }); return Object.keys(o); }
  function visibleAssets() {
    var f = S.shotFilter;
    return assets().filter(function (a) { return !f || a.shot === f; });
  }

  // ------------------------------------------------------------------ tabs
  $$(".tabbtn").forEach(function (b) { b.onclick = function () { var t = b.getAttribute("data-tab"); if (t !== S.tab) setTab(t); }; });   // the open tab isn't redrawn (keeps what you typed)
  function setTab(t) {
    S.tab = t;
    $$(".tabbtn").forEach(function (b) { b.classList.toggle("on", b.getAttribute("data-tab") === t); });
    render();
  }
  $("#btn-sessions").onclick = function () { sessionsDialog(); };

  function render() {
    if (S.tab === "work") { S.viewSeq = (S.viewSeq || 0) + 1; renderWork(); } else if (S.tab === "audit") renderAudit(); else renderSettings();
    renderActionBar();
  }

  // ------------------------------------------------------------------ WORK tab
  function renderWork() {
    var v = $("#view");
    if (!S.sess) {
      v.innerHTML = '<div class="card"><h2>Start</h2><div class="body"><p>Start a new approval session, or reopen an earlier one. A session keeps your Setup, search results and VERIFIED / WRONG marks, so you can close the app and carry on later.</p>' +
        '<button class="primary" id="s-new">New session</button> <button id="s-open">Open a saved session…</button></div></div>' + interruptedBanner();
      $("#s-new").onclick = newSession; $("#s-open").onclick = sessionsDialog; bindInterrupted();
      return;
    }
    v.innerHTML = interruptedBanner() + '<div class="card" id="c-setup"></div><div class="card" id="c-search"></div><div id="c-results"></div><div id="c-staging"></div><div id="c-txns"></div>';
    bindInterrupted();
    buildSetup(); buildSearch(); renderResults(); renderStaging(); renderTxns();
  }

  function interruptedBanner() {
    if (!S.interrupted.length) return "";
    return '<div class="box warn" id="int-banner"><b>' + S.interrupted.length + ' approval step' + (S.interrupted.length === 1 ? " was" : "s were") + ' interrupted.</b> ' +
      'Approved stopped part-way through (for example a crash or power cut). Nothing was lost; check and finish safely. <button class="small" id="int-open" style="margin-left:8px">Review…</button></div>';
  }
  function bindInterrupted() { var b = $("#int-open"); if (b) b.onclick = function () { interruptedDialog(); }; }

  async function newSession() {
    try {
      applySession(await rpc("session_new", {}));
      S.sessions = (await rpc("session_list")).sessions;
      S.shotFilter = ""; S.previews = {};
      var s = S.sess.setup || {};
      if (!s.date) await rpc("setup_save", { setup: { date: mdyToISO(todayMDY()) } });
      await refreshSession(); await loadDrives(); render();
    } catch (e) { fail(e); }
  }

  // ---- Setup
  function buildSetup() {
    var s = S.sess.setup || {};
    var c = $("#c-setup");
    c.innerHTML = '<h2>Setup <span class="spacer"></span><span class="note" id="su-state"></span></h2><div class="body">' +
      '<div class="grid2">' +
      '<div class="field"><label>Property / Publication</label><input type="text" id="su-prop" value="' + esc(s.property || "") + '" placeholder="e.g. Spring Gala"></div>' +
      '<div class="field"><label>Date of Approval (MM/DD/YYYY)</label><input type="text" id="su-date" value="' + esc(isoToMDY(s.date || "")) + '" placeholder="MM/DD/YYYY"></div>' +
      '<div class="field" style="max-width:240px"><label>Approval Terminal</label><input type="text" id="su-term" maxlength="6" value="' + esc(s.terminal || "") + '" placeholder="e.g. JS"><div class="hint" id="su-ex"></div></div>' +
      '</div>' +
      '<div class="field wide" style="margin-left:0"><label>Notes (optional, goes on a new line in Special Instructions)</label><textarea id="su-notes">' + esc(s.notes || "") + '</textarea></div>' +
      '<div class="field wide" style="margin-left:0"><label>What will be written</label><div class="preview-line" id="su-prev"></div></div>' +
      '<div id="su-prob"></div></div>';
    ["su-prop", "su-date", "su-term", "su-notes"].forEach(function (id) { $("#" + id).addEventListener("change", saveSetup); $("#" + id).addEventListener("input", updatePreview); });
    updatePreview(); showSetupState(null);
  }
  function setupValues() {
    return { property: $("#su-prop").value, date: mdyToISO($("#su-date").value), terminal: $("#su-term").value.trim().toUpperCase(), notes: $("#su-notes").value };
  }
  function updatePreview() {
    var v = setupValues(), d = isoToMDY(v.date);
    var t = "Approved by " + (v.terminal || "[Terminal]") + " for " + (v.property || "[Property]") + " on " + (d || "[MM/DD/YYYY]") + ".";
    var n = (v.notes || "").trim();
    $("#su-prev").innerHTML = "<b>Special Instructions</b>\n" + esc(t + (n ? "\n" + n : "")) + "\n\n<b>Rating</b> 5 stars    <b>File name</b> existing name + <b>_" + esc(v.terminal || "XX") + " Appd</b>";
    $("#su-ex").textContent = "File names end _" + (v.terminal || "XX") + " Appd";
  }
  // Saves are chained so two quick edits can never reach the server (or the screen) out of order.
  var setupChain = Promise.resolve();
  function saveSetup() {
    setupChain = setupChain.then(async function () {
      var v = setupValues();
      try {
        var r = await rpc("setup_save", { setup: v });
        S.sess.setup = r.setup; S.sess.setup_ok = !r.problems.length;
        var t = $("#su-term");                         // tidy the box (upper case) only if it still holds what was saved
        if (t && document.activeElement !== t && t.value.trim().toUpperCase() === (v.terminal || "")) t.value = r.setup.terminal || "";
        updatePreview(); showSetupState(r); renderActionBar();
      } catch (e) { fail(e); }
    });
    return setupChain;
  }
  function showSetupState(r) {
    var probs = r ? r.problems : [];
    $("#su-prob").innerHTML = probs.length ? '<div class="problem">' + probs.map(esc).join("<br>") + "</div>" : "";
    $("#su-state").textContent = S.sess.setup_ok && !probs.length ? "Setup complete" : "";
  }

  // ---- Search
  async function loadDrives() { try { S.drives = (await rpc("drives")).drives; } catch (e) { S.drives = []; } }
  function buildSearch() {
    var se = S.sess.search || {};
    var c = $("#c-search");
    c.innerHTML = '<h2>Find the shot <span class="spacer"></span><button class="small" id="dr-refresh">Refresh drives</button></h2><div class="body">' +
      '<div class="grid2"><div class="field"><label>Shot number</label><input type="text" id="se-shot" value="' + esc(se.shot || "") + '" placeholder="e.g. _ABC1234" autocomplete="off" spellcheck="false"></div>' +
      '<div class="field" style="flex:2 1 320px"><label>Also search</label><div class="drives" id="se-drives"></div></div></div>' +
      '<label class="chk"><input type="checkbox" id="se-extra"' + (se.include_extra ? " checked" : "") + '> Also include PDF and JPG files</label>' +
      '<div style="margin-top:10px"><button class="primary" id="se-go">Search</button><button id="se-cancel" style="display:none">Cancel search</button> <span class="note" id="se-note">Searches Elvis (the folders set in Settings), PhotoLab\u2019s Archives (Find Anything indexes), the checked drives and this Mac.</span></div>' +
      '<div class="bar indet" id="se-bar" style="display:none"><div></div></div><div class="srcs" id="se-srcs"></div></div>';
    drawDrives();
    $("#se-go").onclick = startSearch; $("#se-cancel").onclick = cancelSearch;
    $("#se-shot").addEventListener("keydown", function (e) { if (e.key === "Enter") startSearch(); });
    $("#dr-refresh").onclick = async function () { var keep = checkedDrives(), dirs = smbDirs(); await loadDrives(); S.drives.forEach(function (d) { d.checked = keep.indexOf(d.path) >= 0 || d.checked; if (dirs[d.path]) d.smb_dir = dirs[d.path]; if (d.smb && !d.smb_dir) d.checked = false; }); drawDrives(); toast("Drive list refreshed."); };
    drawSources();
  }
  function drawDrives() {
    var el = $("#se-drives");
    if (!el) return;
    el.innerHTML = S.drives.length ? S.drives.map(function (d, i) {
      var where = d.smb ? "<small>network share" + (d.checked && d.smb_dir ? " · searching " + esc(d.smb_dir.slice(d.path.length + 1)) + ' <a href="#" data-chg="' + i + '">change</a>' : " · pick a folder") + "</small>" : "<small>" + bytes(d.free) + " free</small>";
      return '<label class="drive"><input type="checkbox" data-drive="' + esc(d.path) + '" data-i="' + i + '"' + (d.checked ? " checked" : "") + '> <b>' + esc(d.name) + "</b>" + where + "</label>";
    }).join("") : '<span class="note">No external drives are mounted. The startup disk and Elvis are always searched.</span>';
    wireDrives();
  }
  // Network (SMB) shares are only searched inside ONE folder you pick, never from the top of the share.
  function pickShareFolder(drive) {
    var cur = drive.path, root = drive.path;
    return modal({
      title: "Choose a folder on " + drive.name,
      html: '<p class="note">This is a network share, so searching all of it would be very slow. Open folders to find the one to search, then press “Choose this folder”. Everything inside it is searched. The top of the share can’t be chosen.</p>' +
        '<div class="crumbs" id="fp-crumb"></div><div class="fp-list" id="fp-list"></div>',
      buttons: [{ label: "Cancel", value: function () { return null; } },
        { label: "Choose this folder", primary: true, id: "fp-choose", value: function () {
            if (cur === root) { toast("Open a folder inside " + drive.name + " first. The top of the share can’t be searched."); return false; }
            return cur; } }],
      onOpen: function (bd) {
        async function open(path) {
          var crumb = $("#fp-crumb", bd), list = $("#fp-list", bd);
          list.innerHTML = '<div class="note">Loading…</div>';
          try {
            var r = await rpc("dir_list", { path: path });
            cur = r.path;
            var rel = cur.length > root.length ? cur.slice(root.length).split("/").filter(Boolean) : [], acc = root, h = '<a href="#" data-p="' + esc(root) + '">' + esc(drive.name) + "</a>";
            rel.forEach(function (x) { acc += "/" + x; h += ' / <a href="#" data-p="' + esc(acc) + '">' + esc(x) + "</a>"; });
            crumb.innerHTML = h;
            $$("a[data-p]", crumb).forEach(function (a) { a.onclick = function (e) { e.preventDefault(); open(a.getAttribute("data-p")); }; });
            list.innerHTML = r.folders.length ? r.folders.map(function (f) { return '<div class="fp-row" data-p="' + esc(f.path) + '">📁 ' + esc(f.name) + "</div>"; }).join("") : '<div class="note">No sub-folders here. You can choose this folder.</div>';
            $$(".fp-row", list).forEach(function (row) { row.onclick = function () { open(row.getAttribute("data-p")); }; });
          } catch (e) { list.innerHTML = '<div class="problem">' + esc(e.message || String(e)) + "</div>"; }
        }
        open(root);
      }
    });
  }
  async function onDriveToggle(i, box) {
    var d = S.drives[i];
    if (!d.smb) { d.checked = box.checked; return; }
    if (!box.checked) { d.checked = false; drawDrives(); return; }
    var chosen = await pickShareFolder(d);
    if (chosen) { d.checked = true; d.smb_dir = chosen; } else { d.checked = false; }
    drawDrives();
  }
  function smbDirs() { var o = {}; (S.drives || []).forEach(function (d) { if (d.smb && d.checked && d.smb_dir) o[d.path] = d.smb_dir; }); return o; }
  function wireDrives() {
    $$("[data-drive]").forEach(function (x) { x.onchange = function () { onDriveToggle(+x.getAttribute("data-i"), x); }; });
    $$("[data-chg]").forEach(function (a) { a.onclick = async function (e) { e.preventDefault(); var d = S.drives[+a.getAttribute("data-chg")]; var c = await pickShareFolder(d); if (c) { d.smb_dir = c; drawDrives(); } }; });
  }
  function checkedDrives() { return $$("[data-drive]").filter(function (x) { return x.checked; }).map(function (x) { return x.getAttribute("data-drive"); }); }
  async function startSearch() {
    var shot = $("#se-shot").value.trim();
    try {
      var r = await rpc("search_start", { shot: shot, drives: checkedDrives(), include_extra: $("#se-extra").checked, smb_dirs: smbDirs() });
      if (r.missing_drives && r.missing_drives.length) toast("Not mounted, skipped: " + r.missing_drives.join(", "));
      S.search = { running: true, sources: [], stage: "searching", compare: null, cursor: 0 };
      S.shotFilter = shot;
      pollSearch();
      drawSources();
    } catch (e) { fail(e); }
  }
  async function cancelSearch() { try { await rpc("search_cancel"); toast("Search stopped. Results found so far are kept."); } catch (e) { fail(e); } }
  async function pollSearch() {
    var guard = 0;
    while (S.search.running && guard++ < 100000) {
      try {
        var p = await rpc("search_poll", { cursor: 0 });
        if (p.idle) { S.search.running = false; break; }
        S.search.sources = p.sources || []; S.search.stage = p.stage; S.search.compare = p.compare;
        await refreshSession();
        if (S.tab === "work") { drawSources(); renderResults(); renderActionBar(); }
        if (p.done) { S.search.running = false; break; }
      } catch (e) { S.search.running = false; fail(e); break; }
      await sleep(350);
    }
    if (S.tab === "work") { drawSources(); renderResults(); renderActionBar(); }
  }
  function drawSources() {
    var run = S.search.running;
    var go = $("#se-go"), cn = $("#se-cancel"), bar = $("#se-bar"), el = $("#se-srcs");
    if (!go) return;
    go.disabled = run; cn.style.display = run ? "" : "none"; bar.style.display = run ? "" : "none";
    var st = { queued: "waiting", running: "searching", done: "done", error: "problem", cancelled: "stopped", skipped: "skipped" };
    var html = (S.search.sources || []).map(function (s) {
      return '<span class="chip ' + esc(s.state) + '" title="' + esc(s.error || "") + '">' + esc(s.label) + ": " + esc(st[s.state] || s.state) + " · " + s.found + " found" + (s.state === "running" ? (s.note ? " · " + esc(s.note) : " · " + s.scanned + " scanned") : "") + (s.error ? " — " + esc(s.error) : "") + "</span>";
    }).join("");
    if (run && S.search.stage === "comparing") html += '<span class="chip running">Comparing copies (checking file contents)…</span>';
    el.innerHTML = html;
  }

  // ---- Results (side-by-side comparison)
  function renderResults() {
    var host = $("#c-results");
    if (!host) return;
    var list = visibleAssets();
    if (!S.sess.assets.length) { host.innerHTML = S.search.running ? "" : '<div class="empty">Nothing found yet. Enter a shot number above and search.</div>'; return; }
    var sh = shots();
    var filter = sh.length > 1 ? '<div style="margin-bottom:8px" class="note">Showing <select id="shotsel" style="width:auto;display:inline-block"><option value="">all shots</option>' + sh.map(function (x) { return '<option' + (x === S.shotFilter ? " selected" : "") + ">" + esc(x) + "</option>"; }).join("") + "</select></div>" : "";
    var ncopies = list.length;
    host.innerHTML = '<div class="banner">Compare assets against hard copy submission<small>' + ncopies + " file" + (ncopies === 1 ? "" : "s") + " found. Open or reveal each one, compare it with the printed submission, then mark it VERIFIED or WRONG. Nothing changes on disk until you press Approve.</small></div>" +
      filter + '<div class="scroller" id="scroller">' + list.map(cardHTML).join("") + "</div>";
    var ss = $("#shotsel"); if (ss) ss.onchange = function () { S.shotFilter = ss.value; renderResults(); };
    loadPreviews();
    renderStaging();
  }
  function cardHTML(a) {
    var cls = a.status === "verified" ? "verified" : a.status === "wrong" ? "wrong" : "";
    if (a.loc_state === "approved") cls = "approved";
    var pills = [];
    pills.push('<span class="pill ' + (a.source === "elvis" ? "elvis" : "") + '">' + (a.source === "elvis" ? "ELVIS" : esc((a.source_label || "This Mac").toUpperCase())) + "</span>");
    pills.push('<span class="pill">' + esc((a.type || "").toUpperCase()) + "</span>");
    if (a.link === "identical") pills.push('<span class="pill link" title="Identical content (SHA-256)">IDENTICAL COPY</span>');
    if (a.link === "probable") pills.push('<span class="pill warn" title="Same name and size as a copy on another system; contents not compared">PROBABLE MATCH</span>');
    if (a.name_conflict) pills.push('<span class="pill bad" title="Another copy has this file name but different content">SAME NAME, DIFFERENT FILE</span>');
    if (a.already_approved) pills.push('<span class="pill warn">ALREADY HAS APPD SUFFIX</span>');
    if (a.already_approved && a.missing && a.missing.length) pills.push('<span class="pill bad" title="Approving adds only these; the name is not changed">MISSING: ' + esc(a.missing.join(", ").toUpperCase()) + "</span>");
    if (a.loc_state === "approved") pills.push('<span class="pill ok">APPROVED</span>');
    else if (a.loc_state === "rolled_back") pills.push('<span class="pill warn" title="A restored copy of the original was made; the approved file was kept">ROLLED BACK</span>');
    else if (a.loc_state === "failed" || a.loc_state === "attention") pills.push('<span class="pill bad">NEEDS ATTENTION</span>');
    if (a.status === "verified") pills.push('<span class="pill ok">VERIFIED</span>');
    if (a.status === "wrong") pills.push('<span class="pill bad">WRONG</span>');
    var psb = "", tw = a.twin || null;
    if (a.type === "psb") {
      if (tw && tw.state === "found") psb = '<div class="psb"><h5>PSB FILE DETECTED' + (a.source === "elvis" ? " (ELVIS)" : "") + '</h5><p>' + esc(tw.text) + "</p></div>";
      else if (tw && tw.state) psb = '<div class="psb bad" data-twin="missing"><h5>PSB WITHOUT A FLAT PSD TWIN</h5><p>' + esc(tw.text || "") + "</p></div>";
      else psb = '<div class="psb"><h5>PSB FILE DETECTED' + (a.source === "elvis" ? " (ELVIS)" : "") + '</h5><p>A PSB needs a flat PSD twin in the same folder (same name, or the name ending in _Flat). VERIFIED looks for it: the twin gets the metadata, and both files get the approval name.</p></div>';
    } else if (a.type === "psd" && tw && tw.state === "found") {
      psb = '<div class="psb"><h5>FLAT PSD TWIN OF A PSB</h5><p>' + esc(tw.text) + "</p></div>";
    }
    var done = a.loc_state === "approved", rolled = a.loc_state === "rolled_back";
    var main;
    if (done) main = '<div class="r1"><button disabled>Approved</button></div>';
    else if (rolled) main = '<div class="r1"><button disabled>Rolled back</button></div>';
    else if (a.status === "verified" || a.status === "wrong") main = '<div class="r1"><button data-act="undo" data-id="' + esc(a.id) + '">Undo ' + (a.status === "verified" ? "VERIFIED" : "WRONG") + "</button></div>";
    else main = '<div class="r1"><button class="ok" data-act="verify" data-id="' + esc(a.id) + '">VERIFIED</button><button class="wrong" data-act="wrong" data-id="' + esc(a.id) + '">WRONG</button></div>';
    return '<div class="asset ' + cls + '" data-asset="' + esc(a.id) + '"><div class="thumb" id="th-' + esc(a.id) + '">Loading preview…</div><div class="badges">' + pills.join("") + "</div>" +
      '<div class="ab"><div class="nm">' + esc(a.name) + '</div><div class="kv">' +
      "<div><b>Where</b>" + esc(a.source === "elvis" ? "Elvis: " + (a.path || "") : (a.path || "")) + "</div>" +
      "<div><b>Created</b>" + esc(when(a.btime)) + "</div><div><b>Modified</b>" + esc(when(a.mtime)) + "</div>" +
      "<div><b>Size</b>" + esc(bytes(a.size)) + "</div><div><b>Owner</b>" + esc(a.owner || "unavailable") + "</div></div></div>" + psb +
      '<div class="btns">' + main + '<div class="r2"><button class="small" data-act="open" data-id="' + esc(a.id) + '">Open</button><button class="small" data-act="reveal" data-id="' + esc(a.id) + '">Reveal</button>' + (a.loc_state === "approved" ? "" : '<button class="small" data-act="remove" data-id="' + esc(a.id) + '" title="Take this file off the results list. The file itself is not touched.">Remove</button>') + '</div></div></div>';
  }
  var previewQueue = [], previewBusy = 0;
  function loadPreviews() {
    visibleAssets().forEach(function (a) {
      var el = $("#th-" + cssId(a.id));
      if (!el) return;
      if (S.previews[a.id] !== undefined) { drawPreview(a.id); return; }
      if (previewQueue.indexOf(a.id) < 0) previewQueue.push(a.id);
    });
    pumpPreviews();
  }
  function cssId(id) { return String(id).replace(/[^A-Za-z0-9_-]/g, function (c) { return "\\" + c; }); }
  function drawPreview(id) {
    var el = document.getElementById("th-" + id);
    if (!el) return;
    var d = S.previews[id];
    el.innerHTML = d ? '<img alt="" src="' + d + '">' : "No preview available";
  }
  function pumpPreviews() {
    while (previewBusy < 2 && previewQueue.length) {
      (function (id) {
        previewBusy++;
        rpc("preview", { asset_id: id }).then(function (r) { S.previews[id] = r.data_url || null; }, function () { S.previews[id] = null; })
          .then(function () { previewBusy--; drawPreview(id); pumpPreviews(); });
      })(previewQueue.shift());
    }
  }

  // card buttons
  document.addEventListener("click", function (e) {
    var b = e.target.closest ? e.target.closest("[data-act]") : null;
    if (!b || b.disabled) return;
    var act = b.getAttribute("data-act"), id = b.getAttribute("data-id");
    if (act === "verify") markAsset(id, "verified");
    else if (act === "wrong") markAsset(id, "wrong");
    else if (act === "undo") markAsset(id, "unprocessed");
    else if (act === "open") openAsset(id);
    else if (act === "reveal") revealAsset(id);
    else if (act === "remove") removeAsset(id);
  });

  async function markAsset(id, status) {
    try {
      var r = await rpc("verify", { asset_id: id, status: status });
      await refreshSession(); renderResults(); renderActionBar();
      if (r.skipped && r.skipped.length) toast(r.skipped.map(function (x) { return x.why; }).join(" "));
      else if (r.incomplete && r.incomplete.length && r.note) toast(r.note);
      else if (r.note && status === "verified") toast(r.note);
      else if (r.changed && r.changed.length > 1) toast(r.changed.length + " identical copies were marked together.");
    } catch (e) { fail(e); }
  }
  async function removeAsset(id) {
    try {
      await rpc("remove_asset", { asset_id: id });
      await refreshSession(); renderResults(); renderActionBar();
      toast("Removed from the results. The file itself was not touched.");
    } catch (e) { fail(e); }
  }
  async function openAsset(id) {
    try {
      var r = await rpc("open_asset", { asset_id: id });
      if (r.job) { toast("Downloading from Elvis to open it…"); var res = await runJob("Downloading from Elvis", Promise.resolve(r)); toast("Opened a verified copy downloaded from Elvis."); }
      else toast("Opened.");
    } catch (e) { fail(e); }
  }
  async function revealAsset(id) {
    try {
      var r = await rpc("reveal_asset", { asset_id: id });
      if (r.elvis_path) toast("Elvis path" + (r.copied ? " copied" : "") + ": " + r.elvis_path);
    } catch (e) { fail(e); }
  }

  // ---- action bar
  function counts() {
    var c = { verified: 0, wrong: 0, unprocessed: 0, approved: 0 };
    assets().forEach(function (a) { if (a.loc_state === "approved") c.approved++; else c[a.status === "verified" ? "verified" : a.status === "wrong" ? "wrong" : "unprocessed"]++; });
    c.staged = (S.staging && S.staging.count) || 0;
    return c;
  }
  function renderActionBar() {
    var el = $("#actionbar");
    if (S.tab !== "work" || !S.sess) { el.style.display = "none"; return; }
    el.style.display = "flex";
    var c = counts();
    el.innerHTML = '<div class="cnt"><b>' + c.staged + "</b> staged · <b>" + c.wrong + "</b> wrong · <b>" + c.unprocessed + "</b> not yet marked" + (c.approved ? " · <b>" + c.approved + "</b> approved" : "") + '</div><div class="spacer"></div>' +
      '<button class="primary" id="ab-approve"' + (c.staged && S.sess.setup_ok ? "" : " disabled") + ">Process " + (c.staged || "") + " staged file" + (c.staged === 1 ? "" : "s") + "…</button>";
    $("#ab-approve").onclick = processFlow;
    $("#ab-approve").title = !S.sess.setup_ok ? "Finish Setup first" : (c.staged ? "" : "Mark the approved files VERIFIED to stage them");
  }

  // ------------------------------------------------------------------ staging area
  async function renderStaging() {
    var host = $("#c-staging");
    if (!host || !S.sess) return;
    var st;
    try { st = await rpc("staging"); } catch (e) { return; }
    S.staging = st;
    renderActionBar();
    if (!st.count && !st.unfinished.length) { host.innerHTML = ""; return; }
    function row(x, unfinished) {
      var tw = x.twin || {}, twl = "";
      if (x.type === "psb") twl = tw.state === "found" ? '<div class="tw">Flat PSD twin: <b class="sel">' + esc(tw.name) + "</b> (gets the metadata; both are renamed)</div>" : '<div class="tw bad">' + esc(tw.text || "No flat PSD twin found yet.") + "</div>";
      else if (x.type === "psd" && tw.state === "found") twl = '<div class="tw">Flat twin of the PSB <b class="sel">' + esc(tw.name) + "</b> (the PSB is renamed with it)</div>";
      return '<div class="stg-row"><span class="pill ' + (x.source === "elvis" ? "elvis" : "") + '">' + (x.source === "elvis" ? "ELVIS" : "LOCAL") + '</span><span class="pill">' + esc((x.type || "").toUpperCase()) + "</span>" +
        '<div class="grow"><div class="nm2 sel">' + esc(x.name) + '</div><div class="note mono sel">' + esc(x.path || "") + "</div>" + twl + (unfinished && x.note ? '<div class="tw bad">' + esc(x.note) + "</div>" : "") + "</div>" +
        (unfinished ? "" : '<button class="small" data-unstage="' + esc(x.id) + '">Remove from staging</button>') + "</div>";
    }
    host.innerHTML = '<div class="card" id="staging"><h2>Staging area <span class="note" style="margin-left:8px">' + st.count + " file" + (st.count === 1 ? "" : "s") + " ready</span></h2><div class=\"body\">" +
      (st.count ? '<p class="note">Files marked VERIFIED wait here, across searches, until you process them. Nothing has been changed yet.</p>' + st.items.map(function (x) { return row(x, false); }).join("") +
        '<div style="margin-top:10px"><button class="primary" id="stg-go"' + (S.sess.setup_ok ? "" : " disabled") + ">Process " + st.count + " staged file" + (st.count === 1 ? "" : "s") + "…</button></div>" : '<p class="note">Nothing staged. Mark approved files VERIFIED to add them here.</p>') +
      (st.unfinished.length ? '<h4 style="margin:14px 0 4px;font-size:12px;color:var(--muted)">NOT FINISHED IN AN EARLIER RUN (not included again; use Retry under Approvals in this session)</h4>' + st.unfinished.map(function (x) { return row(x, true); }).join("") : "") +
      "</div></div>";
    $$("[data-unstage]", host).forEach(function (b) { b.onclick = function () { markAsset(b.getAttribute("data-unstage"), "unprocessed"); }; });
    var g = $("#stg-go", host); if (g) g.onclick = processFlow;
  }

  // ------------------------------------------------------------------ approval flow
  function statusPill(st, label) { return '<span class="st ' + esc(st) + '">' + esc(label || st) + "</span>"; }
  function itemRow(it, forReview) {
    var loc = it.role === "elvis" ? (it.type === "psb" ? "Elvis PSB" : "Elvis") : it.role === "psd_sister" ? "Flat PSD twin (gets the metadata)" : it.role === "psb_rename" ? "PSB (name only)" : it.role === "psb_offline" ? "PSB" : "Local file";
    var ch = [];
    if (it.role === "elvis" && it.elvis) {
      ch.push("Status: " + esc(it.elvis.status[0] == null ? "(empty)" : it.elvis.status[0]) + '<span class="arrow">→</span>' + esc(it.elvis.status[1]));
      ch.push("Approval state: " + esc(it.elvis.approval_state[0] == null ? "(empty)" : it.elvis.approval_state[0]) + '<span class="arrow">→</span>' + esc(it.elvis.approval_state[1]));
      ch.push("Approval Comment set");
      if (it.elvis.archive_reserved) ch.push("Archive Reserved: " + esc(it.elvis.archive_reserved[0] == null || it.elvis.archive_reserved[0] === "" ? "(empty)" : it.elvis.archive_reserved[0]) + '<span class="arrow">→</span>' + esc(it.elvis.archive_reserved[1]));
      if (it.elvis.rating) ch.push("Star rating: " + esc(it.elvis.rating[0] == null || it.elvis.rating[0] === "" ? "none" : it.elvis.rating[0]) + '<span class="arrow">→</span>' + esc(it.elvis.rating[1]) + " stars");
    } else if (it.rename_only) {
      ch.push("Name only. Pixels and metadata are not changed.");
      if (it.twin) ch.push("Metadata goes on " + esc(it.twin.name));
    } else if (it.rating) {
      ch.push("Rating: " + esc(it.rating[0] == null ? "none" : it.rating[0]) + '<span class="arrow">→</span>5 stars');
      ch.push("Special Instructions set");
    }
    var msg = "";
    if (it.status === "prepared" && it.missing && it.missing.length) msg += '<div style="color:var(--warn);margin-top:4px">Already named as approved: only the missing ' + esc(it.missing.join(" and ")) + " will be added. The name is not changed.</div>";
    if (it.error) msg += '<div style="color:var(--bad);margin-top:4px">' + esc(it.error) + "</div>";
    (it.warnings || []).forEach(function (w) { msg += '<div style="color:var(--warn);margin-top:4px">' + esc(w) + "</div>"; });
    return "<tr><td>" + esc(loc) + '<div class="note">' + esc(it.type ? it.type.toUpperCase() : "") + "</div></td><td><div>" + esc(it.from_name) + '</div><div><span class="arrow">→</span><b>' + esc(it.to_name || "") + "</b></div>" +
      '<div class="note mono">' + esc(it.path || "") + "</div></td><td>" + ch.join("<br>") + msg + (forReview && it.backup_path ? '<div class="note mono" style="margin-top:4px">Backup: ' + esc(it.backup_path) + "</div>" : "") + "</td><td>" + statusPill(it.status, it.label) + "</td></tr>";
  }
  // ---- Process staged files: four questions, review, one run
  var STEP_INFO = {
    final: { q: "Where should all PSDs and PSBs go?", hint: "A Final Files folder is made inside the folder you choose. Approved JPGs go there too.", label: "PSDs and PSBs" },
    pdfs: { q: "Where should all PDFs go?", hint: "The approved PDFs go straight into this folder.", label: "PDFs" },
    job: { q: "Where should all files be copied to for the local job folder?", hint: "All files (PSDs, PSBs and PDFs) are copied into a subfolder named like the Final Files folder.", label: "Job folder", skip: true },
    drive: { q: "Where should all files be copied to for the transfer drive?", hint: "All files (PSDs, PSBs and PDFs) are copied into a subfolder named like the Final Files folder.", label: "Transfer drive", skip: true }
  };
  async function askFolder(step, steps, idx, state) {
    var inf = STEP_INFO[step];
    var dir = state.dirs[step] != null ? state.dirs[step] : (state.defaults[step] || "");
    var chk = null;
    function stepsBar() { return '<div class="wiz-steps">' + steps.map(function (k, i) { return '<span class="' + (i === idx ? "on" : i < idx ? "done" : "") + '">' + (i + 1) + ". " + esc(STEP_INFO[k].label) + "</span>"; }).join("") + "</div>"; }
    function detail() {
      if (!chk) return "";
      if (!chk.ok) return '<div class="box bad" id="wz-prob">' + esc(chk.problem) + "</div>";
      var h = "";
      if (step === "final" && chk.folder) {
        h += '<div class="box ok">Will create <span class="mono sel">' + esc(chk.folder.new_folder) + "</span>" + (chk.folder.exists ? '<div style="margin-top:6px"><label class="chk"><input type="radio" name="wz-mode" value="new"' + (state.mode !== "merge" ? " checked" : "") + '> a new dated folder (shown above)</label><label class="chk"><input type="radio" name="wz-mode" value="merge"' + (state.mode === "merge" ? " checked" : "") + '> add into the existing <span class="mono">Final Files</span> folder (a file with the same name is never replaced)</label></div>' : "") + "</div>";
      }
      if (step === "final" || step === "pdfs") {
        var parts = [];
        if (chk.n_move) parts.push("<b>" + chk.n_move + "</b> on the same disk will be <b>moved</b>");
        if (chk.n_copy) parts.push("<b>" + chk.n_copy + "</b> on other disks will be <b>copied</b> and checked");
        if (chk.n_elvis) parts.push("<b>" + chk.n_elvis + "</b> from Elvis will be downloaded and checked");
        if (parts.length) h += '<p class="note">' + parts.join("; ") + ". Nothing is ever replaced.</p>";
        if (chk.n_copy) h += '<div class="box"><label class="chk"><input type="checkbox" id="wz-del"' + (state.del[step] ? " checked" : "") + "> <span>After each copy is verified, <b>move the original to the Trash</b> (" + chk.n_copy + ")</span></label>" +
          '<div class="note" style="margin-left:22px">Only if the copy is re-checked byte for byte at that moment and Approved’s verified backup still exists, never when the copy is on a network share. Otherwise the original stays.</div></div>';
      } else h += '<div class="box ok">Files will be copied into <span class="mono sel">' + esc((dir.replace(/\/+$/, "") || "") + "/" + (state.subName || "Final Files")) + "</span></div>";
      return h;
    }
    function body() { return stepsBar() + '<p class="wiz-q">' + esc(inf.q) + '</p><p class="note">' + esc(inf.hint) + '</p><div class="row" style="border:0;padding:4px 0"><div class="ctl"><input type="text" id="wz-dir" value="' + esc(dir) + '" placeholder="Choose a folder"></div><button class="small" id="wz-choose">Choose…</button></div><div id="wz-detail">' + detail() + "</div>"; }
    async function check(bd) {
      try { chk = await rpc("process_check", { step: step, dir: dir, dirs: state.dirs }); } catch (e) { chk = { ok: false, problem: e.message }; }
      keep(bd); $("#wz-detail", bd).innerHTML = detail(); wireDetail(bd);
    }
    function keep(bd) { var dl = $("#wz-del", bd); if (dl) state.del[step] = dl.checked; var m = $("input[name=wz-mode]:checked", bd); if (m) state.mode = m.value; }
    function wireDetail(bd) { $$("input[name=wz-mode]", bd).forEach(function (r) { r.onchange = function () { state.mode = r.value; }; }); var dl = $("#wz-del", bd); if (dl) dl.onchange = function () { state.del[step] = dl.checked; }; }
    var buttons = [{ label: "Cancel", value: function () { return "cancel"; } }];
    if (idx > 0) buttons.push({ label: "Back", id: "wz-back", value: function (bd) { keep(bd); state.dirs[step] = dir; return "back"; } });
    if (inf.skip) buttons.push({ label: "Skip this copy", id: "wz-skip", value: function () { state.dirs[step] = ""; return "skip"; } });
    buttons.push({ label: idx === steps.length - 1 ? "Next: check files" : "Next", primary: true, id: "wz-next", value: function (bd) {
      keep(bd);
      if (!chk || !chk.ok || chk.dir !== dir) { check(bd); toast(chk && !chk.ok ? chk.problem : "Checking the folder…"); return false; }
      state.dirs[step] = dir; return "next";
    } });
    return modal({ title: "Process staged files", html: body(), cancel: "cancel", buttons: buttons, onOpen: function (bd) {
      var inp = $("#wz-dir", bd);
      inp.onchange = function () { dir = inp.value.trim(); check(bd); };
      $("#wz-choose", bd).onclick = async function () { try { var pth = await pickFolder(inf.q); if (pth) { dir = pth; inp.value = pth; check(bd); } } catch (e) { fail(e); } };
      if (dir) check(bd);
    } });
  }
  async function pickFolder(prompt) {
    var r = await HT.host("choose_files", { folders: true, multiple: false, create: true, prompt: prompt || "Choose a folder" });
    return r && r.paths && r.paths[0] ? r.paths[0] : "";
  }
  async function processFlow() {
    try {
      var st = await rpc("staging"); S.staging = st;
      if (!st.count) return info("Nothing staged", "<p>Mark the approved files VERIFIED first; they wait in the staging area until you process them.</p>");
      var s = S.settings || {}, cd = s.copy_dirs || {};
      var last = S.lastDirs || {};
      var state = { dirs: {}, del: {}, mode: "new", defaults: { final: last.final || s.final_dir || "", pdfs: last.pdfs || cd.pdfs || "", job: last.job != null ? last.job : (cd.job || ""), drive: last.drive != null ? last.drive : (cd.drives || "") } };
      var steps = ["final"].concat(st.pdfs ? ["pdfs"] : []).concat(["job", "drive"]);
      for (var i = 0; i < steps.length;) {
        var r = await askFolder(steps[i], steps, i, state);
        if (r === "cancel" || r == null) return;
        if (r === "back") { i--; continue; }
        if (steps[i] === "final" && state.dirs.final) {
          try { var c = await rpc("process_check", { step: "final", dir: state.dirs.final }); state.subName = c.folder && (state.mode === "merge" ? "Final Files" : c.folder.new_folder.split("/").pop()); } catch (e) { /* shown at the end */ }
        }
        i++;
      }
      S.lastDirs = Object.assign({}, state.dirs);          // prefilled next time, even if this run is cancelled
      var sum = await runJob("Checking and backing up…", rpc("approve_prepare"), { cancellable: true });
      var go = await reviewDialog(sum, state, steps);
      if (go !== true) { await syncAfter(); return; }
      var req = { txn_id: sum.txn.id, dirs: state.dirs, final_mode: state.mode, delete_originals: { other: !!state.del.final, pdf: !!state.del.pdfs } };
      var res = await runJob("Approving and copying…", rpc("process_run", req), { cancellable: true, overall: "bytes", wide: true });
      await processReport(res);
    } catch (e) { fail(e); await syncAfter(); }
  }
  function destBox(state, steps) {
    var rows = steps.map(function (k) { var d = state.dirs[k]; return "<tr><td>" + esc(STEP_INFO[k].label) + '</td><td class="mono sel">' + (d ? esc(d) + (k === "final" ? "/" + esc(state.subName || "Final Files") : k === "pdfs" ? "" : "/" + esc(state.subName || "Final Files")) : '<span class="note">skipped</span>') + "</td></tr>"; }).join("");
    return '<table class="t" style="margin:6px 0 10px"><tr><th>What</th><th>Goes to</th></tr>' + rows + "</table>";
  }
  async function reviewDialog(sum, state, steps) {
    var ready = sum.items.filter(function (i) { return i.status === "prepared"; });
    var html = '<p>Every file below was checked and <b>backed up</b> (copy verified byte for byte) before anything changes. Nothing is deleted or overwritten. Each file gets <b>_' + esc(sum.txn.initials) + ' Appd</b> added to its name, then the files are collected and copied as shown.</p>' +
      destBox(state, steps) +
      '<div class="box"><div class="note">Special Instructions / Approval Comment</div><div class="sel" style="white-space:pre-wrap">' + esc(sum.txn.special_text || "") + "</div></div>" +
      '<table class="t"><tr><th>Where</th><th>File</th><th>Changes</th><th>State</th></tr>' + sum.items.map(function (i) { return itemRow(i, true); }).join("") + "</table>";
    var blocked = sum.items.length - ready.length;
    if (blocked) html += '<div class="box warn">' + blocked + " item" + (blocked === 1 ? " needs" : "s need") + " attention and will not be changed (reason in red). The others can go ahead.</div>";
    var clash = sum.clashes || [];
    if (clash.length) html += '<div class="box bad" id="rv-clash"><b>Two different files would get the same name in the same folder.</b> Take one of each out of the staging area (Remove from staging), then process again. Nothing was changed.<ul>' +
      clash.map(function (c) { return "<li><b class=\"sel\">" + esc(c.name) + "</b><br>" + c.paths.map(esc).join("<br>") + "</li>"; }).join("") + "</ul></div>";
    var canGo = ready.length && !clash.length;
    return modal({ title: canGo ? "Review before approving" : "Can't process yet", html: html, buttons: canGo ? [
      { label: "Cancel", value: function () { return null; } }, { label: "Approve and copy " + ready.length + " item" + (ready.length === 1 ? "" : "s"), primary: true, id: "go-commit", value: function () { return true; } }] :
      [{ label: "OK", primary: true, value: function () { return null; } }] });
  }
  async function syncAfter() {
    try { await refreshSession(); } catch (e) { /* ignore */ }
    try { S.settings = (await rpc("settings_get")).settings; } catch (e) { /* ignore */ }     // remembered folders
    renderResults(); renderTxns(); renderActionBar();
  }
  function phaseOk(res) {
    var a = res.approval ? res.approval.items.filter(function (i) { return i.status === "failed" || i.status === "attention" || i.status === "processing"; }) : [];
    var c = res.collect ? res.collect.results.filter(function (r) { return r.state === "failed" || r.state === "unavailable"; }) : [];
    var k = res.copy ? res.copy.results.reduce(function (n, r) { return n + r.failed; }, 0) : 0;
    return { approval: a, collect: c, copyFailed: k, any: a.length + c.length + k > 0 };
  }
  async function processReport(res) {
    for (;;) {
      await syncAfter();
      var bad = phaseOk(res), ap = res.approval ? res.approval.items : [];
      var nok = ap.filter(function (i) { return i.status === "approved"; }).length;
      var html = '<div class="box ' + (bad.any ? "warn" : "ok") + '"><b>' + (bad.any ? "Finished with problems." : "Everything was approved, collected and copied, and checked.") + "</b>" + (bad.any ? "<br>Retry is safe: finished steps are checked, not repeated." : "") + "</div>";
      html += '<h4 class="rp-h">1. Rename and metadata: ' + nok + " of " + ap.length + " done</h4>" + '<table class="t"><tr><th>Where</th><th>File</th><th>Result</th><th>State</th></tr>' + ap.map(function (i) { return itemRow(i, false); }).join("") + "</table>";
      if (res.collect) {
        var cs = res.collect.summary || {};
        html += '<h4 class="rp-h">2. Final Files' + (res.dirs && res.dirs.pdfs ? " and PDFs" : "") + ": " + (cs.collected || 0) + " placed" + (cs.moved ? " · " + cs.moved + " moved" : "") + (cs.copied_local ? " · " + cs.copied_local + " copied" : "") + (cs.downloaded ? " · " + cs.downloaded + " downloaded" : "") + (cs.originals_removed ? " · " + cs.originals_removed + " originals moved to the Trash" : "") + (cs.conflicts ? " · " + cs.conflicts + " name conflicts left alone" : "") + "</h4>" +
          '<div class="note mono sel">' + esc(res.collect.folder) + "</div>" + '<table class="t"><tr><th>File</th><th>Result</th><th>Where / detail</th></tr>' + res.collect.results.map(function (r) {
            var how = r.action === "move" ? "Moved (same disk), checked" : r.src_hash && r.src_hash === r.dst_hash ? "Copied and checked" : "";
            if (r.original_removed) how += ". Original moved to the Trash after verification.";
            if (r.remove_error) how += ". Original kept: " + r.remove_error;
            return "<tr><td>" + esc(r.dest_name || r.name || "") + "</td><td>" + statusPill(r.state, r.state) + '</td><td class="note">' + esc(r.error || how) + '<div class="mono">' + esc(r.dest || "") + "</div></td></tr>";
          }).join("") + "</table>";
      } else if (res.approval) html += '<h4 class="rp-h">2. Final Files: not started (nothing was approved)</h4>';
      if (res.copy) {
        html += '<h4 class="rp-h">3. Copies</h4><table class="t"><tr><th>Destination</th><th>Result</th></tr>' + res.copy.results.map(function (r) {
          var b = r.items.filter(function (x) { return x.state === "failed" || x.state === "conflict"; });
          return "<tr><td><b>" + (r.key === "job" ? "Job folder" : "Transfer drive") + '</b><div class="mono note sel">' + esc(r.folder) + "</div></td><td>" + r.copied + " copied · " + r.present + " already there" + (r.conflicts ? " · <b>" + r.conflicts + " name conflicts left alone</b>" : "") + (r.failed ? " · <b>" + r.failed + " failed</b>" : "") +
            b.map(function (x) { return '<div class="note" style="color:var(--bad)">' + esc(x.file) + ": " + esc(x.error || "") + "</div>"; }).join("") + "</td></tr>";
        }).join("") + "</table>";
      } else if (res.collect) html += '<h4 class="rp-h">3. Copies: skipped</h4>';
      var btns = [];
      if (res.collect && res.collect.folder) btns.push({ label: "Show Final Files", id: "rp-show", value: function () { return "reveal"; } });
      if (bad.any) btns.push({ label: "Retry unfinished", primary: true, id: "retry", value: function () { return "retry"; } });
      btns.push({ label: "Close", primary: !bad.any, id: "rp-close", value: function () { return "close"; } });
      var ch = await modal({ title: bad.any ? "Finished with problems" : "All done", html: html, buttons: btns });
      if (ch === "reveal") { try { await rpc("reveal_folder", { path: res.collect.folder }); } catch (e) { fail(e); } continue; }
      if (ch === "retry") { res = await runJob("Retrying…", rpc("process_run", { txn_id: res.txn_id }), { cancellable: true, overall: "bytes", wide: true }); continue; }
      break;
    }
  }
  // the older approval-only result dialog (approvals made before 1.1.5, retried from the list)
  async function commitResults(res) {
    for (;;) {
      await syncAfter();
      var bad = res.items.filter(function (i) { return i.status === "failed" || i.status === "attention"; });
      var ok = res.items.filter(function (i) { return i.status === "approved"; }).length;
      var html = '<div class="box ' + (bad.length ? "warn" : "ok") + '"><b>' + ok + " approved" + (bad.length ? ", " + bad.length + " not finished" : "") + "</b>" + (bad.length ? "<br>Retrying is safe: finished steps are checked, not repeated." : "<br>Everything was written and checked by reading it back.") + "</div>" +
        '<table class="t"><tr><th>Where</th><th>File</th><th>Result</th><th>State</th></tr>' + res.items.map(function (i) { return itemRow(i, false); }).join("") + "</table>";
      var btns = [{ label: "Close", value: function () { return "close"; } }];
      if (bad.length) btns.unshift({ label: "Retry unfinished", primary: true, id: "retry", value: function () { return "retry"; } });
      else btns[0].primary = true;
      var ch = await modal({ title: bad.length ? "Approval finished with problems" : "Approval complete", html: html, buttons: btns });
      if (ch === "retry") { res = await runJob("Retrying…", rpc("approve_commit", { txn_id: res.txn.id, only: bad.map(function (i) { return i.id; }) }), { cancellable: true }); continue; }
      break;
    }
  }

  // ---- this session's approvals
  async function renderTxns() {
    var host = $("#c-txns");
    if (!host || !S.sess) return;
    var t = S.sess.txns || [], cols = S.sess.collections || [];
    if (!t.length && !cols.length) { host.innerHTML = ""; return; }
    host.innerHTML = '<div class="card"><h2>Approvals in this session</h2><div class="body"><table class="t"><tr><th>When</th><th>State</th><th>Initials</th><th></th></tr>' +
      t.map(function (x) { return "<tr><td>" + esc(when(x.created)) + "</td><td>" + statusPill(x.state, x.state) + "</td><td>" + esc(x.initials) + '</td><td><button class="small" data-tx="report" data-id="' + esc(x.id) + '">Report</button> ' + ((x.processed ? x.incomplete : ["partial", "failed", "committing"].indexOf(x.state) >= 0) ? '<button class="small" data-tx="retry" data-processed="' + (x.processed ? 1 : 0) + '" data-id="' + esc(x.id) + '">Retry unfinished</button> ' : "") + (["committed", "partial", "committing"].indexOf(x.state) >= 0 ? '<button class="small danger" data-tx="rollback" data-id="' + esc(x.id) + '">Roll back…</button>' : "") + "</td></tr>"; }).join("") +
      "</table>" + (cols.length ? '<h4 style="margin:14px 0 6px;font-size:12px;color:var(--muted)">FINAL FILES FOLDERS</h4>' + cols.map(function (c) { return '<div class="row"><div class="ctl mono sel">' + esc(c.folder) + '</div><button class="small" data-tx="reveal" data-id="' + esc(c.folder) + '">Show</button></div>'; }).join("") : "") + "</div></div>";
  }
  document.addEventListener("click", function (e) {
    var b = e.target.closest ? e.target.closest("[data-tx]") : null;
    if (!b) return;
    var k = b.getAttribute("data-tx"), id = b.getAttribute("data-id");
    if (k === "report") txnReport(id); else if (k === "retry") retryTxn(id, b.getAttribute("data-processed") === "1"); else if (k === "rollback") rollbackFlow(id); else if (k === "reveal") rpc("reveal_folder", { path: id }).catch(fail);
  });
  async function retryTxn(id, processed) {
    try {
      if (processed) { var pr = await runJob("Retrying…", rpc("process_run", { txn_id: id }), { cancellable: true, overall: "bytes", wide: true }); return await processReport(pr); }
      var sum = await rpc("txn_get", { txn_id: id });
      var todo = sum.items.filter(function (i) { return i.status === "failed" || i.status === "attention" || i.status === "processing"; });
      if (!todo.length) return info("Nothing to retry", "<p>Every item in this approval is either approved or was stopped before anything changed (see the report).</p>");
      var res = await runJob("Retrying…", rpc("approve_commit", { txn_id: id, only: todo.map(function (i) { return i.id; }) }), { cancellable: true });
      await commitResults(res);
    } catch (e) { fail(e); await syncAfter(); }
  }
  async function txnReport(id) {
    try {
      var rows = (await rpc("audit", { kind: "transactions" })).rows, t = rows.filter(function (r) { return r.id === id; })[0];
      if (!t) return;
      await modal({ title: "Approval report", html: txnDetail(t), buttons: [{ label: "Close", primary: true, value: function () { return true; } }] });
    } catch (e) { fail(e); }
  }
  function txnDetail(t) {
    return '<div class="box"><b>' + esc(t.property) + "</b> · approved by " + esc(t.terminal) + " (" + esc(t.initials) + ") · date " + esc(isoToMDY(t.approval_date)) + " · " + statusPill(t.state, t.state) + '<div class="note">Recorded ' + esc(when(t.created)) + "</div></div>" +
      '<table class="t"><tr><th>File</th><th>Result</th><th>Fingerprints (SHA-256)</th></tr>' + t.items.map(function (i) {
        return '<tr><td class="sel"><div>' + esc(i.from_name) + '</div><div><span class="arrow">→</span><b>' + esc(i.to_name || "") + '</b></div><div class="note mono">' + esc(i.role === "elvis" ? "Elvis: " + (i.path || "") : (i.path || "")) + '</div></td><td>' + statusPill(i.status, i.label) + (i.error ? '<div style="color:var(--bad)">' + esc(i.error) + "</div>" : "") +
          '</td><td class="mono sel">original ' + esc(i.original_hash || "—") + "<br>backup " + esc(i.backup_hash || "—") + "<br>approved " + esc(i.approved_hash || "—") + (i.backup_path ? '<br><span class="note">backup file: ' + esc(i.backup_path) + "</span>" : "") + "</td></tr>";
      }).join("") + "</table>";
  }
  async function rollbackFlow(id) {
    try {
      var plans = (await rpc("rollback_plan", { txn_id: id })).plans;
      if (!plans.length) return info("Nothing to roll back", "<p>No approved items in this approval can be rolled back.</p>");
      var html = "<p>Roll back never deletes or overwrites anything. For a local file it makes a <b>restored copy</b> of the original (from the verified backup) in an <i>Approved Restored</i> folder next to it; the approved file stays. For Elvis it puts the fields and the name back.</p>" +
        '<table class="t"><tr><th></th><th>Item</th><th>What happens</th></tr>' + plans.map(function (p, i) { return '<tr><td><input type="checkbox" data-rb="' + esc(p.item) + '"' + (p.unavailable ? " disabled" : " checked") + '></td><td class="sel">' + esc(p.name) + '</td><td class="note">' + esc(p.text) + (p.dest ? '<div class="mono">' + esc(p.dest) + "</div>" : "") + "</td></tr>"; }).join("") + "</table>";
      var ch = await modal({ title: "Roll back this approval", html: html, buttons: [{ label: "Cancel", value: function () { return null; } }, { label: "Roll back selected", danger: true, id: "rb-go", value: function (bd) {
        var sel = $$("[data-rb]", bd).filter(function (x) { return x.checked; }).map(function (x) { return x.getAttribute("data-rb"); });
        if (!sel.length) { toast("Tick at least one item."); return false; }
        var o = {}; sel.forEach(function (x) { o[x] = {}; }); return o;
      } }] });
      if (!ch) return;
      var res = await runJob("Rolling back…", rpc("rollback", { txn_id: id, choices: ch }), { cancellable: false, overall: "bytes", wide: true });
      await syncAfter();
      await modal({ title: "Rollback finished", html: '<table class="t"><tr><th>Item</th><th>Result</th></tr>' + res.results.map(function (r) { return "<tr><td class=\"sel\">" + esc(r.name || r.item) + "</td><td>" + statusPill(r.complete ? "done" : "attention", r.complete ? "done" : "check") + '<div class="note mono sel">' + esc(r.restored_path || "") + "</div>" + (r.error ? '<div style="color:var(--bad)">' + esc(r.error) + "</div>" : "") + "</td></tr>"; }).join("") + "</table>", buttons: [{ label: "Close", primary: true, value: function () { return true; } }] });
    } catch (e) { fail(e); }
  }

  // ---- interrupted work
  async function interruptedDialog() {
    var items = S.interrupted;
    if (!items.length) return;
    var html = "<p>These steps were running when Approved stopped. Approved has checked the real state of each file. Resuming repeats nothing that already finished, and nothing is deleted.</p>" + items.map(function (x, i) {
      var f = x.facts || {}, lines = [];
      Object.keys(f).forEach(function (k) { lines.push(esc(k.replace(/_/g, " ")) + ": <b>" + esc(typeof f[k] === "boolean" ? (f[k] ? "yes" : "no") : f[k]) + "</b>"); });
      return '<div class="box warn"><label class="chk"><input type="checkbox" data-res="' + esc(x.item.id) + '" checked> <b>' + esc(x.item.from_name) + '</b> <span class="arrow">→</span> ' + esc(x.item.to_name || "") + '</label><div class="note sel">' + lines.join(" · ") + "</div></div>";
    }).join("");
    var ch = await modal({ title: "Finish interrupted approvals", html: html, buttons: [{ label: "Not now", value: function () { return null; } }, { label: "Resume selected safely", primary: true, id: "res-go", value: function (bd) { return $$("[data-res]", bd).filter(function (x) { return x.checked; }).map(function (x) { return x.getAttribute("data-res"); }); } }] });
    if (!ch || !ch.length) return;
    try {
      for (var i = 0; i < ch.length; i++) { await runJob("Resuming…", rpc("resume", { item_id: ch[i] }), { cancellable: false }); }
      S.interrupted = (await rpc("interrupted")).items;
      await syncAfter(); render();
      toast("Interrupted approvals finished.");
    } catch (e) { fail(e); }
  }

  // ---- sessions
  async function sessionsDialog() {
    try {
      S.sessions = (await rpc("session_list")).sessions;
      var html = '<div class="row"><div class="ctl"><button class="primary" id="sd-new">New session</button></div></div>' + (S.sessions.length ? S.sessions.map(function (s) {
        return '<div class="row"><div class="ctl"><b class="sel">' + esc(s.name) + '</b><div class="note">' + esc(when(s.updated)) + " · " + s.assets + ' file' + (s.assets === 1 ? "" : "s") + '</div></div><button class="small" data-open="' + esc(s.id) + '">Open</button></div>';
      }).join("") : '<p class="note">No saved sessions yet.</p>') + (S.sess ? '<div class="row"><div class="ctl"><input type="text" id="sd-name" value="' + esc(S.sess.name) + '"></div><button class="small" id="sd-rename">Rename this session</button></div>' : "");
      await modal({ title: "Sessions", html: html, narrow: true, buttons: [{ label: "Close", primary: true, value: function () { return true; } }], onOpen: function (bd, done) {
        $("#sd-new", bd).onclick = function () { done(true); newSession(); };
        $$("[data-open]", bd).forEach(function (b) { b.onclick = function () { done(true); openSession(b.getAttribute("data-open")); }; });
        var rn = $("#sd-rename", bd); if (rn) rn.onclick = async function () { try { applySession(await rpc("session_rename", { name: $("#sd-name", bd).value })); toast("Renamed."); } catch (e) { fail(e); } };
      } });
    } catch (e) { fail(e); }
  }
  async function openSession(id) {
    try {
      applySession(await rpc("session_open", { id: id }));
      S.shotFilter = (S.sess.search && S.sess.search.shot) || ""; S.previews = {};
      await loadDrives(); setTab("work");
    } catch (e) { fail(e); }
  }

  // ------------------------------------------------------------------ AUDIT tab
  var AUDIT = [["transactions", "Approvals"], ["verifications", "VERIFIED / WRONG"], ["journal", "Step journal"], ["rollbacks", "Rollbacks"], ["collections", "Final Files"], ["events", "Events"]];
  async function renderAudit() {
    var v = $("#view"), seq = (S.viewSeq = (S.viewSeq || 0) + 1);
    v.innerHTML = '<div class="card"><h2>Audit trail <span class="spacer"></span><span class="note">Read-only. Records are only ever added, never changed or removed.</span></h2><div class="body"><div class="sub">' +
      AUDIT.map(function (a) { return '<button data-ak="' + a[0] + '" class="' + (S.audit.kind === a[0] ? "on" : "") + '">' + a[1] + "</button>"; }).join("") + '</div><div id="audit-body">Loading…</div></div></div>';
    $$("[data-ak]").forEach(function (b) { b.onclick = function () { S.audit.kind = b.getAttribute("data-ak"); renderAudit(); }; });
    try {
      var r = await rpc("audit", { kind: S.audit.kind, limit: 300 }), k = S.audit.kind, h = "";
      if (S.tab !== "audit" || seq !== S.viewSeq || !$("#audit-body")) return;
      if (!r.rows.length) h = '<div class="empty">Nothing recorded yet.</div>';
      else if (k === "transactions") h = r.rows.map(function (t) { return '<div style="margin-bottom:18px">' + txnDetail(t) + "</div>"; }).join("");
      else if (k === "verifications") h = tbl(["When", "File", "Was", "Now", "Why"], r.rows.map(function (x) { return [when(x.ts), x.name || x.asset_id, x.old_status, x.new_status, x.reason || ""]; }));
      else if (k === "journal") h = tbl(["When", "Step", "State", "Detail"], r.rows.map(function (x) { return [when(x.ts), x.step, x.state, x.detail || ""]; }));
      else if (k === "rollbacks") h = tbl(["When", "State", "Restored copy", "Detail"], r.rows.map(function (x) { return [when(x.ts), x.state, x.restored_path || "", x.detail || ""]; }));
      else if (k === "collections") h = r.rows.map(function (c) { return '<div class="box"><b class="mono sel">' + esc(c.folder) + '</b> <span class="note">' + esc(when(c.ts)) + "</span></div>" + tbl(["File", "State", "Source", "SHA-256 (source / copy)"], c.items.map(function (i) { return [i.dest, i.state, i.source, (i.src_hash || "—") + " / " + (i.dst_hash || "—")]; })); }).join("");
      else h = tbl(["When", "Level", "Event"], r.rows.map(function (x) { return [when(x.ts), x.level || "info", x.message || x.text || ""]; }));
      $("#audit-body").innerHTML = h;
    } catch (e) { $("#audit-body").innerHTML = '<div class="problem">' + esc(e.message) + "</div>"; }
  }
  function tbl(head, rows) { return '<table class="t"><tr>' + head.map(function (x) { return "<th>" + esc(x) + "</th>"; }).join("") + "</tr>" + rows.map(function (r) { return "<tr>" + r.map(function (c) { return "<td>" + esc(c) + "</td>"; }).join("") + "</tr>"; }).join("") + "</table>"; }

  // ------------------------------------------------------------------ SETTINGS tab
  async function renderSettings() {
    var v = $("#view"), seq = (S.viewSeq = (S.viewSeq || 0) + 1);
    try { var g = await rpc("settings_get"); S.settings = g.settings; S.exiftool = g.exiftool; } catch (e) { return fail(e); }
    if (S.tab !== "settings" || seq !== S.viewSeq) return;       // another tab, or a newer redraw, took over while loading
    var s = S.settings, f = s.elvis_fields || {}, vals = s.elvis_values || {}, ver = s.elvis_verified;
    v.innerHTML = '<div class="card"><h2>Elvis — 1. Server and sign-in <span class="spacer"></span><span class="note" id="lg-state"></span></h2><div class="body"><div class="grid2">' +
      '<div class="field wide"><label>Server address</label><input type="text" id="st-server" value="' + esc(s.elvis_server || "") + '" placeholder="http://elvis.example.org"></div></div>' +
      '<div class="grid2"><div class="field"><label>Elvis user name</label><input type="text" id="lg-user" autocomplete="off" spellcheck="false"></div>' +
      '<div class="field"><label>Elvis password</label><input type="password" id="lg-pass" autocomplete="new-password"></div>' +
      '<div class="field" style="flex:0 0 auto;align-self:flex-end"><button class="primary" id="lg-save">Save &amp; test sign-in</button></div></div>' +
      '<div class="hint">The password is kept in this Mac’s Keychain and is never shown again — saved passwords appear as ********. To change the login, type the new details and press Save. Leave the password as it is to keep it and only change the user name.</div>' +
      '<input type="hidden" id="st-login" value="' + esc(s.elvis_login_name || "Elvis") + '"></div></div>' +
      '<div class="card"><h2>Elvis — 2. Where Approved writes the approval</h2><div class="body">' +
      '<p class="note">Elvis stores each piece of information in a named <b>field</b>. Approved needs to know the name of the field your Elvis uses for each of the five things below, so it writes to the right place. You normally only do this once. The quickest way: type part of any asset’s file name below and press <b>Find the fields</b>. Approved looks at that asset, guesses the five names and fills in the empty boxes for you. Check them, then press Save settings.</p>' +
      '<div class="grid2"><div class="field"><label>Any asset’s file name (part of it)</label><input type="text" id="st-dq" placeholder="e.g. _ABC1234"></div><div class="field" style="flex:0 0 auto;align-self:flex-end"><button id="st-disc">Find the fields</button></div></div>' +
      '<div id="st-out"></div>' +
      '<table class="t"><tr><th>What it is</th><th>Field name in Elvis</th><th>Value Approved writes</th></tr>' +
      '<tr><td>Status</td><td><input type="text" id="st-f-status" value="' + esc(f.status || "") + '"></td><td><input type="text" id="st-v-status" value="' + esc(vals.status || "Final") + '"></td></tr>' +
      '<tr><td>Approval state</td><td><input type="text" id="st-f-state" value="' + esc(f.approval_state || "") + '"></td><td><input type="text" id="st-v-state" value="' + esc(vals.approval_state || "Approved") + '"></td></tr>' +
      '<tr><td>Approval Comment</td><td><input type="text" id="st-f-comment" value="' + esc(f.approval_comment || "") + '"></td><td class="note">the Special Instructions text</td></tr>' +
      '<tr><td>Star rating</td><td><input type="text" id="st-f-rating" value="' + esc(f.rating || "rating") + '"></td><td><input type="text" id="st-v-rating" value="' + esc(vals.rating == null ? 5 : vals.rating) + '" style="max-width:70px"> stars</td></tr>' +
      '<tr><td>Archive Reserved</td><td><input type="text" id="st-f-archive" value="' + esc(f.archive_reserved == null ? "cf_archiveReserved" : f.archive_reserved) + '" placeholder="not used"><div class="note">Leave empty to approve without it.</div></td><td><input type="text" id="st-v-archive" value="' + esc(vals.archive_reserved == null ? "True" : vals.archive_reserved) + '" style="max-width:90px"></td></tr></table>' +
      '<div class="field wide" style="margin-left:0"><label>Elvis folders saved for searching (one per line, searched every time)</label><textarea id="st-roots">' + esc((s.elvis_roots || []).join("\n")) + "</textarea></div>" +
      '</div></div>' +
      '<div class="card"><h2>Elvis — 3. Test it</h2><div class="body">' +
      '<div class="box ' + (ver ? "ok" : "warn") + '" id="st-ver">' + (ver ? "<b>Elvis approvals are enabled.</b> Test passed " + esc(when(ver.at)) + " on a scratch asset (Elvis " + esc(ver.server_version || "?") + ")." : "<b>Elvis approvals are switched off</b> until Test Elvis passes on a scratch asset (changing the server, field names or values also requires a new test).") + "</div>" +
      '<p class="note">The test writes the five values to a throw-away asset, reads them back (including the star rating), puts the original values back and checks the rename works. Use an asset you don’t mind touching.</p>' +
      '<div class="grid2"><div class="field"><label>Scratch asset: its file name, or its full Elvis path</label><input type="text" id="st-tq" placeholder="a throw-away asset, e.g. scratch_TEST.psd"></div><div class="field" style="flex:0 0 auto;align-self:flex-end"><button id="st-test">Test Elvis</button></div></div>' +
      '</div></div>' +
      '<div class="card"><h2>Where Approved keeps things</h2><div class="body">' +
      '<div class="row"><div class="lab">Backups<span>Verified copies made before any change. Empty = inside Approved’s data folder.</span></div><div class="ctl"><input type="text" id="st-backup" value="' + esc(s.backup_dir || "") + '"></div><button class="small" data-pickdir="st-backup">Choose…</button></div>' +
      '<div class="row"><div class="lab">Final Files folder<span>The folder Final Files is created in. Empty = ask each time. The Desktop is always an option when collecting.</span></div><div class="ctl"><input type="text" id="st-final" value="' + esc(s.final_dir || "") + '"></div><button class="small" data-pickdir="st-final">Choose…</button></div>' +
      '<div class="row"><div class="lab">Elvis downloads<span>Elvis files you Open are downloaded here (by PhotoLab, checked). Empty = inside Approved\u2019s data folder. Final Files from Elvis go straight into the Final Files folder.</span></div><div class="ctl"><input type="text" id="st-staging" value="' + esc(s.staging_dir || "") + '"></div><button class="small" data-pickdir="st-staging">Choose…</button></div>' +
      '<div class="row"><div class="lab">Search this Mac under<span>One folder per line</span></div><div class="ctl"><textarea id="st-lroots">' + esc((s.local_roots || []).join("\n")) + "</textarea></div></div>" +
      '<div class="row"><div class="lab">Never search<span>One folder per line</span></div><div class="ctl"><textarea id="st-lex">' + esc((s.local_excludes || []).join("\n")) + "</textarea></div></div>" +
      '<div class="row"><div class="lab">File types<span>PSD and PSB are always searched</span></div><div class="ctl"><label class="chk"><input type="checkbox" id="st-extra"' + (s.include_extra ? " checked" : "") + '> Include PDF and JPG by default</label></div></div>' +
      '<div class="row"><div class="lab">Archives<span>PhotoLab\u2019s Find Anything indexes: instant, and they cover drives and shares that are slow to search</span></div><div class="ctl"><label class="chk"><input type="checkbox" id="st-arch"' + (s.search_archives === false ? "" : " checked") + '> Also search PhotoLab\u2019s Archives</label></div></div>' +
      '<div class="row"><div class="lab">Metadata<span>Who writes it</span></div><div class="ctl">PhotoLab\u2019s checked writer (a copy is written and read back, the picture data proven unchanged, then swapped in), then checked again by Approved.</div></div>' +
      '<div style="margin-top:14px"><button class="primary" id="st-save">Save settings</button></div></div></div>';
    v.insertAdjacentHTML("beforeend", '<div id="st-purge"></div>');
    renderPurge();
    $("#st-save").onclick = saveSettings;
    $$("[data-pickdir]").forEach(function (b) { b.onclick = async function () { try { var r = await HT.host("choose_files", { folders: true, multiple: false, create: true, prompt: "Choose a folder" }); if (r.paths && r.paths[0]) $("#" + b.getAttribute("data-pickdir")).value = r.paths[0]; } catch (e) { fail(e); } }; });
    $("#st-disc").onclick = discoverFields; $("#st-test").onclick = testElvis;
    $("#lg-save").onclick = saveLogin; loadLoginState();
  }
  // ---- Settings: purge old backups
  async function renderPurge(days) {
    var host = $("#st-purge");
    if (!host) return;
    if (days == null) days = (S.settings && S.settings.purge_days) || 30;
    var seq = (S.purgeSeq = (S.purgeSeq || 0) + 1);
    var sm; try { sm = await rpc("backups_summary", { older_than_days: days }); } catch (e) { return fail(e); }
    if (seq !== S.purgeSeq || !host.isConnected) return;          // Settings was redrawn or left meanwhile
    host.innerHTML = '<div class="card"><h2>Purge old backups</h2><div class="body"><p class="note">Every approval keeps a verified backup of the original file so it can be rolled back. They take space. Purging moves <b>only those backup copies</b> to the Trash, only for finished approvals, only inside the backup folder (<span class="mono">' + esc(sm.backup_root) + '</span>). Approved files, Final Files and Elvis are never touched. After a backup is purged, that approval can no longer be rolled back.</p>' +
      '<div class="box"><b>' + sm.total_files + " backup file" + (sm.total_files === 1 ? "" : "s") + "</b> · " + bytes(sm.total_bytes) + " in " + sm.sessions.length + " session" + (sm.sessions.length === 1 ? "" : "s") + "</div>" +
      (sm.sessions.length ? '<table class="t" style="margin-top:8px"><tr><th></th><th>Session</th><th>Started</th><th>Backups</th><th>Size</th><th></th></tr>' + sm.sessions.map(function (x) {
        return '<tr><td><input type="checkbox" data-pg="' + esc(x.session_id) + '"' + (x.eligible_files ? "" : " disabled") + '></td><td class="sel">' + esc(x.name) + "</td><td>" + esc(when(x.created)) + "</td><td>" + x.files + "</td><td>" + bytes(x.bytes) + '</td><td class="note">' + (x.kept_in_progress ? x.kept_in_progress + " not finished — kept" : "") + "</td></tr>";
      }).join("") + "</table>" : "") +
      '<div class="row" style="margin-top:10px;border:0"><div class="ctl">Purge backups older than <input type="text" id="pg-days" value="' + esc(days) + '" style="width:60px;display:inline-block"> days <span class="note" id="pg-age-note">(' + sm.old_files + " file" + (sm.old_files === 1 ? "" : "s") + " · " + bytes(sm.old_bytes) + ")</span></div></div>" +
      '<div style="display:flex;gap:10px;margin-top:6px"><button class="danger" id="pg-age"' + (sm.old_files ? "" : " disabled") + '>Purge older than this…</button><button class="danger" id="pg-sel" disabled>Purge selected sessions…</button></div></div></div>';
    host.setAttribute("data-days", String(days));
    var di = $("#pg-days", host); di.onchange = function () { var n = parseInt(di.value, 10); renderPurge(n >= 0 ? n : 30); };
    var boxes = $$("[data-pg]", host), selBtn = $("#pg-sel", host);
    boxes.forEach(function (b) { b.onchange = function () { selBtn.disabled = !boxes.some(function (x) { return x.checked; }); }; });
    async function confirmAndRun(args, count, size, what) {
      var ok = await modal({ title: "Purge backups?", html: "<p>This moves <b>" + count + "</b> backup file" + (count === 1 ? "" : "s") + " (" + bytes(size) + ") from " + what + " to the Trash.</p><p>Those approvals can <b>no longer be rolled back</b> (unless you take the files back out of the Trash). The approved files themselves are not touched.</p>",
        buttons: [{ label: "Cancel", value: function () { return null; } }, { label: "Purge", danger: true, id: "pg-confirm", value: function () { return true; } }] });
      if (!ok) return;
      try {
        var r = await runJob("Purging backups…", rpc("backups_purge", Object.assign({ confirm: true }, args)), { cancellable: true, overall: "bytes", wide: true });
        await modal({ title: "Purge finished", html: '<div class="box ' + (r.errors.length ? "warn" : "ok") + '"><b>' + r.removed + " backup file" + (r.removed === 1 ? "" : "s") + " moved to the Trash</b> · " + bytes(r.freed) + " (freed when the Trash is emptied)" + (r.errors.length ? "<br>" + r.errors.map(function (x) { return esc(x.name) + ": " + esc(x.error); }).join("<br>") : "") + "</div>", buttons: [{ label: "Close", primary: true, value: function () { return true; } }] });
        var g = await rpc("settings_get"); S.settings = g.settings; renderPurge();
      } catch (e) { fail(e); renderPurge(); }
    }
    $("#pg-age", host).onclick = function () { var n = parseInt(di.value, 10); if (!(n >= 0)) return toast("Enter a number of days."); confirmAndRun({ older_than_days: n }, sm.old_files, sm.old_bytes, "finished approvals older than " + n + " days"); };
    selBtn.onclick = function () {
      var ids = boxes.filter(function (x) { return x.checked; }).map(function (x) { return x.getAttribute("data-pg"); });
      var rows = sm.sessions.filter(function (x) { return ids.indexOf(x.session_id) >= 0; });
      confirmAndRun({ session_ids: ids }, rows.reduce(function (a, x) { return a + x.eligible_files; }, 0), rows.reduce(function (a, x) { return a + x.eligible_bytes; }, 0), ids.length + " selected session" + (ids.length === 1 ? "" : "s"));
    };
  }

  // ---- Elvis login (saved in the Keychain; the password never comes back to this page)
  var MASK = "********";
  async function loadLoginState() {
    try {
      var r = await rpc("login_status"), u = $("#lg-user"), p = $("#lg-pass");
      if (!u) return;
      u.value = r.username || ""; p.value = r.saved ? MASK : ""; p.dataset.dirty = "";
      p.oninput = function () { p.dataset.dirty = "1"; };
      p.onfocus = function () { if (!p.dataset.dirty && p.value === MASK) p.select(); };
      $("#lg-state").textContent = r.saved ? "Saved: " + r.username + " (" + r.where + ")" : "No login saved yet";
    } catch (e) { fail(e); }
  }
  async function saveLogin() {
    var p = $("#lg-pass"), pw = p.dataset.dirty ? p.value : "";
    if (!(await saveSettings(true))) return;
    try {
      var r = await rpc("login_save", { username: $("#lg-user").value.trim(), password: pw });
      toast(r.message || "Saved."); await loadLoginState();
      if (r.tested && !r.ok) $("#lg-state").textContent += " — sign-in failed: " + r.message;
    } catch (e) { fail(e); }
  }
  function lines(id) { return $("#" + id).value.split("\n").map(function (x) { return x.trim(); }).filter(Boolean); }
  async function saveSettings(quiet) {
    var s = Object.assign({}, S.settings);
    s.elvis_server = $("#st-server").value.trim(); s.elvis_login_name = $("#st-login").value.trim() || "Elvis"; s.elvis_roots = lines("st-roots");
    s.elvis_fields = { status: $("#st-f-status").value.trim(), approval_state: $("#st-f-state").value.trim(), approval_comment: $("#st-f-comment").value.trim(), rating: $("#st-f-rating").value.trim(), archive_reserved: $("#st-f-archive").value.trim() };
    var rv = parseInt($("#st-v-rating").value, 10); if (!(rv >= 0 && rv <= 5)) rv = 5;
    s.elvis_values = { status: $("#st-v-status").value.trim(), approval_state: $("#st-v-state").value.trim(), rating: rv, archive_reserved: $("#st-v-archive").value.trim() || "True" };
    s.final_dir = $("#st-final").value.trim();
    s.backup_dir = $("#st-backup").value.trim(); s.staging_dir = $("#st-staging").value.trim(); s.local_roots = lines("st-lroots"); s.local_excludes = lines("st-lex"); s.include_extra = $("#st-extra").checked; s.search_archives = $("#st-arch").checked;
    try { var r = await rpc("settings_save", { settings: s }); S.settings = r.settings || s; if (quiet !== true) { toast("Settings saved."); renderSettings(); } return true; } catch (e) { fail(e); return false; }
  }
  async function discoverFields() {
    if (!(await saveSettings(true))) return;
    try {
      var r = await rpc("elvis_discover", { query: $("#st-dq").value });
      var g = r.guess || {}, ids = { status: "st-f-status", approval_state: "st-f-state", approval_comment: "st-f-comment", rating: "st-f-rating", archive_reserved: "st-f-archive" }, filled = [];
      Object.keys(ids).forEach(function (k) { var el = $("#" + ids[k]); if (g[k] && !el.value.trim()) { el.value = g[k]; filled.push(k.replace("_", " ") + " = " + g[k]); } });
      var keys = Object.keys(r.fields || {});
      var sel = function (k, target) { return '<button class="small" data-use="' + target + '" data-k="' + esc(k) + '">' + { status: "Status", state: "Approval state", comment: "Comment", rating: "Rating", archive: "Archive Reserved" }[target] + "</button> "; };
      $("#st-out").innerHTML = '<div class="box"><b class="sel">' + esc(r.asset) + "</b> (Elvis " + esc(r.server_version || "?") + "). " + (filled.length ? "<b>Filled in:</b> " + esc(filled.join(", ")) + ". Check them, then press Save settings. " : "Nothing new to fill in. ") + "Fields that look related (use a button to put one in a box):" + (keys.length ? '<table class="t">' + keys.map(function (k) { return '<tr><td class="mono sel">' + esc(k) + '</td><td class="sel">' + esc(r.fields[k]) + "</td><td>" + sel(k, "status") + sel(k, "state") + sel(k, "comment") + sel(k, "rating") + sel(k, "archive") + "</td></tr>"; }).join("") + "</table>" : " none") +
        ((r.empty_here || []).length ? '<div class="box ok" style="margin-top:6px">' + r.empty_here.map(function (u) { return "<b>" + esc(u.label) + '</b> (<span class="mono">' + esc(u.name) + "</span>) is right: other assets have it filled in (for example “" + esc(u.example) + "”). It is just empty on this asset, so it isn't listed above. Nothing to fix."; }).join("<br>") + "</div>" : "") +
        ((r.unconfirmed || []).length ? '<div class="problem" style="margin-top:6px">' + r.unconfirmed.map(function (u) {
          var KEYMAP = { status: "status", approval_state: "state", approval_comment: "comment", rating: "rating", archive_reserved: "archive" };
          return "<b>" + esc(u.label) + '</b> (<span class="mono">' + esc(u.name) + "</span>): no asset in Elvis has a value in a field with exactly this name." +
            (u.suggest ? ' Elvis does have <span class="mono">' + esc(u.suggest) + '</span> (names are case-sensitive). <button class="small" data-use="' + KEYMAP[u.key] + '" data-k="' + esc(u.suggest) + '">Use ' + esc(u.suggest) + "</button>" :
              " Either nobody has filled it in yet, or the name isn't exactly right (names are case-sensitive). Fill it in on any asset in Elvis, then press Find the fields on that asset: the exact name is listed above with its value.");
        }).join("<br>") + "</div>" : "") +
        '<div class="note" style="margin-top:6px">All ' + r.all_field_count + " fields on this asset: <span class=\"sel\">" + esc((r.all_fields || []).join(", ")) + "</span></div></div>";
      $$("[data-use]").forEach(function (b) { b.onclick = function () { $({ status: "#st-f-status", state: "#st-f-state", comment: "#st-f-comment", rating: "#st-f-rating", archive: "#st-f-archive" }[b.getAttribute("data-use")]).value = b.getAttribute("data-k"); toast("Filled in. Press Save settings."); }; });
    } catch (e) { fail(e); }
  }
  async function testElvis() {
    if (!(await saveSettings(true))) return;
    try {
      var r = await runJob("Testing Elvis on the scratch asset…", rpc("elvis_test", { query: $("#st-tq").value.trim() }), { cancellable: false });
      var g = await rpc("settings_get"); S.settings = g.settings;
      $("#st-out").innerHTML = '<div class="box ' + (r.ok ? "ok" : "bad") + '"><b>' + (r.ok ? "Test passed. Elvis approvals are enabled." : "Test failed. Elvis approvals stay switched off.") + "</b><ul>" + (r.steps || []).map(function (x) { return "<li><b>" + esc(x[0]) + ":</b> " + esc(x[1]) + "</li>"; }).join("") + "</ul>" + (r.problems && r.problems.length ? '<div style="color:var(--bad)">' + r.problems.map(esc).join("<br>") + "</div>" : "") + "</div>";
      var vb = $("#st-ver"); if (vb) { vb.className = "box " + (r.ok ? "ok" : "warn"); }
    } catch (e) { fail(e); }
  }

  // ------------------------------------------------------------------ login sheet from the keychain layer
  function askLogin(d) {
    return modal({ title: "Sign in to " + (d.name || "Elvis"), cancel: null, html: "<p>" + esc(d.message || "") + "</p>" + (d.purpose ? '<p class="note">' + esc(d.purpose) + "</p>" : "") +
      '<div class="field" style="margin:0 0 8px"><label>User name</label><input type="text" id="lg-user" value="' + esc(d.username || "") + '" autocomplete="off" spellcheck="false"></div>' +
      '<div class="field" style="margin:0"><label>Password</label><input type="password" id="lg-pass" autocomplete="off"></div>', narrow: true,
      buttons: [{ label: "Cancel", value: function () { return null; } }, { label: "Sign In", primary: true, value: function (bd) { return { username: $("#lg-user", bd).value.trim(), password: $("#lg-pass", bd).value }; } }] })
      .then(function (v) { HT.post({ cmd: "login_answer", args: { request: d.request, answer: v && v.username && v.password ? v : null } }); });
  }
  if (HT.on) { HT.on("login_request", askLogin); HT.on("menu", function (t) { if (!overlay.classList.contains("on")) setTab(t); }); }

  // ------------------------------------------------------------------ start
  async function start() {
    try {
      var init = await rpc("init");
      S.settings = init.settings; S.exiftool = init.exiftool; S.sessions = init.sessions; S.interrupted = init.interrupted || [];
      applySession(init.session);
      if (S.sess) { S.shotFilter = (S.sess.search && S.sess.search.shot) || ""; await loadDrives(); }
      render();
      if (S.interrupted.length) interruptedDialog();
    } catch (e) { $("#view").innerHTML = '<div class="box bad">Approved could not start: ' + esc(e.message) + "</div>"; }
  }
  // a file dropped anywhere but a drop zone must never navigate the window to that file
  ["dragover", "drop"].forEach(function (n) { document.addEventListener(n, function (e) { e.preventDefault(); }); });
  window.__approved = { S: S };
  start();
})();

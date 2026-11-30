/* File Router app: the HT interface the File Router page expects from HomeTools, provided by the
   app's own window. Also draws the app's own dialogs (questions, the Elvis login, messages).
   ES2017 only (WebKit of Safari 11 on macOS 10.13). */
(function () {
  "use strict";
  var pending = {}, seq = 0, handlers = {}, requests = {}, dirty = false;

  function post(o) {
    var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.fr;
    if (h) h.postMessage(JSON.stringify(o));
  }
  function call(cmd, args) {
    return new Promise(function (resolve, reject) {
      var id = ++seq;
      pending[id] = { resolve: resolve, reject: reject };
      post({ id: id, cmd: cmd, args: args || {} });
    });
  }
  function fire(name, data) {
    (handlers[name] || []).forEach(function (fn) { try { fn(data); } catch (x) { console.error(x); } });
  }
  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }

  // ---------------------------------------------------------------- the app's own dialogs and messages
  var css = document.createElement("style");
  css.textContent =
    "@media (prefers-color-scheme: dark) { :root { --bg:#1d222a; --surface:#262c35; --surface-2:#21262e; --line:#343b46; --line-strong:#414957;" +
    " --text:#e6eaf0; --text-2:#b9c1cc; --muted:#8b95a3; --accent-soft:#2c3b4f; --accent-softer:#25303d; --accent-ink:#a9c2df;" +
    " --ok:#6dbb94; --ok-soft:#233a31; --warn:#d4a956; --warn-soft:#3b3223; --bad:#e08480; --bad-soft:#3f2a2a; color-scheme:dark; } }" +
    "#fr-overlay { position:fixed; left:0; top:0; right:0; bottom:0; background:rgba(31,42,55,.28); display:none; align-items:center; justify-content:center; z-index:100; }" +
    "#fr-overlay.on { display:flex; }" +
    "@media (prefers-color-scheme: dark) { #fr-overlay { background:rgba(0,0,0,.45); } }" +
    ".fr-modal { background:var(--surface); color:var(--text); border-radius:12px; width:440px; max-width:calc(100% - 40px); max-height:calc(100% - 60px);" +
    " display:flex; flex-direction:column; box-shadow:0 18px 50px rgba(30,45,65,.25); }" +
    ".fr-modal h2 { font-size:15px; font-weight:600; margin:0; padding:18px 20px 6px; }" +
    ".fr-modal .bd { padding:6px 20px 8px; overflow-y:auto; color:var(--text-2); }" +
    ".fr-modal .bd p { margin:0 0 10px; white-space:pre-wrap; }" +
    ".fr-modal label { display:block; font-size:12px; color:var(--muted); margin:8px 0 3px; }" +
    ".fr-modal input { width:100%; box-sizing:border-box; font:inherit; color:var(--text); background:var(--surface-2); border:1px solid var(--line-strong);" +
    " border-radius:7px; padding:6px 9px; outline:none; -webkit-user-select:text; user-select:text; }" +
    ".fr-modal input:focus { border-color:var(--accent); }" +
    ".fr-modal .ft { padding:12px 20px 16px; display:flex; justify-content:flex-end; }" +
    ".fr-modal .ft button + button { margin-left:8px; }" +
    "#fr-toast { position:fixed; left:50%; bottom:24px; transform:translate(-50%,8px); background:rgba(31,42,55,.92); color:#fff; border-radius:8px;" +
    " padding:8px 14px; font-size:12.5px; opacity:0; pointer-events:none; transition:opacity .2s, transform .2s; z-index:120; max-width:520px; }" +
    "#fr-toast.on { opacity:1; transform:translate(-50%,0); }";
  document.head.appendChild(css);

  var overlay, toastEl, toastTimer, modalQueue = [], modalOpen = false;
  function ensure() {
    if (overlay) return;
    overlay = document.createElement("div"); overlay.id = "fr-overlay"; document.body.appendChild(overlay);
    toastEl = document.createElement("div"); toastEl.id = "fr-toast"; document.body.appendChild(toastEl);
  }
  function toast(text) {
    ensure();
    toastEl.textContent = text || "";
    toastEl.classList.add("on");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { toastEl.classList.remove("on"); }, 3200);
  }
  // modal({title, html, buttons:[{label, primary, danger, value(body)}], cancelValue}) -> Promise(value)
  function modal(spec) {
    return new Promise(function (resolve) {
      modalQueue.push({ spec: spec, resolve: resolve });
      if (!modalOpen) nextModal();
    });
  }
  function nextModal() {
    var item = modalQueue.shift();
    if (!item) { modalOpen = false; return; }
    modalOpen = true;
    ensure();
    var s = item.spec;
    overlay.innerHTML = '<div class="fr-modal"><h2>' + esc(s.title) + '</h2><div class="bd">' + (s.html || "") + '</div><div class="ft"></div></div>';
    var box = overlay.querySelector(".fr-modal"), ft = box.querySelector(".ft"), bd = box.querySelector(".bd");
    function done(v) {
      overlay.classList.remove("on");
      overlay.innerHTML = "";
      document.removeEventListener("keydown", onKey, true);
      item.resolve(v);
      setTimeout(nextModal, 0);
    }
    var primary = null;
    s.buttons.forEach(function (b) {
      var el = document.createElement("button");
      el.textContent = b.label;
      if (b.primary) { el.className = "primary"; primary = b; }
      if (b.danger) el.className = "danger";
      el.onclick = function () { done(b.value(bd)); };
      ft.appendChild(el);
    });
    function onKey(e) {
      if (e.key === "Escape") { e.preventDefault(); done(s.cancelValue === undefined ? null : s.cancelValue); }
      else if (e.key === "Enter" && primary) { e.preventDefault(); done(primary.value(bd)); }
    }
    document.addEventListener("keydown", onKey, true);
    overlay.classList.add("on");
    var first = box.querySelector("input");
    if (first) { first.focus(); first.select(); }
  }
  function ask(p) {
    var hasInput = typeof p.input === "string";
    var html = (p.text ? "<p>" + esc(p.text) + "</p>" : "") + (hasInput ? '<input type="text" value="' + esc(p.input) + '">' : "");
    var buttons = (p.buttons && p.buttons.length ? p.buttons : [{ label: "OK", value: "ok", primary: true }]).slice(0, 4).map(function (b) {
      return { label: String(b.label || "OK"), primary: !!b.primary, danger: !!b.danger, value: function (bd) {
        var inp = bd.querySelector("input");
        return { value: b.value === undefined ? null : b.value, input: inp ? inp.value : null };
      } };
    });
    return modal({ title: String(p.title || "File Router"), html: html, buttons: buttons, cancelValue: { value: null, input: null } });
  }
  function askLogin(d) {
    var html = "<p>" + esc(d.message || "") + "</p>" + (d.purpose ? '<p style="color:var(--muted);font-size:12px">' + esc(d.purpose) + "</p>" : "") +
      '<label>User name</label><input type="text" id="fr-user" value="' + esc(d.username || "") + '" autocomplete="off" spellcheck="false">' +
      '<label>Password</label><input type="password" id="fr-pass" autocomplete="off">';
    return modal({ title: "Sign in to " + (d.name || "Elvis"), html: html, cancelValue: null, buttons: [
      { label: "Cancel", value: function () { return null; } },
      { label: "Sign In", primary: true, value: function (bd) {
        return { username: bd.querySelector("#fr-user").value.trim(), password: bd.querySelector("#fr-pass").value };
      } }] }).then(function (v) {
      post({ cmd: "login_answer", args: { request: d.request, answer: v && v.username && v.password ? v : null } });
    });
  }

  // ---------------------------------------------------------------- host services the page uses
  function host(command, args) {
    args = args || {};
    if (command === "toast") { toast(args.text); return Promise.resolve({ ok: true }); }
    if (command === "ask") return ask(args);
    if (command === "set_dirty") { dirty = !!args.dirty; post({ cmd: "dirty", args: { dirty: dirty } }); return Promise.resolve({ ok: true }); }
    return call("host", { command: command, args: args });
  }

  function menu(what) {
    if (modalOpen) return;
    var tab = { zones: "zones", history: "history", settings: "settings" }[what];
    if (tab) { var b = document.querySelector('.tabbtn[data-tab="' + tab + '"]'); if (b) b.click(); return; }
    if (what === "choose") {
      var c = document.querySelectorAll("[data-choose]");
      if (c.length === 1) { c[0].click(); return; }
      var z = document.querySelector('.tabbtn[data-tab="zones"]'); if (z) z.click();
      toast(c.length ? "Use Choose files… on the drop zone you want." : "Add a drop zone in Settings first.");
    }
  }

  window.HT = {
    backend: function (method, params) { return call("backend", { method: method, params: params || {} }); },
    host: host,
    on: function (name, fn) { (handlers[name] = handlers[name] || []).push(fn); },
    onRequest: function (name, fn) { requests[name] = fn; },
    ready: function () {},
    receive: function (text) {
      var m = typeof text === "string" ? JSON.parse(text) : text;
      if (m.type === "reply") {
        var p = pending[m.id];
        if (!p) return;
        delete pending[m.id];
        if (m.ok) p.resolve(m.result); else p.reject(new Error(m.error || "Failed"));
      } else if (m.type === "event") {
        if (m.name === "login_request") askLogin(m.data);
        else if (m.name === "menu") menu(m.data);
        else if (m.name === "toast") toast(m.data);
        else if (m.name === "settings_changed") { if (!dirty && !modalOpen) location.reload(); }
        else fire(m.name, m.data);
      } else if (m.type === "request") {
        // the app is quitting with unsaved settings: "save" or "discard"
        var fn = requests[m.name];
        Promise.resolve().then(function () { return fn ? fn(m.data || {}) : {}; }).then(function () {
          post({ cmd: "request_done", args: { id: m.id, ok: true } });
        }, function (e) { post({ cmd: "request_done", args: { id: m.id, ok: false, error: e && e.message ? e.message : String(e) } }); });
      }
    }
  };
  window.addEventListener("error", function (e) {
    post({ cmd: "log", args: { level: "error", msg: "interface error: " + e.message + " @" + (e.filename || "").split("/").pop() + ":" + e.lineno } });
  });
  // links never navigate the window; web links open in the default browser
  document.addEventListener("click", function (e) {
    var a = e.target.closest ? e.target.closest("a[href]") : null;
    if (!a) return;
    e.preventDefault();
    if (/^https?:/i.test(a.getAttribute("href"))) call("host", { command: "open_url", args: { url: a.getAttribute("href") } });
  }, true);
  // stop the page from opening a file dropped on it (the window hands the real paths over instead)
  ["dragover", "drop"].forEach(function (n) { window.addEventListener(n, function (e) { e.preventDefault(); }); });
  window.addEventListener("load", function () {
    requestAnimationFrame(function () { post({ cmd: "ui_ready", args: {} }); });
  });
})();

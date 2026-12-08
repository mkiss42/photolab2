/* Approved: the page <-> app bridge for the macOS app window (WKWebView). ES2017 only (Safari 11 / macOS 10.13). */
(function () {
  "use strict";
  var pending = {}, seq = 0, handlers = {};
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
  window.HT = {
    backend: function (method, params) { return call("backend", { method: method, params: params || {} }); },
    host: function (command, args) { return call("host", { command: command, args: args || {} }); },
    post: post,
    on: function (name, fn) { (handlers[name] = handlers[name] || []).push(fn); },
    receive: function (text) {
      var m = typeof text === "string" ? JSON.parse(text) : text;
      if (m.type === "reply") {
        var p = pending[m.id];
        if (!p) return;
        delete pending[m.id];
        if (m.ok) p.resolve(m.result); else p.reject(new Error(m.error || "Failed"));
      } else if (m.type === "event") {
        (handlers[m.name] || []).forEach(function (fn) { try { fn(m.data); } catch (x) { console.error(x); } });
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
  ["dragover", "drop"].forEach(function (n) { window.addEventListener(n, function (e) { e.preventDefault(); }); });
  window.addEventListener("load", function () { requestAnimationFrame(function () { post({ cmd: "ui_ready", args: {} }); }); });
})();

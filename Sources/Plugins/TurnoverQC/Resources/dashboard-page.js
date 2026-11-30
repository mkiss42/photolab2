(function (action, fields, replace) {
  function vis(el) { return !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length)); }
  function inDialog(el) { for (var p = el; p; p = p.parentElement) if (p.classList && p.classList.contains('ui-dialog')) return true; return false; }
  function addNewButton() {
    var all = document.querySelectorAll('button, a, input[type=button], input[type=submit], [role=button], span, div, li, td');
    var best = null;
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      var t = (el.tagName === 'INPUT' ? el.value : el.textContent) || '';
      if (t.length > 40) continue;
      t = t.replace(/\s+/g, ' ').replace(/^\s+|\s+$/g, '').toUpperCase();
      if (t === 'ADD NEW' && vis(el) && !inDialog(el) && (!best || best.contains(el))) best = el;
    }
    return best;
  }
  // the board's ids can appear more than once; use the copy that is showing
  function byId(id) {
    var list = document.querySelectorAll('[id="' + id + '"]');
    for (var i = 0; i < list.length; i++) if (vis(list[i])) return list[i];
    return list[0] || null;
  }
  function loginBox() {
    var pw = document.querySelectorAll('input[type=password]');
    for (var i = 0; i < pw.length; i++) if (vis(pw[i])) return pw[i];
    return null;
  }
  function mouse(el, type) {
    var r = el.getBoundingClientRect();
    var ev = new MouseEvent(type, {bubbles: true, cancelable: true, view: window, button: 0,
      buttons: type === 'mousedown' ? 1 : 0, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2});
    el.dispatchEvent(ev);
  }
  function fire(el, type) { var ev = document.createEvent('HTMLEvents'); ev.initEvent(type, true, false); el.dispatchEvent(ev); }
  var first = byId('add_title');
  var showing = vis(first);
  if (action === 'probe') return first || addNewButton() ? (first ? 'strong' : 'weak') : (loginBox() ? 'login' : 'no');
  if (action === 'check') return showing ? 'open' : 'wait';
  if (action === 'ready') {
    // a board that has just loaded is still busy for a while (fetching its list, attaching its buttons)
    if (showing) return 'ready';
    if (document.readyState !== 'complete') return 'wait: page loading';
    var rb = addNewButton();
    if (!rb) return 'wait: no ADD NEW yet';
    if (window.jQuery) {
      if (jQuery.active > 0) return 'wait: board fetching data';
      if (jQuery._data) {
        var bound = false;
        for (var q = rb; q && !bound; q = q.parentElement) {
          var qe = jQuery._data(q, 'events');
          if ((qe && qe.click) || (q.getAttribute && q.getAttribute('onclick'))) bound = true;
        }
        var de = jQuery._data(document, 'events');
        if (de && de.click) bound = true;
        if (!bound) return 'wait: ADD NEW not active yet';
      }
    }
    return 'ready';
  }
  if (action === 'open') {
    if (showing) return 'open';
    var b = addNewButton();
    if (!b) return 'nobutton';
    // like a real click: press, release, click
    mouse(b, 'mousedown'); mouse(b, 'mouseup'); mouse(b, 'click');
    return 'clicked';
  }
  if (action === 'retry') {
    if (showing) return 'open';
    var b2 = addNewButton();
    if (!b2) return 'nobutton';
    // second way in: run the click handler the board attached (on the button or a box around it)
    if (window.jQuery && jQuery._data) {
      for (var p = b2; p && p !== document.body; p = p.parentElement) {
        var ev = jQuery._data(p, 'events');
        if (ev && ev.click) { jQuery(p).trigger('click'); return 'clicked'; }
      }
    }
    b2.click();
    return 'clicked';
  }
  if (action === 'diag') {
    var n = document.querySelectorAll('[id="add_title"]').length, dl = document.querySelectorAll('.ui-dialog'), shown = 0;
    for (var i = 0; i < dl.length; i++) if (vis(dl[i])) shown++;
    var b3 = addNewButton();
    return 'new-job fields ' + n + ', showing ' + (showing ? 'yes' : 'no') + '; dialogs ' + dl.length + ', showing ' + shown +
      '; data requests ' + (window.jQuery ? jQuery.active : '-') +
      '; button ' + (b3 ? b3.tagName.toLowerCase() : 'none') + '; page ' + document.readyState + ', focused ' + (document.hasFocus() ? 'yes' : 'no');
  }
  if (action === 'login') {
    // fields = [username, password]
    var pw = loginBox();
    if (!pw) return 'nologin';
    var scope = pw.form || document;
    var inputs = scope.querySelectorAll('input'), user = null;
    for (var i = 0; i < inputs.length; i++) {
      var inp = inputs[i];
      if (inp === pw) break;
      var ty = (inp.getAttribute('type') || 'text').toLowerCase();
      if ((ty === 'text' || ty === 'email' || ty === 'tel') && vis(inp) && !inp.disabled && !inp.readOnly) user = inp;
    }
    if (!user) return 'nouser';
    user.focus(); user.value = fields[0]; fire(user, 'input'); fire(user, 'change');
    pw.focus(); pw.value = fields[1]; fire(pw, 'input'); fire(pw, 'change');
    var btn = null, cands = scope.querySelectorAll('button, input[type=submit], input[type=button], a, [role=button]');
    for (var i = 0; i < cands.length && !btn; i++) {
      var c = cands[i];
      if (!vis(c)) continue;
      var ct = (c.tagName === 'INPUT' ? c.value : c.textContent) || '';
      if ((c.getAttribute('type') || '').toLowerCase() === 'submit' || /^\s*(log\s*in|login|sign\s*in|submit|enter|continue|go)\s*$/i.test(ct)) btn = c;
    }
    var form = pw.form;
    // submit a moment later so this answer gets back before the page changes
    setTimeout(function () {
      if (btn) btn.click();
      else if (form && form.requestSubmit) form.requestSubmit();
      else if (form) form.submit();
      else {
        var kd = new KeyboardEvent('keydown', {key: 'Enter', keyCode: 13, which: 13, bubbles: true});
        pw.dispatchEvent(kd);
      }
    }, 60);
    return 'submitted';
  }
  // fill: fields = [[element id, value, label], ...]
  var missing = [], filled = [], els = [];
  for (var i = 0; i < fields.length; i++) {
    var el = byId(fields[i][0]);
    if (!el) missing.push(fields[i][2]);
    // one-line text boxes drop line breaks, which would run lines together: use a space instead
    else if (el.tagName === 'INPUT') fields[i][1] = String(fields[i][1]).replace(/\s*[\r\n\u2028\u2029]+\s*/g, ' ');
    els.push(el);
  }
  if (!replace) {
    var busy = [];
    for (var i = 0; i < fields.length; i++)
      if (els[i] && String(els[i].value).replace(/^\s+|\s+$/g, '') !== '' && els[i].value !== fields[i][1]) busy.push(fields[i][2]);
    if (busy.length) return JSON.stringify({status: 'notempty', fields: busy, missing: missing});
  }
  var wrong = [];
  for (var i = 0; i < fields.length; i++) {
    var el = els[i];
    if (!el) continue;
    el.value = fields[i][1];
    fire(el, 'change');
    var bl = document.createEvent('HTMLEvents'); bl.initEvent('blur', false, false); el.dispatchEvent(bl);
    if (el.value !== fields[i][1]) wrong.push(fields[i][2]); else filled.push(fields[i][2]);
  }
  if (els[0] && els[0].scrollIntoView) { try { els[0].scrollIntoView(false); } catch (e) {} }
  return JSON.stringify({status: 'filled', filled: filled.length, missing: missing, wrong: wrong,
    page: location.protocol + '//' + location.host + location.pathname + location.search});
})

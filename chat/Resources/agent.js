// LunoX 网页代理：读取页面、点击、输入、滚动。App 内浏览器与 Safari 扩展共用。
(function () {
  if (window.__lunoAgent) return;
  var A = {};
  var SEL = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=link],[role=menuitem],[role=tab],[role=checkbox],[role=switch],[role=option],[role=combobox],[onclick],[contenteditable=""],[contenteditable=true]';
  var cursor = null, glow = null, banner = null;
  A.useBanner = true;

  function shown(el) {
    var r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) return false;
    var s = getComputedStyle(el);
    return s.visibility !== 'hidden' && s.display !== 'none' && +s.opacity !== 0;
  }
  function clip(s, n) { s = (s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n) + '…' : s; }
  function nameOf(el) {
    var t = el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('alt') || '';
    if (!t && el.labels && el.labels[0]) t = el.labels[0].innerText;
    if (!t) t = el.placeholder || '';
    if (!t) t = el.innerText || el.value || el.getAttribute('name') || '';
    if (!t) { var img = el.querySelector && el.querySelector('img[alt]'); if (img) t = img.alt; }
    return clip(t, 70);
  }
  function kind(el) {
    var tag = el.tagName.toLowerCase();
    if (tag === 'a') return 'link';
    if (tag === 'button' || el.getAttribute('role') === 'button') return 'button';
    if (tag === 'input') return 'input(' + (el.type || 'text') + ')';
    if (tag === 'textarea') return 'textarea';
    if (tag === 'select') return 'select';
    if (el.isContentEditable) return 'editable';
    return el.getAttribute('role') || tag;
  }
  function byId(id) { return document.querySelector('[data-luno-id="' + id + '"]'); }

  A.snapshot = function (maxEls) {
    maxEls = maxEls || 120;
    document.querySelectorAll('[data-luno-id]').forEach(function (e) { e.removeAttribute('data-luno-id'); });
    var out = [], n = 0, seen = new Set();
    var els = document.querySelectorAll(SEL);
    for (var i = 0; i < els.length && n < maxEls; i++) {
      var el = els[i];
      if (!shown(el)) continue;
      if (el.closest('[aria-hidden=true]')) continue;
      var r = el.getBoundingClientRect();
      var key = kind(el) + '|' + nameOf(el) + '|' + Math.round(r.top / 8) + '|' + Math.round(r.left / 8);
      if (seen.has(key)) continue; seen.add(key);
      n++;
      el.setAttribute('data-luno-id', n);
      var line = '[' + n + '] ' + kind(el) + ' "' + nameOf(el) + '"';
      if (el.tagName === 'A' && el.href) line += ' → ' + clip(el.href.replace(/^https?:\/\//, ''), 60);
      if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
        if (el.type === 'checkbox' || el.type === 'radio') line += el.checked ? ' [已选中]' : ' [未选中]';
        else if (el.value) line += ' 值="' + clip(el.value, 40) + '"';
      }
      if (el.tagName === 'SELECT') line += ' 选项=[' + Array.prototype.slice.call(el.options, 0, 12).map(function (o) { return o.text; }).join(' | ') + '] 当前="' + (el.selectedOptions[0] ? el.selectedOptions[0].text : '') + '"';
      if (el.disabled) line += ' [禁用]';
      var inView = r.bottom > 0 && r.top < innerHeight;
      if (!inView) line += r.top >= innerHeight ? ' (在下方)' : ' (在上方)';
      out.push(line);
    }
    var text = clip(document.body ? document.body.innerText : '', 3500);
    var maxY = Math.max(document.documentElement.scrollHeight - innerHeight, 0);
    return '网址：' + location.href + '\n标题：' + document.title +
      '\n滚动：' + Math.round(scrollY) + '/' + Math.round(maxY) + '（视口高 ' + innerHeight + '）' +
      '\n\n可操作元素：\n' + (out.join('\n') || '（没有找到）') + '\n\n页面文字：\n' + text;
  };

  A.text = function (limit) { return clip(document.body ? document.body.innerText : '', limit || 12000); };

  function ensureCursor() {
    if (cursor) return cursor;
    cursor = document.createElement('div');
    cursor.style.cssText = 'position:fixed;z-index:2147483647;width:0;height:0;pointer-events:none;transition:left .5s cubic-bezier(.22,.8,.3,1),top .5s cubic-bezier(.22,.8,.3,1);left:62%;top:58%;filter:drop-shadow(0 3px 6px rgba(0,0,0,.38))';
    cursor.innerHTML = '<svg id="lunoArrow" width="26" height="26" viewBox="0 0 24 24" style="position:absolute;left:-3px;top:-2px;transition:transform .12s;transform-origin:4px 2px"><path d="M4 2l15 8.5-6.6 1.9L9.6 19z" fill="#111" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>' +
      '<div style="position:absolute;left:16px;top:22px;white-space:nowrap;padding:2px 8px;border-radius:99px;background:#111;color:#fff;font:600 11px -apple-system,system-ui,sans-serif">LunoX</div>';
    document.documentElement.appendChild(cursor);
    return cursor;
  }
  function press() {
    var c = ensureCursor(), ar = c.firstChild;
    if (ar && ar.style) { ar.style.transform = 'scale(.8)'; setTimeout(function () { ar.style.transform = 'scale(1)'; }, 140); }
    var r = c.getBoundingClientRect();
    var ring = document.createElement('div');
    ring.style.cssText = 'position:fixed;z-index:2147483646;pointer-events:none;width:14px;height:14px;margin:-7px 0 0 -7px;border-radius:50%;border:2px solid #111;box-shadow:0 0 0 2px #fff;left:' + r.left + 'px;top:' + r.top + 'px;transition:transform .5s ease-out,opacity .5s ease-out;transform:scale(.6);opacity:1';
    document.documentElement.appendChild(ring);
    requestAnimationFrame(function () { ring.style.transform = 'scale(3.2)'; ring.style.opacity = 0; });
    setTimeout(function () { ring.remove(); }, 650);
  }
  function moveToPoint(x, y) {
    var c = ensureCursor();
    c.style.left = x + 'px'; c.style.top = y + 'px';
    return new Promise(function (res) { setTimeout(res, 520); });
  }
  function moveTo(el) {
    var r = el.getBoundingClientRect();
    var p = moveToPoint(r.left + r.width / 2, r.top + Math.min(r.height / 2, 40));
    var ring = document.createElement('div');
    ring.style.cssText = 'position:fixed;z-index:2147483646;pointer-events:none;border-radius:8px;border:2px solid #111;box-shadow:0 0 0 2px #fff,0 0 18px rgba(0,0,0,.4);transition:opacity .5s;left:' + (r.left - 3) + 'px;top:' + (r.top - 3) + 'px;width:' + (r.width + 6) + 'px;height:' + (r.height + 6) + 'px';
    document.documentElement.appendChild(ring);
    setTimeout(function () { ring.style.opacity = 0; }, 700);
    setTimeout(function () { ring.remove(); }, 1200);
    return p;
  }
  function fire(el, type, init) {
    var Ctor = type.indexOf('pointer') === 0 && window.PointerEvent ? PointerEvent : MouseEvent;
    el.dispatchEvent(new Ctor(type, Object.assign({ bubbles: true, cancelable: true, view: window, composed: true }, init || {})));
  }

  A.click = async function (id) {
    var el = byId(id);
    if (!el) return '错误：元素 ' + id + ' 已失效，请先重新读取页面（page_read）。';
    el.scrollIntoView({ block: 'center', inline: 'center' });
    await moveTo(el);
    press();
    if (el.tagName === 'A' && el.target === '_blank') el.target = '_self';
    var r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
    var o = { clientX: x, clientY: y, button: 0 };
    ['pointerdown', 'mousedown'].forEach(function (t) { fire(el, t, o); });
    if (el.focus) el.focus({ preventScroll: true });
    ['pointerup', 'mouseup'].forEach(function (t) { fire(el, t, o); });
    if (el.click) el.click(); else fire(el, 'click', o);
    return '已点击 [' + id + '] ' + kind(el) + ' "' + nameOf(el) + '"';
  };

  A.type = async function (id, text, submit) {
    var el = byId(id);
    if (!el) return '错误：元素 ' + id + ' 已失效，请先重新读取页面（page_read）。';
    el.scrollIntoView({ block: 'center' });
    await moveTo(el);
    press();
    el.focus();
    if (el.isContentEditable) {
      document.execCommand('selectAll', false, null);
      document.execCommand('insertText', false, text);
    } else {
      var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      var setter = Object.getOwnPropertyDescriptor(proto, 'value');
      if (setter && setter.set) setter.set.call(el, text); else el.value = text;
      el.dispatchEvent(new InputEvent('input', { bubbles: true, data: text, inputType: 'insertText' }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    if (submit) {
      ['keydown', 'keypress', 'keyup'].forEach(function (t) {
        el.dispatchEvent(new KeyboardEvent(t, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
      });
      if (el.form) { if (el.form.requestSubmit) el.form.requestSubmit(); else el.form.submit(); }
    }
    return '已在 [' + id + '] 输入 "' + clip(text, 40) + '"' + (submit ? ' 并提交' : '');
  };

  A.select = async function (id, value) {
    var el = byId(id);
    if (!el || el.tagName !== 'SELECT') return '错误：[' + id + '] 不是下拉框或已失效。';
    await moveTo(el);
    var hit = Array.prototype.find.call(el.options, function (o) { return o.text.trim() === value || o.value === value; }) ||
              Array.prototype.find.call(el.options, function (o) { return o.text.indexOf(value) >= 0; });
    if (!hit) return '错误：没有这个选项：' + value;
    el.value = hit.value;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    return '已选择 "' + hit.text + '"';
  };

  A.scroll = function (dir, amount) {
    moveToPoint(innerWidth * 0.7, innerHeight * (dir === 'up' || dir === 'top' ? 0.35 : 0.65));
    var h = innerHeight, d = amount || Math.round(h * 0.8);
    if (dir === 'top') scrollTo(0, 0);
    else if (dir === 'bottom') scrollTo(0, document.documentElement.scrollHeight);
    else if (dir === 'up') scrollBy(0, -d);
    else scrollBy(0, d);
    var maxY = Math.max(document.documentElement.scrollHeight - innerHeight, 0);
    return '滚动位置 ' + Math.round(scrollY) + '/' + Math.round(maxY);
  };

  A.press = function (key) {
    var el = document.activeElement || document.body;
    var codes = { Enter: 13, Tab: 9, Escape: 27, ArrowDown: 40, ArrowUp: 38, ArrowLeft: 37, ArrowRight: 39, Backspace: 8, ' ': 32 };
    ['keydown', 'keypress', 'keyup'].forEach(function (t) {
      el.dispatchEvent(new KeyboardEvent(t, { key: key, code: key, keyCode: codes[key] || 0, which: codes[key] || 0, bubbles: true, cancelable: true }));
    });
    if (key === 'Enter' && el.form) { if (el.form.requestSubmit) el.form.requestSubmit(); }
    return '已按键 ' + key;
  };

  A.setActive = function (on) {
    if (on) ensureCursor();
    if (on && !glow) {
      glow = document.createElement('div');
      glow.style.cssText = 'position:fixed;inset:0;z-index:2147483645;pointer-events:none;box-shadow:inset 0 0 0 3px rgba(255,255,255,.9),inset 0 0 28px 6px rgba(120,120,120,.55);animation:lunoPulse 1.6s ease-in-out infinite';
      var st = document.createElement('style');
      st.textContent = '@keyframes lunoPulse{0%,100%{opacity:.55}50%{opacity:1}}';
      glow.appendChild(st);
      document.documentElement.appendChild(glow);
      if (A.useBanner) {
        banner = document.createElement('div');
        banner.style.cssText = 'position:fixed;z-index:2147483647;top:10px;left:50%;transform:translateX(-50%);display:flex;align-items:center;gap:10px;padding:8px 14px;border-radius:99px;background:rgba(20,20,22,.92);color:#fff;font:600 13px -apple-system,system-ui,sans-serif;box-shadow:0 6px 24px rgba(0,0,0,.35)';
        banner.innerHTML = '<span>LunoX 正在操控此网页</span>';
        var b = document.createElement('button');
        b.textContent = '停止';
        b.style.cssText = 'border:0;border-radius:99px;padding:4px 10px;font:600 12px -apple-system,system-ui;background:#fff;color:#111';
        b.onclick = function () { window.dispatchEvent(new Event('luno-stop')); };
        banner.appendChild(b);
        document.documentElement.appendChild(banner);
      }
    } else if (!on) {
      if (glow) { glow.remove(); glow = null; }
      if (banner) { banner.remove(); banner = null; }
      // 光标多停一会再淡出，用户切过来还能看到模型刚才点的位置
      if (cursor) {
        var c = cursor; cursor = null;
        c.style.transition += ',opacity .6s'; setTimeout(function () { c.style.opacity = 0; }, 4000);
        setTimeout(function () { c.remove(); }, 4700);
      }
    }
    return on ? 'on' : 'off';
  };

  window.__lunoAgent = A;
})();

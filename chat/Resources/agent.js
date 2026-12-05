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
    var areas = [];
    document.querySelectorAll('canvas,iframe').forEach(function (e) {
      var r = e.getBoundingClientRect();
      if (r.width < 80 || r.height < 80 || r.bottom < 0 || r.top > innerHeight) return;
      areas.push(e.tagName.toLowerCase() + ' 位置 x=' + Math.round(r.left) + ' y=' + Math.round(r.top) + ' 宽=' + Math.round(r.width) + ' 高=' + Math.round(r.height) + (e.src ? ' ' + clip(e.src.replace(/^https?:\/\//, ''), 50) : ''));
    });
    return '网址：' + location.href + '\n标题：' + document.title +
      '\n滚动：' + Math.round(scrollY) + '/' + Math.round(maxY) + '（视口 ' + innerWidth + '×' + innerHeight + '）' +
      '\n\n可操作元素：\n' + (out.join('\n') || '（没有找到）') +
      (areas.length ? '\n\n画布/内嵌框架（里面的内容没有编号，用 click_at / drag 按坐标操作）：\n' + areas.slice(0, 8).join('\n') : '') +
      '\n\n页面文字：\n' + text;
  };

  A.text = function (limit) { return clip(document.body ? document.body.innerText : '', limit || 12000); };

  // —— 渲染：全部只用 transform / opacity（走 GPU 合成层，不触发布局和重绘），动画时长随距离变化 ——
  var cx = 0, cy = 0;
  function layer(css) {
    var d = document.createElement('div');
    d.style.cssText = 'position:fixed;left:0;top:0;z-index:2147483646;pointer-events:none;will-change:transform,opacity;contain:layout style paint;' + (css || '');
    return d;
  }
  // 原生模式：光标由 App 在 WebView 上方用原生图层绘制，这里只负责告诉它去哪、点哪
  function nat(m) { try { window.webkit.messageHandlers.lunoPtr.postMessage(m); return true; } catch (e) { return false; } }
  function wait(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function ensureCursor() {
    if (cursor) return cursor;
    cursor = layer('z-index:2147483647;width:0;height:0;filter:drop-shadow(0 3px 5px rgba(0,0,0,.35));transform:translate3d(' + Math.round(innerWidth * 0.62) + 'px,' + Math.round(innerHeight * 0.58) + 'px,0)');
    cx = innerWidth * 0.62; cy = innerHeight * 0.58;
    cursor.innerHTML = '<svg width="26" height="26" viewBox="0 0 24 24" style="position:absolute;left:-3px;top:-2px;transform-origin:4px 2px;will-change:transform"><path d="M4 2l15 8.5-6.6 1.9L9.6 19z" fill="#111" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>' +
      '<div style="position:absolute;left:16px;top:22px;white-space:nowrap;padding:2px 8px;border-radius:99px;background:#111;color:#fff;font:600 11px -apple-system,system-ui,sans-serif">LunoX</div>';
    document.documentElement.appendChild(cursor);
    return cursor;
  }
  function press() {
    if (A.native && nat({ k: 'press', x: cx, y: cy, iw: innerWidth, ih: innerHeight })) return;
    var c = ensureCursor(), ar = c.firstChild;
    if (ar && ar.animate) ar.animate([{ transform: 'scale(1)' }, { transform: 'scale(.78)', offset: .4 }, { transform: 'scale(1)' }], { duration: 220, easing: 'ease-out' });
    var ring = layer('width:16px;height:16px;margin:-8px 0 0 -8px;border-radius:50%;border:2px solid #111;box-shadow:0 0 0 2px #fff;transform:translate3d(' + cx + 'px,' + cy + 'px,0)');
    document.documentElement.appendChild(ring);
    var rn = ring.animate([
      { transform: 'translate3d(' + cx + 'px,' + cy + 'px,0) scale(.5)', opacity: 1 },
      { transform: 'translate3d(' + cx + 'px,' + cy + 'px,0) scale(3)', opacity: 0 }
    ], { duration: 520, easing: 'ease-out' });
    rn.onfinish = function () { ring.remove(); };
  }
  function moveToPoint(x, y) {
    if (A.native && !A.started) { A.started = true; cx = innerWidth * 0.62; cy = innerHeight * 0.58; }
    x = Math.max(4, Math.min(innerWidth - 4, x)); y = Math.max(4, Math.min(innerHeight - 4, y));
    var dist = Math.hypot(x - cx, y - cy);
    var dur = Math.round(Math.min(380, 140 + dist * 0.45));
    if (A.native && nat({ k: 'move', x: x, y: y, iw: innerWidth, ih: innerHeight, dur: dur })) { cx = x; cy = y; return wait(dur + 30); }
    var c = ensureCursor();
    var from = 'translate3d(' + cx + 'px,' + cy + 'px,0)', to = 'translate3d(' + x + 'px,' + y + 'px,0)';
    cx = x; cy = y;
    c.style.transform = to;
    if (!c.animate) return Promise.resolve();
    var an = c.animate([{ transform: from }, { transform: to }], { duration: dur, easing: 'cubic-bezier(.22,.8,.3,1)' });
    return new Promise(function (res) { an.onfinish = res; an.oncancel = res; setTimeout(res, dur + 80); });
  }
  function moveTo(el) {
    var r = el.getBoundingClientRect();
    var p = moveToPoint(r.left + r.width / 2, r.top + Math.min(r.height / 2, 40));
    if (A.native) { nat({ k: 'rect', x: r.left - 3, y: r.top - 3, w: r.width + 6, h: r.height + 6, iw: innerWidth, ih: innerHeight }); return p; }
    var ring = layer('border-radius:8px;border:2px solid #111;box-shadow:0 0 0 2px #fff;width:' + (r.width + 6) + 'px;height:' + (r.height + 6) + 'px;transform:translate3d(' + (r.left - 3) + 'px,' + (r.top - 3) + 'px,0)');
    document.documentElement.appendChild(ring);
    var an = ring.animate([{ opacity: 0 }, { opacity: 1, offset: .2 }, { opacity: 1, offset: .6 }, { opacity: 0 }], { duration: 700, easing: 'ease-out' });
    an.onfinish = function () { ring.remove(); };
    return p;
  }
  /** 平滑滚动：rAF 缓动，滚完才返回（比瞬间跳转更自然，也不会让后面的点击落空） */
  function smoothScrollTo(targetY) {
    var maxY = Math.max(document.documentElement.scrollHeight - innerHeight, 0);
    targetY = Math.max(0, Math.min(maxY, targetY));
    var startY = scrollY, delta = targetY - startY;
    if (Math.abs(delta) < 2) return Promise.resolve();
    var dur = Math.round(Math.min(420, 160 + Math.abs(delta) * 0.12)), t0 = performance.now();
    return new Promise(function (res) {
      function step(t) {
        var k = Math.min(1, (t - t0) / dur), e = 1 - Math.pow(1 - k, 3);
        scrollTo(0, startY + delta * e);
        if (k < 1) requestAnimationFrame(step); else res();
      }
      requestAnimationFrame(step);
    });
  }
  function reveal(el) {
    var r = el.getBoundingClientRect();
    if (r.top >= 60 && r.bottom <= innerHeight - 90) return Promise.resolve();
    return smoothScrollTo(scrollY + r.top + r.height / 2 - innerHeight / 2);
  }
  function fire(el, type, init) {
    var Ctor = type.indexOf('pointer') === 0 && window.PointerEvent ? PointerEvent : MouseEvent;
    el.dispatchEvent(new Ctor(type, Object.assign({ bubbles: true, cancelable: true, view: window, composed: true }, init || {})));
  }

  A.click = async function (id) {
    var el = byId(id);
    if (!el) return '错误：元素 ' + id + ' 已失效，请先重新读取页面（page_read）。';
    await reveal(el);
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
    await reveal(el);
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

  A.scroll = async function (dir, amount) {
    moveToPoint(innerWidth * 0.7, innerHeight * (dir === 'up' || dir === 'top' ? 0.35 : 0.65));
    var h = innerHeight, d = amount || Math.round(h * 0.8);
    var maxY = Math.max(document.documentElement.scrollHeight - innerHeight, 0);
    if (dir === 'top') await smoothScrollTo(0);
    else if (dir === 'bottom') await smoothScrollTo(maxY);
    else if (dir === 'up') await smoothScrollTo(scrollY - d);
    else await smoothScrollTo(scrollY + d);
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
    if (A.native) return on ? 'on' : 'off';
    if (on) ensureCursor();
    if (on && !glow) {
      glow = document.createElement('div');
      glow.style.cssText = 'position:fixed;inset:0;z-index:2147483645;pointer-events:none;border:3px solid rgba(255,255,255,.9);box-sizing:border-box;will-change:opacity;contain:strict;animation:lunoPulse 1.8s ease-in-out infinite';
      var st = document.createElement('style');
      st.textContent = '@keyframes lunoPulse{0%,100%{opacity:.5}50%{opacity:1}}';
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
        setTimeout(function () { if (c.animate) c.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 600, fill: 'forwards' }); }, 4000);
        setTimeout(function () { c.remove(); }, 4700);
      }
    }
    return on ? 'on' : 'off';
  };

  // —— 按坐标操作：给 canvas、游戏、内嵌框架用（坐标是可视区域里的像素）——
  function pointTarget(x, y) {
    var doc = document, ox = 0, oy = 0, el = doc.elementFromPoint(x, y);
    for (var n = 0; el && el.tagName === 'IFRAME' && n < 4; n++) {
      var r = el.getBoundingClientRect(), d = null;
      try { d = el.contentDocument; } catch (e) { d = null; }
      if (!d) return { cross: true, src: el.src || '', lx: x - ox - r.left, ly: y - oy - r.top };
      ox += r.left; oy += r.top; doc = d; el = doc.elementFromPoint(x - ox, y - oy);
    }
    return { el: el, doc: doc, lx: x - ox, ly: y - oy };
  }
  function fireAt(doc, el, type, x, y) {
    var w = doc.defaultView || window, isPtr = type.indexOf('pointer') === 0;
    var C = isPtr && w.PointerEvent ? w.PointerEvent : w.MouseEvent;
    var down = /down|move/.test(type);
    el.dispatchEvent(new C(type, { bubbles: true, cancelable: true, view: w, composed: true, clientX: x, clientY: y, screenX: x, screenY: y,
      button: 0, buttons: down ? 1 : 0, pointerId: 1, pointerType: 'mouse', isPrimary: true }));
  }
  function touchAt(doc, el, type, x, y) {
    try {
      var w = doc.defaultView || window;
      var t = new w.Touch({ identifier: 1, target: el, clientX: x, clientY: y, screenX: x, screenY: y, pageX: x, pageY: y });
      var list = type === 'touchend' ? [] : [t];
      el.dispatchEvent(new w.TouchEvent(type, { bubbles: true, cancelable: true, view: w, touches: list, targetTouches: list, changedTouches: [t] }));
    } catch (e) {}
  }
  function tapDoc(doc, x, y) {
    var el = doc.elementFromPoint(x, y);
    if (!el) return '错误：(' + Math.round(x) + ',' + Math.round(y) + ') 这个位置没有元素';
    touchAt(doc, el, 'touchstart', x, y);
    fireAt(doc, el, 'pointerdown', x, y); fireAt(doc, el, 'mousedown', x, y);
    if (el.focus) try { el.focus({ preventScroll: true }); } catch (e) {}
    touchAt(doc, el, 'touchend', x, y);
    fireAt(doc, el, 'pointerup', x, y); fireAt(doc, el, 'mouseup', x, y);
    if (el.click) el.click(); else fireAt(doc, el, 'click', x, y);
    return '已点击 (' + Math.round(x) + ',' + Math.round(y) + ') 处的 ' + el.tagName.toLowerCase();
  }
  function frame(t) { return new Promise(function (r) { setTimeout(r, t || 16); }); }
  async function dragDoc(doc, x1, y1, x2, y2) {
    var el = doc.elementFromPoint(x1, y1);
    if (!el) return '错误：起点 (' + Math.round(x1) + ',' + Math.round(y1) + ') 没有元素';
    fireAt(doc, el, 'pointerdown', x1, y1); fireAt(doc, el, 'mousedown', x1, y1); touchAt(doc, el, 'touchstart', x1, y1);
    var steps = 14;
    for (var i = 1; i <= steps; i++) {
      var x = x1 + (x2 - x1) * i / steps, y = y1 + (y2 - y1) * i / steps, t = doc.elementFromPoint(x, y) || el;
      fireAt(doc, t, 'pointermove', x, y); fireAt(doc, t, 'mousemove', x, y); touchAt(doc, t, 'touchmove', x, y);
      await frame(16);
    }
    var end = doc.elementFromPoint(x2, y2) || el;
    fireAt(doc, end, 'pointerup', x2, y2); fireAt(doc, end, 'mouseup', x2, y2); touchAt(doc, end, 'touchend', x2, y2);
    return '已从 (' + Math.round(x1) + ',' + Math.round(y1) + ') 拖到 (' + Math.round(x2) + ',' + Math.round(y2) + ')';
  }
  A.tapLocal = function (x, y) { return tapDoc(document, x, y); };
  A.dragLocal = function (x1, y1, x2, y2) { return dragDoc(document, x1, y1, x2, y2); };
  A.clickAt = async function (x, y) {
    x = +x; y = +y;
    if (isNaN(x) || isNaN(y)) return '错误：click_at 需要 x、y';
    await moveToPoint(x, y); press();
    var t = pointTarget(x, y);
    if (t.cross) return JSON.stringify({ cross: true, src: t.src, lx: t.lx, ly: t.ly });
    return tapDoc(t.doc, t.lx, t.ly);
  };
  A.dragAt = async function (x1, y1, x2, y2) {
    x1 = +x1; y1 = +y1; x2 = +x2; y2 = +y2;
    if ([x1, y1, x2, y2].some(isNaN)) return '错误：drag 需要 x、y、x2、y2';
    await moveToPoint(x1, y1); press();
    var t = pointTarget(x1, y1);
    if (t.cross) return JSON.stringify({ cross: true, src: t.src, lx: t.lx, ly: t.ly });
    var p = moveToPoint(x2, y2);
    var r = await dragDoc(t.doc, t.lx, t.ly, x2 - (x1 - t.lx), y2 - (y1 - t.ly));
    await p;
    return r;
  };

  window.__lunoAgent = A;
})();

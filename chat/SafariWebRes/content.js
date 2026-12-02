// 页面里的浮层助手：对话 + 实时操控当前网页（读取、点击、输入、滚动）。
(async function () {
  if (window.top !== window || window.__lunoPanel) return;
  window.__lunoPanel = true;
  const api = typeof browser !== 'undefined' ? browser : chrome;
  const A = window.__lunoAgent;
  if (!A) return;

  let session = ((await api.storage.local.get('lunoSession')).lunoSession) || { messages: [], open: false, ts: 0, resume: null };
  if (Date.now() - (session.ts || 0) > 30 * 60 * 1000) session = { messages: [], open: false, ts: 0, resume: null };
  const save = function () { session.ts = Date.now(); return api.storage.local.set({ lunoSession: session }); };

  const SYSTEM = '你是 LunoX 网页助手，正在帮用户查看和操作他手机 Safari 里的当前网页。先调用 page_read 观察页面，再一步一步操作（page_click / page_type / page_select / page_scroll / page_press / page_navigate），每次操作后根据返回结果确认是否成功，页面变化后重新 page_read。遇到登录、支付、验证码或不可逆操作，先停下来告诉用户。用简洁的中文回答。';
  const num = { type: 'integer', description: '元素编号' };
  const TOOLS = [
    { name: 'page_read', description: '读取当前网页：网址、标题、可操作元素列表（带编号）和页面文字。', parameters: { type: 'object', properties: {} } },
    { name: 'page_click', description: '点击元素（用 page_read 里的编号）。', parameters: { type: 'object', properties: { id: num }, required: ['id'] } },
    { name: 'page_type', description: '在输入框输入文字，submit 为 true 时回车提交。', parameters: { type: 'object', properties: { id: num, text: { type: 'string' }, submit: { type: 'boolean' } }, required: ['id', 'text'] } },
    { name: 'page_select', description: '选择下拉框的一项。', parameters: { type: 'object', properties: { id: num, value: { type: 'string' } }, required: ['id', 'value'] } },
    { name: 'page_scroll', description: '滚动：direction 为 up/down/top/bottom。', parameters: { type: 'object', properties: { direction: { type: 'string' }, amount: { type: 'integer' } }, required: ['direction'] } },
    { name: 'page_press', description: '按键，如 Enter、Tab、Escape。', parameters: { type: 'object', properties: { key: { type: 'string' } }, required: ['key'] } },
    { name: 'page_navigate', description: '在当前标签页打开网址。', parameters: { type: 'object', properties: { url: { type: 'string' } }, required: ['url'] } },
    { name: 'page_back', description: '返回上一页。', parameters: { type: 'object', properties: {} } },
  ];
  const NAV = { page_click: 1, page_type: 1, page_press: 1, page_navigate: 1, page_back: 1 };

  // ---- UI ----
  const host = document.createElement('div');
  host.style.cssText = 'all:initial;position:fixed;z-index:2147483647;left:0;right:0;bottom:0;';
  const root = host.attachShadow({ mode: 'open' });
  root.innerHTML = '<style>' +
    ':host{color-scheme:light dark}*{box-sizing:border-box;font-family:-apple-system,system-ui,sans-serif}' +
    '.panel{margin:0 8px 8px;height:46vh;background:rgba(250,250,250,.96);color:#0d0d0d;border-radius:22px;box-shadow:0 8px 40px rgba(0,0,0,.28);display:flex;flex-direction:column;overflow:hidden;backdrop-filter:blur(20px)}' +
    '@media(prefers-color-scheme:dark){.panel{background:rgba(33,33,33,.96);color:#ececec}.msg.u{background:#303030}.in{background:#303030;color:#ececec}.btn{background:#ececec;color:#0d0d0d}}' +
    '.hd{display:flex;align-items:center;padding:12px 16px 6px;font-weight:600;font-size:15px}.hd span{flex:1}.hd a{font-size:13px;opacity:.6;margin-left:14px}' +
    '.list{flex:1;overflow:auto;padding:6px 14px;font-size:15px;line-height:1.5}' +
    '.msg{margin:8px 0;white-space:pre-wrap;word-break:break-word}.msg.u{background:#f0f0f0;padding:9px 13px;border-radius:16px;margin-left:36px}' +
    '.tool{font-size:12px;opacity:.6;margin:4px 0}.row{display:flex;gap:8px;padding:8px 10px 12px}' +
    '.in{flex:1;border:0;border-radius:18px;padding:11px 14px;font-size:16px;background:#ececec;color:#0d0d0d;outline:0}' +
    '.btn{border:0;border-radius:50%;width:40px;height:40px;background:#0d0d0d;color:#fff;font-size:18px}.pill{position:fixed}' +
    '</style><div class="panel" part="panel"><div class="hd"><span>LunoX 网页助手</span><a id="cfg">设置</a><a id="x">关闭</a></div><div class="list" id="list"></div>' +
    '<div class="row"><input class="in" id="in" placeholder="让 AI 看着网页帮你做…"><button class="btn" id="go">↑</button></div></div>';
  const $ = function (id) { return root.getElementById(id); };
  const list = $('list');
  let running = false, stop = false;

  function add(cls, text) { const d = document.createElement('div'); d.className = cls; d.textContent = text; list.appendChild(d); list.scrollTop = list.scrollHeight; return d; }
  function render() {
    list.innerHTML = '';
    session.messages.forEach(function (m) {
      if (m.role === 'user') add('msg u', m.content);
      else if (m.role === 'assistant') { if (m.content) add('msg', m.content); (m.tool_calls || []).forEach(function (t) { add('tool', '🛠 ' + t.function.name); }); }
    });
  }
  function show(on) {
    session.open = on;
    if (on && !host.isConnected) document.documentElement.appendChild(host);
    if (!on && host.isConnected) host.remove();
    save();
  }
  $('x').onclick = function () { stop = true; show(false); };
  $('cfg').onclick = function () { api.runtime.sendMessage({ type: 'options' }); try { api.runtime.openOptionsPage(); } catch (e) {} };
  $('go').onclick = send;
  $('in').addEventListener('keydown', function (e) { if (e.key === 'Enter') send(); });
  api.runtime.onMessage.addListener(function (m) { if (m && m.type === 'toggle') show(!host.isConnected); });

  // ---- LLM ----
  function llm(onText) {
    return new Promise(function (resolve) {
      const port = api.runtime.connect();
      let text = '', calls = {}, err = null;
      port.onMessage.addListener(function (m) {
        if (m.type === 'text') { text += m.text; onText(text); }
        else if (m.type === 'tool') { const c = calls[m.index] || (calls[m.index] = { id: m.id || ('call_' + Math.random().toString(36).slice(2, 9)), name: '', args: '' }); if (m.id) c.id = m.id; if (m.name && m.name !== c.name) c.name += m.name; c.args += m.args || ''; }
        else if (m.type === 'error') err = m.message;
        else if (m.type === 'done') { port.disconnect(); resolve({ text: text, calls: Object.keys(calls).sort().map(function (k) { return calls[k]; }).filter(function (c) { return c.name; }), error: err }); }
      });
      port.postMessage({ type: 'chat', system: SYSTEM + '\n当前网页：' + location.href + '（' + document.title + '）', messages: session.messages, tools: TOOLS });
    });
  }

  // ---- 工具执行 ----
  const sleep = function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
  async function exec(name, a) {
    switch (name) {
      case 'page_read': return A.snapshot();
      case 'page_click': return await A.click(a.id);
      case 'page_type': return await A.type(a.id, a.text, !!a.submit);
      case 'page_select': return await A.select(a.id, a.value);
      case 'page_scroll': return A.scroll(a.direction, a.amount || 0);
      case 'page_press': return A.press(a.key || 'Enter');
      case 'page_navigate': { let u = a.url || ''; if (!/^[a-z]+:/i.test(u)) u = 'https://' + u; location.href = u; return '正在打开 ' + u; }
      case 'page_back': history.back(); return '已返回上一页';
    }
    return '未知工具 ' + name;
  }

  async function loop() {
    if (running) return;
    running = true; stop = false; A.setActive(true);
    try {
      for (let step = 0; step < 24 && !stop; step++) {
        const bubble = add('msg', '…');
        const r = await llm(function (t) { bubble.textContent = t; list.scrollTop = list.scrollHeight; });
        if (r.error) { bubble.textContent = '⚠️ ' + r.error; break; }
        if (!r.text) bubble.remove();
        const am = { role: 'assistant', content: r.text };
        if (r.calls.length) am.tool_calls = r.calls.map(function (c) { return { id: c.id, type: 'function', function: { name: c.name, arguments: c.args || '{}' } }; });
        session.messages.push(am); await save();
        if (!r.calls.length) break;
        for (const c of r.calls) {
          add('tool', '🛠 ' + c.name);
          let args = {}; try { args = JSON.parse(c.args || '{}'); } catch (e) {}
          if (NAV[c.name]) { session.resume = { id: c.id, name: c.name }; await save(); }
          let out;
          try { out = await exec(c.name, args); } catch (e) { out = '错误：' + (e && e.message || e); }
          if (NAV[c.name]) { await sleep(1100); }
          session.resume = null;
          session.messages.push({ role: 'tool', tool_call_id: c.id, name: c.name, content: String(out).slice(0, 14000) });
          await save();
          if (stop) break;
        }
      }
    } finally { running = false; A.setActive(false); await save(); }
  }

  function send() {
    const v = $('in').value.trim();
    if (!v || running) return;
    $('in').value = '';
    session.messages.push({ role: 'user', content: v }); add('msg u', v); save();
    loop();
  }

  // ---- 恢复（页面跳转后继续）----
  if (session.open) {
    document.documentElement.appendChild(host); render();
    if (session.resume) {
      const last = session.messages[session.messages.length - 1];
      const calls = (last && last.tool_calls) || [];
      const have = {}; session.messages.forEach(function (m) { if (m.role === 'tool') have[m.tool_call_id] = 1; });
      calls.forEach(function (tc) {
        if (have[tc.id]) return;
        const isNav = tc.id === session.resume.id;
        session.messages.push({ role: 'tool', tool_call_id: tc.id, name: tc.function.name, content: isNav ? '已执行，页面现在是：' + location.href + '（' + document.title + '）' : '（因页面跳转，未执行）' });
      });
      session.resume = null; await save();
      loop();
    }
  }
})();

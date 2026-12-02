// LLM 代理：内容脚本不能直接跨域请求，所以由后台脚本调用模型。
const api = typeof browser !== 'undefined' ? browser : chrome;

api.runtime.onConnect.addListener(function (port) {
  port.onMessage.addListener(async function (msg) {
    if (msg.type !== 'chat') return;
    const cfg = ((await api.storage.local.get('cfg')).cfg) || {};
    try {
      if (!cfg.model || !cfg.baseURL && cfg.kind === 'openai') throw new Error('请先在扩展设置里填写服务商地址、Key 和模型');
      if (cfg.kind === 'anthropic') await claude(cfg, msg, port);
      else if (cfg.kind === 'gemini') await gemini(cfg, msg, port);
      else await openai(cfg, msg, port);
    } catch (e) { port.postMessage({ type: 'error', message: String(e && e.message || e) }); }
    port.postMessage({ type: 'done' });
  });
});

function pickKey(cfg) { return (cfg.apiKey || '').split(/[,\n;]/).map(function (s) { return s.trim(); }).filter(Boolean)[0] || ''; }
function trim(u) { return (u || '').replace(/\/+$/, ''); }

async function openai(cfg, msg, port) {
  const url = trim(cfg.baseURL) + (/\/chat\/completions$/.test(cfg.baseURL) ? '' : '/chat/completions');
  const body = { model: cfg.model, stream: true, messages: [{ role: 'system', content: msg.system }].concat(msg.messages) };
  if (msg.tools && msg.tools.length) body.tools = msg.tools.map(function (t) { return { type: 'function', function: t }; });
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + pickKey(cfg) }, body: JSON.stringify(body) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + (await r.text()).slice(0, 200));
  const reader = r.body.getReader(), dec = new TextDecoder();
  let buf = '';
  for (;;) {
    const x = await reader.read();
    if (x.done) break;
    buf += dec.decode(x.value, { stream: true });
    let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, i).trim(); buf = buf.slice(i + 1);
      if (!line.startsWith('data:')) continue;
      const p = line.slice(5).trim();
      if (p === '[DONE]') return;
      try {
        const d = JSON.parse(p).choices[0].delta || {};
        if (d.content) port.postMessage({ type: 'text', text: d.content });
        (d.tool_calls || []).forEach(function (tc) {
          port.postMessage({ type: 'tool', index: tc.index || 0, id: tc.id, name: tc.function && tc.function.name, args: tc.function && tc.function.arguments || '' });
        });
      } catch (e) {}
    }
  }
}

async function claude(cfg, msg, port) {
  let base = trim(cfg.baseURL) || 'https://api.anthropic.com';
  const url = base + (/\/v1$/.test(base) ? '/messages' : '/v1/messages');
  const msgs = [];
  msg.messages.forEach(function (m) {
    if (m.role === 'tool') {
      msgs.push({ role: 'user', content: [{ type: 'tool_result', tool_use_id: m.tool_call_id, content: m.content }] });
    } else if (m.role === 'assistant') {
      const blocks = [];
      if (m.content) blocks.push({ type: 'text', text: m.content });
      (m.tool_calls || []).forEach(function (tc) {
        let input = {}; try { input = JSON.parse(tc.function.arguments || '{}'); } catch (e) {}
        blocks.push({ type: 'tool_use', id: tc.id, name: tc.function.name, input: input });
      });
      msgs.push({ role: 'assistant', content: blocks });
    } else msgs.push({ role: 'user', content: m.content });
  });
  const body = { model: cfg.model, max_tokens: 4096, system: msg.system, messages: msgs };
  if (msg.tools && msg.tools.length) body.tools = msg.tools.map(function (t) { return { name: t.name, description: t.description, input_schema: t.parameters }; });
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-api-key': pickKey(cfg), 'anthropic-version': '2023-06-01', 'anthropic-dangerous-direct-browser-access': 'true' }, body: JSON.stringify(body) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + (await r.text()).slice(0, 200));
  const j = await r.json();
  let idx = 0;
  (j.content || []).forEach(function (b) {
    if (b.type === 'text') port.postMessage({ type: 'text', text: b.text });
    if (b.type === 'tool_use') port.postMessage({ type: 'tool', index: idx++, id: b.id, name: b.name, args: JSON.stringify(b.input || {}) });
  });
}

async function gemini(cfg, msg, port) {
  const base = trim(cfg.baseURL) || 'https://generativelanguage.googleapis.com';
  const url = base + (base.indexOf('/v1') >= 0 ? '' : '/v1beta') + '/models/' + cfg.model + ':generateContent';
  const contents = [];
  msg.messages.forEach(function (m) {
    if (m.role === 'tool') contents.push({ role: 'user', parts: [{ functionResponse: { name: m.name || 'tool', response: { result: m.content } } }] });
    else if (m.role === 'assistant') {
      const parts = [];
      if (m.content) parts.push({ text: m.content });
      (m.tool_calls || []).forEach(function (tc) { let a = {}; try { a = JSON.parse(tc.function.arguments || '{}'); } catch (e) {} parts.push({ functionCall: { name: tc.function.name, args: a } }); });
      contents.push({ role: 'model', parts: parts });
    } else contents.push({ role: 'user', parts: [{ text: m.content }] });
  });
  const clean = function (v) { if (Array.isArray(v)) return v.map(clean); if (v && typeof v === 'object') { const o = {}; Object.keys(v).forEach(function (k) { if (k !== 'additionalProperties' && k !== '$schema') o[k] = clean(v[k]); }); return o; } return v; };
  const body = { systemInstruction: { parts: [{ text: msg.system }] }, contents: contents };
  if (msg.tools && msg.tools.length) body.tools = [{ functionDeclarations: msg.tools.map(clean) }];
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-goog-api-key': pickKey(cfg) }, body: JSON.stringify(body) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + (await r.text()).slice(0, 200));
  const j = await r.json();
  let idx = 0;
  ((((j.candidates || [])[0] || {}).content || {}).parts || []).forEach(function (p) {
    if (p.text) port.postMessage({ type: 'text', text: p.text });
    if (p.functionCall) port.postMessage({ type: 'tool', index: idx++, id: 'call_' + Math.random().toString(36).slice(2, 10), name: p.functionCall.name, args: JSON.stringify(p.functionCall.args || {}) });
  });
}

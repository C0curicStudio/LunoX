// LLM 代理：内容脚本不能直接跨域请求，所以由后台脚本调用模型。
const api = typeof browser !== 'undefined' ? browser : chrome;

api.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
  if (msg && msg.type === 'hub') {
    appHub(true).then(function (h) { sendResponse({ hub: h }); }, function (e) { sendResponse({ error: String(e && e.message || e) }); });
    return true;
  }
  if (msg && msg.type === 'shot') {
    api.tabs.captureVisibleTab(null, { format: 'jpeg', quality: 60 }).then(function (d) { sendResponse({ dataUrl: d }); }, function () { sendResponse({}); });
    return true;
  }
});

function splitContent(c) {
  if (!Array.isArray(c)) return { text: c || '', images: [] };
  let text = '', images = [];
  c.forEach(function (p) {
    if (p.type === 'text') text += p.text;
    else if (p.type === 'image_url') { const m = /^data:([^;]+);base64,(.*)$/.exec(p.image_url.url || ''); if (m) images.push({ mime: m[1], data: m[2] }); }
  });
  return { text: text, images: images };
}

api.runtime.onConnect.addListener(function (port) {
  port.onMessage.addListener(async function (msg) {
    if (msg.type !== 'chat') return;
    try {
      const cfg = await appConfig(msg.sel);
      if (!cfg.model || !cfg.baseURL && cfg.kind === 'openai') throw new Error('请先在 LunoX 里选择服务商和模型');
      if (cfg.kind === 'anthropic') await claude(cfg, msg, port);
      else if (cfg.kind === 'gemini') await gemini(cfg, msg, port);
      else await openai(cfg, msg, port);
    } catch (e) { port.postMessage({ type: 'error', message: String(e && e.message || e) }); }
    port.postMessage({ type: 'done' });
  });
});

// 模型配置来自 LunoX App（原生消息 → App Group），扩展本身不需要设置。
let cached = null, cachedAt = 0;
async function appHub(fresh) {
  if (!fresh && cached && Date.now() - cachedAt < 15000) return cached;
  const r = await api.runtime.sendNativeMessage('app.lunox.browser', { type: 'getConfig' });
  if (!r || !r.hub) throw new Error((r && r.error) || '无法读取 LunoX 的模型配置，请先打开 LunoX 选择模型');
  cached = r.hub; cachedAt = Date.now();
  return cached;
}
// 合并 App 里的当前选择和扩展里的临时选择（模型、思考强度）
async function appConfig(sel) {
  const h = await appHub(false);
  sel = sel || {};
  const p = h.providers.find(function (x) { return x.id === sel.pid; }) || h.providers.find(function (x) { return x.id === h.pid; }) || h.providers[0];
  const model = (sel.model && p.models.indexOf(sel.model) >= 0 ? sel.model : '') || (p.id === h.pid ? h.model : '') || p.models[0] || '';
  const effort = typeof sel.effort === 'number' ? sel.effort : (h.effort || 0);
  return { kind: p.kind, baseURL: p.baseURL, apiKey: p.apiKey, model: model, effort: effort };
}

function pickKey(cfg) { return (cfg.apiKey || '').split(/[,\n;]/).map(function (s) { return s.trim(); }).filter(Boolean)[0] || ''; }
function trim(u) { return (u || '').replace(/\/+$/, ''); }

async function openai(cfg, msg, port) {
  const url = trim(cfg.baseURL) + (/\/chat\/completions$/.test(cfg.baseURL) ? '' : '/chat/completions');
  const body = { model: cfg.model, stream: true, messages: [{ role: 'system', content: msg.system }].concat(msg.messages) };
  const m = cfg.model.toLowerCase(), official = /(^|\.)openai\.com$/.test((function () { try { return new URL(cfg.baseURL).hostname; } catch (e) { return ''; } })());
  if (cfg.effort >= 2 && cfg.effort <= 4) body.reasoning_effort = ['low', 'medium', 'high'][cfg.effort - 2];
  if (cfg.effort === 1) {
    if (official) { if (m.indexOf('gpt-5') === 0) body.reasoning_effort = /5\.[12]/.test(m) ? 'none' : 'minimal'; else if (m.charAt(0) === 'o') body.reasoning_effort = 'low'; }
    else { body.thinking = { type: 'disabled' }; body.enable_thinking = false; }
  }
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
    } else {
      const sc = splitContent(m.content);
      const blocks = sc.images.map(function (i) { return { type: 'image', source: { type: 'base64', media_type: i.mime, data: i.data } }; });
      blocks.push({ type: 'text', text: sc.text || ' ' });
      msgs.push({ role: 'user', content: blocks });
    }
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
    } else {
      const sc = splitContent(m.content);
      const parts = sc.images.map(function (i) { return { inline_data: { mime_type: i.mime, data: i.data } }; });
      parts.push({ text: sc.text || ' ' });
      contents.push({ role: 'user', parts: parts });
    }
  });
  const clean = function (v) { if (Array.isArray(v)) return v.map(clean); if (v && typeof v === 'object') { const o = {}; Object.keys(v).forEach(function (k) { if (k !== 'additionalProperties' && k !== '$schema') o[k] = clean(v[k]); }); return o; } return v; };
  const body = { systemInstruction: { parts: [{ text: msg.system }] }, contents: contents };
  if (msg.tools && msg.tools.length) body.tools = [{ functionDeclarations: msg.tools.map(clean) }];
  if (cfg.effort === 1) body.generationConfig = { thinkingConfig: { thinkingBudget: /pro/i.test(cfg.model) ? 128 : 0 } };
  else if (cfg.effort >= 2) body.generationConfig = { thinkingConfig: { thinkingBudget: [1024, 8192, 24576][cfg.effort - 2] } };
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-goog-api-key': pickKey(cfg) }, body: JSON.stringify(body) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + (await r.text()).slice(0, 200));
  const j = await r.json();
  let idx = 0;
  ((((j.candidates || [])[0] || {}).content || {}).parts || []).forEach(function (p) {
    if (p.text && !p.thought) port.postMessage({ type: 'text', text: p.text });
    if (p.functionCall) port.postMessage({ type: 'tool', index: idx++, id: 'call_' + Math.random().toString(36).slice(2, 10), name: p.functionCall.name, args: JSON.stringify(p.functionCall.args || {}) });
  });
}

const api = typeof browser !== 'undefined' ? browser : chrome;
const ids = ['kind', 'baseURL', 'apiKey', 'model'];
api.storage.local.get('cfg').then(function (r) { const c = r.cfg || {}; ids.forEach(function (i) { if (c[i]) document.getElementById(i).value = c[i]; }); });
document.getElementById('save').onclick = function () {
  const c = {}; ids.forEach(function (i) { c[i] = document.getElementById(i).value.trim(); });
  api.storage.local.set({ cfg: c }).then(function () { document.getElementById('msg').textContent = '已保存'; });
};

const api = typeof browser !== 'undefined' ? browser : chrome;
document.getElementById('open').onclick = async function () {
  const tabs = await api.tabs.query({ active: true, currentWindow: true });
  if (tabs[0]) api.tabs.sendMessage(tabs[0].id, { type: 'toggle' });
  window.close();
};
document.getElementById('opt').onclick = function () { api.runtime.openOptionsPage(); window.close(); };

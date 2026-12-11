// Paste this entire script into the console of the authenticated calendar website.
// Select the standalone .ps1 file. Its contents are stored, never executed here.
(async () => {
  'use strict';
  const CFG = {
    PROJECT_ID: 'LISTENER',
    MAX_NOTE_CHARS: 1024,
    START_DATE: '2026-12-01',
    END_DATE: '2026-12-31',
    MAX_NOTES_PER_DAY: 3,
    DELETE_OLD_SAME_PROJECT: true,
    EVENT_ENDPOINT: '/rest/welcome/personalEvents/ru',
    CALENDAR_ENDPOINT: '/rest/welcome/calendarEvents/ru',
    SID_OVERRIDE: '',
    TOKEN_OVERRIDE: '',
    DELAY_MS: 200
  };
  const PREFIX = `PS1BUNDLE_${CFG.PROJECT_ID}_`;
  const pause = () => new Promise(resolve => setTimeout(resolve, CFG.DELAY_MS));
  const sha256 = async bytes => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), b => b.toString(16).padStart(2, '0')).join('');
  const encode = bytes => {
    let text = '';
    for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768));
    return btoa(text);
  };
  const decode = text => Uint8Array.from(atob(text), c => c.charCodeAt(0));
  const noteText = raw => {
    const doc = new DOMParser().parseFromString(String(raw || ''), 'text/html');
    return (doc.body.textContent || '').trim();
  };
  function findCredential(name) {
    const override = name === 'sid' ? CFG.SID_OVERRIDE : CFG.TOKEN_OVERRIDE;
    if (override) return override;
    const names = name === 'sid' ? ['sid', 'plt_sid'] : ['auth_token', 'token'];
    for (const storage of [localStorage, sessionStorage]) {
      for (let i = 0; i < storage.length; i++) {
        const key = storage.key(i), raw = storage.getItem(key);
        if (!raw) continue;
        let value;
        try { value = JSON.parse(raw); } catch { value = raw; }
        if (names.includes(key.toLowerCase()) && typeof value === 'string' && value) return value;
        const stack = [value];
        while (stack.length) {
          const item = stack.pop();
          if (!item || typeof item !== 'object') continue;
          for (const [k, v] of Object.entries(item)) {
            if (names.includes(k.toLowerCase()) && typeof v === 'string' && v) return v;
            if (v && typeof v === 'object') stack.push(v);
          }
        }
      }
    }
    if (name === 'sid') {
      const cookie = document.cookie.split(';').map(x => x.trim()).find(x => x.startsWith('plt_sid='));
      if (cookie) return decodeURIComponent(cookie.slice(8));
    }
    // plt_auth_cookie is not the API token. Do not guess from arbitrary UUIDs.
    return '';
  }
  function chooseFile() {
    return new Promise(resolve => {
      const panel = document.createElement('div');
      panel.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:#000a;display:grid;place-items:center;font:16px sans-serif';
      panel.innerHTML = '<div style="background:white;color:#222;padding:24px;border-radius:12px;max-width:560px"><h3>Сохранить PowerShell-скрипт в календаре</h3><p>Выбери calendar-listener.ps1. Файл будет сжат и сохранён частями; запускаться он не будет.</p><input type="file" accept=".ps1"><p><button type="button">Отмена</button></p></div>';
      panel.querySelector('button').onclick = () => { panel.remove(); resolve(null); };
      panel.querySelector('input').onchange = event => {
        const file = event.target.files[0];
        if (file) { panel.remove(); resolve(file); }
      };
      document.body.appendChild(panel);
    });
  }
  const dateOf = value => {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new Error('Дата должна иметь формат YYYY-MM-DD.');
    const [y, m, d] = value.split('-').map(Number), date = new Date(y, m - 1, d);
    if (date.getFullYear() !== y || date.getMonth() !== m - 1 || date.getDate() !== d) throw new Error('Некорректная дата.');
    return date;
  };
  const formatDate = date => `${String(date.getDate()).padStart(2, '0')}-${String(date.getMonth() + 1).padStart(2, '0')}-${date.getFullYear()}`;
  const created = [];
  try {
    if (!/^[A-Z0-9_]+$/i.test(CFG.PROJECT_ID)) throw new Error('Некорректный PROJECT_ID.');
    if (!Number.isInteger(CFG.MAX_NOTE_CHARS) || CFG.MAX_NOTE_CHARS < 512 || !Number.isInteger(CFG.MAX_NOTES_PER_DAY) || CFG.MAX_NOTES_PER_DAY < 1) throw new Error('Некорректный размер частей или число заметок в день.');
    if (!globalThis.CompressionStream || !globalThis.DecompressionStream || !crypto.subtle) throw new Error('Браузер не поддерживает необходимые функции сжатия и SHA-256.');
    const sid = findCredential('sid'), token = findCredential('token');
    if (!sid || !token) throw new Error('Не найден sid/token. Укажи SID_OVERRIDE и TOKEN_OVERRIDE из заголовков запроса calendarEvents (не plt_auth_cookie).');
    const headers = { Accept: 'application/json, text/plain, */*', 'Content-Type': 'application/json', sid, token };
    async function request(url, options = {}) {
      const response = await fetch(url, { credentials: 'include', redirect: 'error', ...options, headers });
      if (!response.ok) throw new Error(`HTTP ${response.status}: ${url.split('?')[0]}`);
      return response;
    }
    async function getEvents() {
      const data = await (await request(CFG.CALENDAR_ENDPOINT)).json();
      if (!Array.isArray(data)) throw new Error('Календарь вернул не массив событий.');
      return data;
    }
    const file = await chooseFile();
    if (!file) { console.log('Отменено.'); return; }
    if (!/\.ps1$/i.test(file.name) || !file.size) throw new Error('Выбери непустой файл .ps1.');
    const original = new Uint8Array(await file.arrayBuffer());
    const packed = new Uint8Array(await new Response(new Blob([original]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer());
    const b64 = encode(packed), chunks = [];
    for (let i = 0; i < b64.length; i += CFG.MAX_NOTE_CHARS) chunks.push(b64.slice(i, i + CFG.MAX_NOTE_CHARS));
    const version = crypto.randomUUID().replaceAll('-', '');
    const base = `${PREFIX}${version}_`;
    const manifest = {
      format: 'ps1-gzip-base64-v1', project: CFG.PROJECT_ID, version,
      filename: file.name, parts: chunks.length, bytes: original.length,
      sha256: await sha256(original), createdUtc: new Date().toISOString()
    };
    const meta = JSON.stringify(manifest);
    if (meta.length > CFG.MAX_NOTE_CHARS) throw new Error('Имя файла или параметры слишком длинные для заметки META.');
    const start = dateOf(CFG.START_DATE), end = dateOf(CFG.END_DATE);
    const days = Math.round((Date.UTC(end.getFullYear(), end.getMonth(), end.getDate()) - Date.UTC(start.getFullYear(), start.getMonth(), start.getDate())) / 86400000) + 1;
    const required = chunks.length + 1; // One extra note stores the manifest.
    if (days <= 0 || required > days * CFG.MAX_NOTES_PER_DAY) throw new Error(`Нужно ${required} заметок. Увеличь диапазон дат или MAX_NOTES_PER_DAY.`);
    const partTitle = i => `${base}${String(i + 1).padStart(3, '0')}_${String(chunks.length).padStart(3, '0')}`;
    const previous = (await getEvents()).filter(e => e?.type === 'personal' && String(e.title || '').startsWith(PREFIX));
    const summary = `Файл: ${file.name}\nИсходный размер: ${original.length} байт; GZip: ${packed.length} байт.\nБудет создано ${required} заметок (${chunks.length} частей + META).\nДаты: ${CFG.START_DATE} — ${CFG.END_DATE}.\nСтарых заметок этого проекта: ${previous.length}.\nУдалить старые после проверки: ${CFG.DELETE_OLD_SAME_PROJECT ? 'да' : 'нет'}.\n\nДля загрузки введи ЗАЛИТЬ`;
    if (prompt(summary) !== 'ЗАЛИТЬ') { console.log('Отменено.'); return; }
    async function create(index, title, description) {
      const date = new Date(start); date.setDate(date.getDate() + Math.floor(index / CFG.MAX_NOTES_PER_DAY));
      const dateStr = formatDate(date), ms = date.getTime();
      const result = await (await request(CFG.EVENT_ENDPOINT, { method: 'POST', body: JSON.stringify({
        start: ms, end: ms, title, allDay: true, type: 'personal', description, important: false,
        startDate: dateStr, endDate: dateStr, startTime: null, endTime: null
      }) })).json();
      if (!result?.saved) throw new Error(`Сервер не подтвердил сохранение ${title}.`);
      created.push(title);
      console.log(`Сохранено ${created.length}/${required}: ${title}`);
      await pause();
    }
    for (let i = 0; i < chunks.length; i++) await create(i, partTitle(i), chunks[i]);
    // Read back every part before publishing META or deleting any older version.
    const uploaded = (await getEvents()).filter(e => e?.type === 'personal' && String(e.title || '').startsWith(base));
    const restored = [];
    for (let i = 0; i < chunks.length; i++) {
      const matches = uploaded.filter(e => e.title === partTitle(i));
      if (matches.length !== 1) throw new Error(`Часть ${i + 1}: отсутствует или продублирована.`);
      const value = noteText(matches[0].description).replace(/\s/g, '');
      if (value !== chunks[i]) throw new Error(`Часть ${i + 1} повреждена или обрезана сервером.`);
      restored.push(value);
    }
    const unpacked = new Uint8Array(await new Response(new Blob([decode(restored.join(''))]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer());
    if (unpacked.length !== manifest.bytes || await sha256(unpacked) !== manifest.sha256) throw new Error('Контрольная сумма скачанных частей не совпала.');
    await create(chunks.length, `${base}META`, meta);
    const metas = (await getEvents()).filter(e => e?.type === 'personal' && e.title === `${base}META`);
    if (metas.length !== 1 || noteText(metas[0].description) !== meta) throw new Error('Не удалось проверить META. Старые заметки сохранены.');
    let deleteFailures = 0;
    if (CFG.DELETE_OLD_SAME_PROJECT) {
      for (const event of previous) {
        if (event.id == null) { deleteFailures++; continue; }
        try { await request(`/rest/welcome/personalEvents/${encodeURIComponent(event.id)}/ru`, { method: 'DELETE' }); }
        catch { deleteFailures++; }
        await pause();
      }
    }
    console.log(`Готово: ${file.name}, проект ${CFG.PROJECT_ID}, версия ${version}. Все части прочитаны обратно, SHA-256 совпал.`);
    if (deleteFailures) console.warn(`Не удалено старых заметок: ${deleteFailures}. Новая версия проверена и сохранена.`);
  } catch (error) {
    console.error(error.message);
    if (created.length) console.warn(`Созданные заметки оставлены для проверки (${created.length}). Незавершённую версию без проверенной META сборщик использовать не должен.`, created);
  }
})();

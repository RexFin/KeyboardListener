(async () => {
  const MAX_DESCRIPTION_CHARS = 1024;

  const START_DATE = "2026-05-01";
  const END_DATE = "2026-05-31";
  const MAX_NOTES_PER_DAY = 5;

  const TITLE_PREFIX = "QA_NET";
  const EVENT_ENDPOINT = "/rest/welcome/personalEvents/ru";

  const SID_OVERRIDE = "";
  const TOKEN_OVERRIDE = "";

  const DELAY_MS = 250;

  function findValue(name) {
    if (name === "sid" && SID_OVERRIDE) return SID_OVERRIDE;
    if (name === "token" && TOKEN_OVERRIDE) return TOKEN_OVERRIDE;

    for (const storage of [localStorage, sessionStorage]) {
      for (let i = 0; i < storage.length; i++) {
        const key = storage.key(i);
        const raw = storage.getItem(key);
        if (!raw) continue;

        if (key.toLowerCase().includes(name.toLowerCase())) return raw;

        if (name === "token") {
          const m = raw.match(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i);
          if (m) return m[0];
        }

        if (name === "sid") {
          const m = raw.match(/\b[a-f0-9]{32}\b/i);
          if (m) return m[0];
        }

        try {
          const obj = JSON.parse(raw);
          const stack = [obj];
          while (stack.length) {
            const x = stack.pop();
            if (!x || typeof x !== "object") continue;
            for (const [k, v] of Object.entries(x)) {
              if (k.toLowerCase() === name.toLowerCase() && typeof v === "string") return v;
              if (v && typeof v === "object") stack.push(v);
            }
          }
        } catch {}
      }
    }

    return "";
  }

  const sid = findValue("sid");
  const token = findValue("token");

  if (!sid || !token) {
    console.error("Не нашёл sid/token. Вставь их вручную в SID_OVERRIDE / TOKEN_OVERRIDE.");
    return;
  }

  const headers = {
    "Accept": "application/json, text/plain, */*",
    "Content-Type": "application/json",
    "sid": sid,
    "token": token
  };

  function askLargeText() {
    return new Promise(resolve => {
      const overlay = document.createElement("div");
      overlay.style.cssText = `
        position: fixed;
        inset: 0;
        z-index: 999999;
        background: rgba(0,0,0,.65);
        display: flex;
        align-items: center;
        justify-content: center;
        font-family: Arial, sans-serif;
      `;

      overlay.innerHTML = `
        <div style="width:min(1000px,94vw);height:min(760px,90vh);background:white;border-radius:12px;padding:16px;box-shadow:0 10px 40px rgba(0,0,0,.35);display:flex;flex-direction:column;gap:10px;">
          <div style="font-size:18px;font-weight:700;">Вставь все question/answer</div>
          <div style="font-size:13px;color:#555;">
            Распределение: 1–31 мая 2026, максимум 3 заметки на день, до 1024 символов в описании.
          </div>
          <textarea id="qa_input" style="flex:1;width:100%;resize:none;font-family:monospace;font-size:13px;padding:10px;box-sizing:border-box;"></textarea>
          <div style="display:flex;gap:8px;justify-content:flex-end;">
            <button id="cancel">Отмена</button>
            <button id="go" style="font-weight:700;">Продолжить</button>
          </div>
        </div>
      `;

      document.body.appendChild(overlay);

      overlay.querySelector("#cancel").onclick = () => {
        overlay.remove();
        resolve("");
      };

      overlay.querySelector("#go").onclick = () => {
        const value = overlay.querySelector("#qa_input").value;
        overlay.remove();
        resolve(value);
      };

      overlay.querySelector("#qa_input").focus();
    });
  }

  function normalizeText(s) {
    return String(s || "")
      .replace(/\r\n/g, "\n")
      .replace(/[ \t]+\n/g, "\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim();
  }

  function questionNumber(q) {
    const m = q.trim().match(/^(\d+)\s*\./);
    return m ? Number(m[1]) : null;
  }

  function parsePairs(text) {
    const re = /<question>\s*([\s\S]*?)\s*<\/question>\s*<answer>\s*([\s\S]*?)\s*<\/answer>/gi;
    const pairs = [];
    let m;

    while ((m = re.exec(text))) {
      const question = normalizeText(m[1]);
      const answer = normalizeText(m[2]);

      const block = normalizeText(`${question}\nОтвет: ${answer}`);

      pairs.push({
        number: questionNumber(question),
        question,
        answer,
        block,
        length: block.length
      });
    }

    return pairs;
  }

  function packPairs(pairs) {
    const chunks = [];
    let current = [];
    let text = "";

    for (const p of pairs) {
      if (p.block.length > MAX_DESCRIPTION_CHARS) {
        throw new Error(`Вопрос №${p.number ?? "?"} длиннее 1024 символов сам по себе: ${p.block.length}`);
      }

      const candidate = text ? `${text}\n\n${p.block}` : p.block;

      if (candidate.length <= MAX_DESCRIPTION_CHARS) {
        current.push(p);
        text = candidate;
      } else {
        chunks.push({
          pairs: current,
          text,
          length: text.length,
          first: current[0].number,
          last: current[current.length - 1].number
        });

        current = [p];
        text = p.block;
      }
    }

    if (current.length) {
      chunks.push({
        pairs: current,
        text,
        length: text.length,
        first: current[0].number,
        last: current[current.length - 1].number
      });
    }

    return chunks;
  }

  function parseDate(s) {
    const [y, m, d] = s.split("-").map(Number);
    return new Date(y, m - 1, d);
  }

  function pad(n) {
    return String(n).padStart(2, "0");
  }

  function formatDate(d) {
    return `${pad(d.getDate())}-${pad(d.getMonth() + 1)}-${d.getFullYear()}`;
  }

  function addDays(d, days) {
    const x = new Date(d);
    x.setDate(x.getDate() + days);
    return x;
  }

  function diffDays(a, b) {
    const A = new Date(a.getFullYear(), a.getMonth(), a.getDate()).getTime();
    const B = new Date(b.getFullYear(), b.getMonth(), b.getDate()).getTime();
    return Math.round((B - A) / 86400000);
  }

  function dayStartMs(d) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  }

  async function createNote(date, title, description) {
    const dateStr = formatDate(date);
    const startMs = dayStartMs(date);

    const body = {
      start: startMs,
      end: startMs,
      title,
      allDay: true,
      type: "personal",
      description,
      important: false,
      startDate: dateStr,
      endDate: dateStr,
      startTime: null,
      endTime: null
    };

    const res = await fetch(EVENT_ENDPOINT, {
      method: "POST",
      credentials: "include",
      headers,
      body: JSON.stringify(body)
    });

    const text = await res.text();

    let json = null;
    try {
      json = JSON.parse(text);
    } catch {}

    if (!res.ok || !json?.saved) {
      throw new Error(`Ошибка создания: status=${res.status}, response=${text.slice(0, 700)}`);
    }

    return json.saved;
  }

  const raw = await askLargeText();

  if (!raw.trim()) {
    console.log("Отменено: текст не вставлен.");
    return;
  }

  const pairs = parsePairs(raw);
  if (!pairs.length) {
    console.error("Не нашёл пары <question>...</question><answer>...</answer>.");
    return;
  }

  const chunks = packPairs(pairs);

  const startDate = parseDate(START_DATE);
  const endDate = parseDate(END_DATE);
  const totalDays = diffDays(startDate, endDate) + 1;
  const maxSlots = totalDays * MAX_NOTES_PER_DAY;

  console.log(`Вопросов: ${pairs.length}`);
  console.log(`Заметок нужно: ${chunks.length}`);
  console.log(`Доступно слотов: ${maxSlots} (${totalDays} дней × ${MAX_NOTES_PER_DAY})`);

  if (chunks.length > maxSlots) {
    console.error(`Не влезает: нужно ${chunks.length} заметок, а доступно только ${maxSlots}. Создание остановлено.`);
    return;
  }

  const plan = chunks.map((c, i) => {
    const dayOffset = Math.floor(i / MAX_NOTES_PER_DAY);
    const slot = (i % MAX_NOTES_PER_DAY) + 1;
    const date = addDays(startDate, dayOffset);

    const range = c.first === c.last ? `${c.first}` : `${c.first}-${c.last}`;
    const title = `${TITLE_PREFIX} ${range} [${slot}/${MAX_NOTES_PER_DAY}]`;

    return {
      index: i + 1,
      date,
      dateText: formatDate(date),
      slot,
      title,
      questions: range,
      description: c.text,
      descriptionLength: c.length
    };
  });

  console.table(plan.map(p => ({
    note: p.index,
    date: p.dateText,
    slot: p.slot,
    title: p.title,
    questions: p.questions,
    chars: p.descriptionLength
  })));

  const confirmText = "СОЗДАТЬ_МАЙ";
  const answer = prompt(
    `Будет создано ${plan.length} заметок с ${formatDate(startDate)} по ${formatDate(plan[plan.length - 1].date)}.\n` +
    `Максимум 3 заметки на день. Дальше 31 мая не уйдёт.\n\n` +
    `Чтобы продолжить, введи: ${confirmText}`
  );

  if (answer !== confirmText) {
    console.log("Создание отменено.");
    return;
  }

  const created = [];

  for (const p of plan) {
    try {
      const id = await createNote(p.date, p.title, p.description);

      created.push({
        id,
        date: p.dateText,
        title: p.title,
        questions: p.questions,
        chars: p.descriptionLength
      });

      console.log(`✅ ${p.index}/${plan.length}: ${p.dateText}, slot ${p.slot}, id=${id}, ${p.title}, ${p.descriptionLength} chars`);
    } catch (err) {
      console.error(`❌ Ошибка на заметке ${p.index}/${plan.length}`, err);
      console.log("Уже создано:");
      console.table(created);
      return;
    }

    await new Promise(r => setTimeout(r, DELAY_MS));
  }

  console.log("Готово:");
  console.table(created);
})();
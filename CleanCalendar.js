(async () => {
  const TITLE_PREFIXES = ["QA_NET", "PS1BUNDLE_"];
  const START_DATE = "2026-05-01";
  const END_DATE = "2026-12-31";
  const CALENDAR_ENDPOINT = "/rest/welcome/calendarEvents/ru";
  const DELETE_CONFIRM = "УДАЛИТЬ";

  const SID_OVERRIDE = "";
  const TOKEN_OVERRIDE = "";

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
              if (k.toLowerCase() === name.toLowerCase() &&
                  typeof v === "string") return v;

              if (v && typeof v === "object") stack.push(v);
            }
          }
        } catch {}
      }
    }

    return "";
  }

  function getDate(event) {
    for (const value of [event.startDate, event.start]) {
      if (value == null || value === "") continue;

      if (typeof value === "string") {
        const iso = value.match(/^(\d{4}-\d{2}-\d{2})(?:T| |$)/);
        if (iso) return iso[1];

        const dmy = value.match(/^(\d{2})[-./](\d{2})[-./](\d{4})$/);
        if (dmy) return `${dmy[3]}-${dmy[2]}-${dmy[1]}`;
      }

      // Числовое время календаря — миллисекунды.
      if (typeof value === "number" ||
          (typeof value === "string" && /^\d{13}$/.test(value))) {
        const date = new Date(Number(value));
        if (Number.isNaN(date.getTime())) continue;

        return [
          date.getFullYear(),
          String(date.getMonth() + 1).padStart(2, "0"),
          String(date.getDate()).padStart(2, "0")
        ].join("-");
      }
    }

    return null;
  }

  try {
    const sid = findValue("sid");
    const token = findValue("token");

    if (!sid || !token) {
      console.error(
        "Не нашёл sid/token. Вставь их вручную в SID_OVERRIDE / TOKEN_OVERRIDE."
      );
      return;
    }

    const headers = {
      "Accept": "application/json, text/plain, */*",
      "Content-Type": "application/json",
      "sid": sid,
      "token": token
    };

    async function getEvents() {
      const res = await fetch(CALENDAR_ENDPOINT, {
        method: "GET",
        credentials: "include",
        headers
      });

      if (!res.ok) throw new Error(`Ошибка чтения календаря: HTTP ${res.status}`);

      const events = await res.json();
      if (!Array.isArray(events)) {
        throw new Error("Сервер вернул не массив заметок.");
      }
      return events;
    }

    const events = await getEvents();

    const candidates = events.filter(e =>
      e &&
      e.type === "personal" &&
      e.id != null &&
      TITLE_PREFIXES.some(prefix =>
        String(e.title || "").startsWith(prefix)
      )
    );

    const targets = candidates.filter(e => {
      const date = getDate(e);
      return date && date >= START_DATE && date <= END_DATE;
    });

    const unknownDates = candidates.filter(e => !getDate(e));
    if (unknownDates.length) {
      console.warn("Пропущены заметки с неизвестной датой:");
      console.table(unknownDates.map(e => ({
        id: e.id,
        title: e.title,
        start: e.start,
        startDate: e.startDate
      })));
    }

    if (!targets.length) {
      console.log("Заметок QA_NET / PS1BUNDLE_ за указанный период не найдено.");
      return;
    }

    console.warn(`Найдено заметок для удаления: ${targets.length}`);
    console.table(targets.map(e => ({
      id: e.id,
      title: e.title,
      date: getDate(e),
      descriptionLength: String(e.description || "").length
    })));

    const answer = prompt(
      `Удалить ${targets.length} заметок QA_NET / PS1BUNDLE_ ` +
      `за ${START_DATE} — ${END_DATE} включительно?\n\n` +
      `Для подтверждения введи: ${DELETE_CONFIRM}`
    );

    if (answer !== DELETE_CONFIRM) {
      console.log("Удаление отменено.");
      return;
    }

    const results = [];

    for (const e of targets) {
      try {
        const del = await fetch(
          `/rest/welcome/personalEvents/${encodeURIComponent(e.id)}/ru`,
          {
            method: "DELETE",
            credentials: "include",
            headers
          }
        );

        results.push({
          id: e.id,
          title: e.title,
          ok: del.ok,
          status: del.status
        });

        console.log(
          `${del.ok ? "✅" : "❌"} id=${e.id}, ` +
          `title="${e.title}", status=${del.status}`
        );

        if (del.status === 401 || del.status === 403) {
          console.error("Нет доступа. Удаление остановлено.");
          break;
        }
      } catch (error) {
        results.push({
          id: e.id,
          title: e.title,
          ok: false,
          error: error.message
        });
        console.error("Ошибка соединения. Удаление остановлено.");
        break;
      }

      await new Promise(r => setTimeout(r, 200));
    }

    console.log("Итог запросов удаления:");
    console.table(results);

    const targetIds = new Set(targets.map(e => String(e.id)));
    const remaining = (await getEvents())
      .filter(e => targetIds.has(String(e.id)));

    console.log(
      `Проверка: удалено ${targets.length - remaining.length} ` +
      `из ${targets.length} заметок.`
    );

    if (remaining.length) {
      console.warn("Остались:");
      console.table(remaining.map(e => ({ id: e.id, title: e.title })));
    } else {
      console.log("Готово. Обнови страницу календаря.");
    }
  } catch (error) {
    console.error(error.message);
  }
})();
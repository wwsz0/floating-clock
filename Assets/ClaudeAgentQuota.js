(() => {
    if (location.origin !== "https://claudeagent.com.cn" || !/^\/rentals\/?$/.test(location.pathname)) return null;
    const section = document.querySelector("#rental-mine");
    const mine = section?.querySelector(".rentals-mine");
    if (!mine || mine.querySelector(".rentals-win-skeleton")) return null;

    const windows = [["5H", 18000], ["7D", 604800], ["Fable", 604800]];
    const remaining = (label, track) => {
        const parts = (track.getAttribute("title") || "").split("·").map(part => part.trim());
        for (const part of parts) {
            const match = part.match(/^(?:剩余\s*(\d+(?:\.\d+)?)\s*%|(\d+(?:\.\d+)?)\s*%\s*remaining)$/i);
            if (!match) continue;
            const value = Number(match[1] ?? match[2]);
            return value >= 0 && value <= 100 ? value : null;
        }
        if (label === "Fable") return null;
        const raw = track.getAttribute("aria-valuenow");
        if (!raw || !/^\d+(?:\.\d+)?$/.test(raw)) return null;
        const used = Number(raw);
        return used >= 0 && used <= 100 ? 100 - used : null;
    };
    const reset = row => {
        const title = row.querySelector(".rentals-win-reset")?.getAttribute("title") || "";
        const match = title.match(/(\d{4})\/(\d{1,2})\/(\d{1,2})\s+(\d{1,2}):(\d{2}):(\d{2})\s*$/);
        if (!match) return null;
        const [year, month, day, hour, minute, second] = match.slice(1).map(part => part.padStart(2, "0"));
        const local = `${year}-${month}-${day}T${hour}:${minute}:${second}`;
        const beijingOffset = 8 * 3600 * 1000;
        const timestamp = Date.parse(`${local}+08:00`);
        if (!Number.isFinite(timestamp) || new Date(timestamp + beijingOffset).toISOString().slice(0, 19) !== local) return null;
        return new Date(timestamp).toISOString();
    };

    const cards = Array.from(mine.querySelectorAll(".rentals-lease-blade > .rentals-blade-windows"));
    if (!cards.length && section.querySelector(".rentals-mine-toolbar")) return null;
    const accounts = [];
    for (const [index, card] of cards.entries()) {
        const rows = new Map(Array.from(card.querySelectorAll(".rentals-win-row [role='progressbar'][aria-label]"), track =>
            [track.getAttribute("aria-label"), track]));
        if (!rows.has("5H") || !rows.has("7D")) return null;
        const quota = windows.map(([label, duration]) => {
            const track = rows.get(label);
            return { label, remaining_percent: track ? remaining(label, track) : null, reset_at: track ? reset(track.closest(".rentals-win-row")) : null, window_seconds: duration };
        });
        const stale = !!card.closest("article")?.querySelector(".rentals-native.rentals-stale");
        accounts.push({ label: cards.length === 1 ? "独享账号" : `独享账号 ${index + 1}`, status: stale ? "stale" : "ok", windows: quota });
    }
    if (accounts.length && !accounts.some(account => account.windows.some(window => window.remaining_percent !== null))) return null;
    return JSON.stringify({ updated_at: new Date().toISOString(), accounts });
})();

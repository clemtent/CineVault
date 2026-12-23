(function () {
  "use strict";

  const base = "/api/video-rooms";
  let room = null;
  let receivedAt = 0;
  let checking = false;
  let following = false;
  let applying = false;
  let connected = true;
  let outgoing = null;
  let sending = false;
  let checkTimer = 0;
  let account = null;
  let generation = 0;
  let dialog = null;
  let panelKey = "";
  let inviteCode = "";
  let planning = false;
  let planTimer = 0;
  let pickedPlan = null;

  const $ = id => document.getElementById(id);
  function escape(value) {
    return String(value ?? "").replace(/[&<>"']/g, char => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
    })[char]);
  }

  async function request(path, method = "GET", body) {
    const controller = new AbortController();
    const limit = setTimeout(() => controller.abort(), 6500);
    const started = performance.now();
    try {
      const response = await fetch(API.BASE + base + path, {
        method, headers: API._headers(), signal: controller.signal,
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      const result = await response.json().catch(() => ({}));
      if (!response.ok) {
        const error = new Error(result.error || tr("Le salon n’est pas accessible pour le moment."));
        error.status = response.status;
        throw error;
      }
      return { ...result, room: result.room || null, received: performance.now() - Math.min((performance.now() - started) / 2, 400) };
    } finally { clearTimeout(limit); }
  }

  function roomTitle(media) {
    if (media.kind !== "episode") return media.title || tr("Film");
    const season = String(media.season).padStart(2, "0");
    const episode = String(media.episode).padStart(2, "0");
    return [media.series_title, `S${season}E${episode}`, media.title].filter(Boolean).join(" — ");
  }

  function sync(force = false) {
    if (!room || !following || applying) return;
    const current = Player.roomPlayback();
    if (room.host && current?.file_path === room.media.file_path && !force) return;
    const target = room.position + (room.playing ? Math.max(0, performance.now() - receivedAt) * room.rate / 1000 : 0);
    applying = true;
    try {
      if (current?.file_path !== room.media.file_path) {
        const media = room.media;
        const context = media.kind === "episode" ? {
          showKey: media.show_key, seriesName: media.series_title,
          episodes: [{ file_path: media.file_path, season_number: media.season, episode_number: media.episode, title: media.title }],
          currentIndex: 0, detailsPending: API.seriesDetail(media.show_key).catch(() => null),
        } : null;
        Player.open(media.file_path, roomTitle(media), target, context);
      }
      Player.applyRoomPlayback({ ...room, target });
    } finally { applying = false; }
  }

  function accept(result, force = false) {
    if (room?.code === result.room?.code && room && result.room.version < room.version) return;
    const previous = room;
    const progressed = result.room && previous?.version !== result.room.version;
    room = result.room;
    receivedAt = result.received;
    connected = true;
    if (!room) {
      if (previous) toast(tr("Le salon vidéo est terminé."));
      following = false;
      outgoing = null;
    }
    if (!sending && !outgoing) sync(force || progressed);
    refresh();
  }

  function schedule(delay = 1300) {
    clearTimeout(checkTimer);
    if (account && (room || following || !connected)) checkTimer = setTimeout(check, delay);
  }

  async function check(force = false) {
    if (!account || checking) return;
    const epoch = generation;
    checking = true;
    try {
      const result = await request("/current");
      if (epoch === generation && !sending && !outgoing) {
        if (!room && result.room && !dialog && !inviteCode) following = true;
        accept(result, force);
      }
    } catch (error) {
      if (epoch !== generation) return;
      if (error.status === 401 || error.status === 403) {
        await request("/current", "DELETE").catch(() => {});
        if (room) toast(error.message, "error");
        accept({ room: null, received: performance.now() });
      } else {
        connected = false;
        refresh();
      }
    } finally {
      if (epoch === generation) {
        checking = false;
        schedule(connected ? 1300 : 3000);
      }
    }
  }

  async function send() {
    if (sending || !outgoing || !room?.host) return;
    const epoch = generation;
    const sentRoom = room.code;
    const change = outgoing;
    outgoing = null;
    sending = true;
    try {
      const result = await request("/current/control", "POST", { ...change, version: room.version });
      if (epoch === generation && room?.code === sentRoom) accept(result);
    } catch (error) {
      if (epoch === generation && room?.code === sentRoom) {
        if (!error.status) { connected = false; refresh(); }
        else if (error.status !== 409) toast(error.message, "error");
        await request("/current").then(result => {
          if (epoch === generation && room?.code === sentRoom) accept(result);
        }).catch(() => {});
      }
    } finally {
      if (epoch === generation) {
        sending = false;
        if (outgoing && room?.code === sentRoom) void send();
        else schedule();
      }
    }
  }

  function publish(playback, changes = {}) {
    if (applying || !room?.host || !playback) return;
    const state = { ...playback, ...changes };
    outgoing = { kind: state.kind, key: state.file_path, position: state.position,
      playing: state.playing, rate: state.rate };
    void send();
  }

  function panelError(message) {
    if (dialog) dialog.querySelector('[role="status"]').textContent = message;
  }

  async function copyInvite(field, value, label) {
    const input = field.querySelector("input");
    field.querySelector("span").textContent = label;
    field.hidden = false;
    input.value = value;
    if (await CvInvitations.copy(input, value)) {
      panelError(tr("{label} copié.", { label }));
    } else {
      panelError(tr("Copie le texte sélectionné."));
    }
  }

  function clearInvite() {
    CvInvitations.clear("room", inviteCode);
    inviteCode = "";
  }

  function action(button, handler) {
    if (!button) return;
    button.onclick = async () => {
      const current = dialog;
      button.disabled = true;
      panelError("");
      try { await handler(); }
      catch (error) { if (current === dialog) panelError(error.message); }
      finally { button.disabled = false; }
    };
  }

  function plannerBody() {
    return dialog?.querySelector("[data-body]");
  }

  function leavePlanner() {
    clearInterval(planTimer);
    planning = false;
    pickedPlan = null;
    panelKey = "";
    refresh();
  }

  const eventDate = stamp => stamp
    ? new Intl.DateTimeFormat(window.cvI18n && cvI18n.isEn ? "en-US" : undefined, {dateStyle: "long", timeStyle: "short"}).format(stamp * 1000)
    : tr("Date à convenir");
  const filmName = film => film.title + (film.year ? " (" + film.year + ")" : "");

  async function openPlanner() {
    const body = plannerBody();
    if (!body) return;
    clearInterval(planTimer);
    planning = true;
    pickedPlan = null;
    panelError("");
    body.innerHTML = `
      <div class="cv-video-social__actions"><button type="button" class="cv-btn cv-btn--ghost" data-plan-back>${tr("Retour au salon")}</button></div>
      <form class="cv-video-social__form" data-plan-create>
        <label>${tr("Date et heure (heure locale, facultatif)")}<input type="datetime-local" name="date"></label>
        <label>${tr("Choisis jusqu’à trois films")}<input type="search" name="title" maxlength="120" autocomplete="off" placeholder="${tr("Titre du film")}"></label>
        <ul class="cv-video-social__options" data-matches aria-label="${tr("Films trouvés")}"></ul>
        <ul class="cv-video-social__options" data-selected aria-label="${tr("Films retenus")}"></ul>
        <button type="submit" class="cv-btn cv-btn--primary" disabled>${tr("Créer l’invitation")}</button>
      </form>
      <section data-my-plans hidden><h3>${tr("Mes soirées")}</h3><div class="cv-video-social__rows"></div></section>`;
    const form = body.querySelector("[data-plan-create]");
    const selected = new Map();
    const submit = form.querySelector('[type="submit"]');
    const matches = form.querySelector("[data-matches]");
    const chosen = form.querySelector("[data-selected]");
    const search = form.elements.title;
    const current = () => form.isConnected && planning && pickedPlan === null;
    const renderSelected = () => {
      chosen.innerHTML = [...selected.values()].map(film => `<li><span data-no-tr>${escape(filmName(film))}</span>
        <button type="button" class="cv-btn cv-btn--ghost" data-remove="${escape(film.key)}" aria-label="${tr("Retirer {title}", { title: escape(filmName(film)) })}">${tr("Retirer")}</button></li>`).join("");
      submit.disabled = !selected.size;
    };
    body.querySelector("[data-plan-back]").onclick = leavePlanner;
    let timer = 0;
    search.oninput = () => {
      clearTimeout(timer);
      const query = search.value.trim();
      matches.replaceChildren();
      if (!query) return;
      timer = setTimeout(async () => {
        try {
          const {items} = await request("/films?" + new URLSearchParams({q: query}));
          if (!current() || search.value.trim() !== query) return;
          for (const film of items) {
            const li = document.createElement("li");
            const button = document.createElement("button");
            button.type = "button";
            button.className = "cv-video-social__row";
            button.setAttribute("data-no-tr", "");
            button.textContent = filmName(film);
            button.onclick = () => {
              if (selected.size >= 3 && !selected.has(film.key)) { panelError(tr("Trois films au maximum.")); return; }
              selected.set(film.key, film);
              search.value = "";
              matches.replaceChildren();
              panelError("");
              renderSelected();
              search.focus({preventScroll: true});
            };
            li.append(button);
            matches.append(li);
          }
        } catch (error) { if (current()) panelError(error.message); }
      }, 180);
    };
    chosen.onclick = event => {
      const key = event.target.closest("[data-remove]")?.dataset.remove;
      if (key) { selected.delete(key); renderSelected(); search.focus({preventScroll: true}); }
    };
    form.onsubmit = async event => {
      event.preventDefault();
      if (!selected.size) return;
      submit.disabled = true;
      try {
        const date = form.elements.date.value;
        const {plan} = await request("/plans", "POST", {
          films: [...selected.keys()], starts_at: date ? Math.floor(new Date(date).getTime() / 1000) : 0,
        });
        if (current()) showPlan(plan);
      } catch (error) { if (current()) { panelError(error.message); submit.disabled = false; } }
    };
    try {
      const {plans} = await request("/plans");
      if (!current() || !plans.length) return;
      const section = body.querySelector("[data-my-plans]");
      section.hidden = false;
      section.querySelector("div").innerHTML = plans.map(plan => `<button type="button" class="cv-video-social__row" data-open-plan="${escape(plan.code)}"><strong>${escape(eventDate(plan.starts_at))}</strong><small>${escape(plan.code)}${plan.host ? " · " + tr("Organisée par toi") : ""}</small></button>`).join("");
      section.querySelectorAll("[data-open-plan]").forEach(button => action(button, async () => {
        await loadPlan(button.dataset.openPlan);
      }));
    } catch (error) { if (current()) panelError(error.message); }
  }

  function showPlan(plan) {
    if (!dialog) return;
    clearInterval(planTimer);
    planning = true;
    pickedPlan = plan;
    const body = plannerBody();
    const winner = plan.films.find(film => film.key === plan.winner);
    const replies = [["yes", tr("Je viens")], ["maybe", tr("Peut-être")], ["no", tr("Je ne viens pas")]];
    body.innerHTML = `
      <div class="cv-video-social__actions"><button type="button" class="cv-btn cv-btn--ghost" data-plan-back>${tr("Retour aux salons")}</button></div>
      <p><strong>${escape(eventDate(plan.starts_at))}</strong></p>
      ${winner ? `<p>${tr("Film retenu · {title}", { title: escape(filmName(winner)) })}</p>` : ""}
      ${plan.ended ? `<p>${tr("Cette soirée est terminée.")}</p>` : `
        <div class="cv-video-social__actions"><span class="cv-video-social__code">${escape(plan.code)}</span>
          <button type="button" class="cv-btn cv-btn--secondary" data-plan-share>${plan.invite_url ? tr("Copier l’invitation") : tr("Copier le code")}</button></div>
        <label data-plan-link hidden><span>${tr("Lien d’invitation")}</span><input readonly></label>`}
      <section class="cv-video-social__plan-section"><h3>${plan.films.length > 1 ? tr("Choix des films") : tr("Film")}</h3>
        <ul class="cv-video-social__options">${plan.films.map((film, index) => `<li>
          <span><strong data-no-tr>${escape(filmName(film))}</strong>${plan.films.length > 1 ? " · " + tr(film.votes === 1 ? "{n} vote" : "{n} votes", { n: film.votes }) : ""}</span>
          ${!plan.vote_closed && !plan.ended && plan.films.length > 1 ? `<button type="button" class="cv-btn cv-btn--secondary" data-vote="${index}" aria-label="${plan.vote === film.key ? tr("Retirer mon vote pour {title}", { title: escape(filmName(film)) }) : tr("Voter pour {title}", { title: escape(filmName(film)) })}" aria-pressed="${plan.vote === film.key}">${plan.vote === film.key ? tr("Retirer mon vote") : tr("Voter")}</button>` : ""}</li>`).join("")}</ul>
        ${!plan.vote_closed && plan.host && plan.films.length > 1 ? `<p>${tr("En cas d’égalité, le premier film proposé parmi les ex æquo est retenu.")}</p>` : ""}</section>
      <section class="cv-video-social__plan-section"><h3>${tr("Réponses des invités")}</h3><div class="cv-video-social__actions">
        ${replies.map(([key, label]) => plan.ended
          ? `<span>${label} (${plan.counts[key] || 0})</span>`
          : `<button type="button" class="cv-btn cv-btn--secondary" data-rsvp="${key}" aria-pressed="${plan.rsvp === key}">${label} (${plan.counts[key] || 0})</button>`).join("")}
        </div></section>
      ${!plan.ended && (plan.host || plan.active) ? `<button type="button" class="cv-btn cv-btn--primary" data-plan-start>${plan.active ? tr("Rejoindre la lecture") : tr("Lancer la soirée")}</button>` : ""}`;
    body.querySelector("[data-plan-back]").onclick = () => { clearInvite(); leavePlanner(); };
    const code = encodeURIComponent(plan.code);
    const isCurrent = () => pickedPlan?.code === plan.code && dialog?.isConnected;
    const respond = async changes => {
      const result = await request("/plans/" + code + "/respond", "POST", changes);
      if (isCurrent()) showPlan(result.plan);
    };
    body.querySelectorAll("[data-vote]").forEach(button => action(button, () => {
      const key = plan.films[Number(button.dataset.vote)].key;
      return respond({vote: key === plan.vote ? null : key});
    }));
    body.querySelectorAll("[data-rsvp]").forEach(button => action(button, () =>
      respond({rsvp: button.dataset.rsvp === plan.rsvp ? null : button.dataset.rsvp})));
    action(body.querySelector("[data-plan-share]"), () => copyInvite(body.querySelector("[data-plan-link]"),
      plan.invite_url || plan.code, plan.invite_url ? tr("Lien d’invitation") : tr("Code du salon")));
    action(body.querySelector("[data-plan-start]"), async () => {
      const result = plan.host && !plan.active
        ? await request("/plans/" + code + "/start", "POST", {})
        : await request("/join", "POST", {code: plan.code});
      if (!isCurrent()) return;
      clearInvite();
      following = true;
      dialog.close();
      accept(result, true);
      schedule();
    });
    if (!plan.ended) planTimer = setInterval(async () => {
      try {
        const result = await request("/plans/" + code);
        if (isCurrent() && pickedPlan === plan && JSON.stringify(result.plan) !== JSON.stringify(plan)) showPlan(result.plan);
      } catch (_) {}
    }, 8000);
  }

  async function loadPlan(code, invite = false) {
    const origin = dialog;
    try {
      const {plan} = await request("/plans/" + encodeURIComponent(code));
      if (origin === dialog && (!invite || inviteCode === code)) showPlan(plan);
      return true;
    } catch (error) {
      if (error.status === 404) return false;
      throw error;
    }
  }

  function refresh() {
    const toolbar = $("player-room-btn");
    if (toolbar) {
      toolbar.hidden = !account || (!Player.roomPlayback() && !room);
      toolbar.classList.toggle("is-on", !!room);
    }
    const header = $("cv-video-rooms");
    if (header) {
      header.classList.toggle("is-on", !!room);
      header.setAttribute("aria-label", room ? tr("Ton salon vidéo") : tr("Salons vidéo"));
    }
    if (!dialog || planning) return;
    const playback = Player.roomPlayback();
    const body = dialog.querySelector("[data-body]");
    const key = JSON.stringify([inviteCode, room?.code, room?.invite_url, room?.host, room?.media.file_path, room?.members, following, connected, playback?.file_path]);
    if (panelKey === key) return;
    panelKey = key;
    if (!room || inviteCode) {
      const introduction = inviteCode
        ? (room?.host && room.code !== inviteCode ? tr("Rejoindre ce salon terminera celui que tu animes.") : tr("Tu as reçu une invitation à regarder ensemble."))
        : (playback ? tr("Invite ta famille à regarder le titre en cours. La lecture, la pause et les déplacements suivent l’hôte.") : tr("Lance un film ou un épisode pour créer un salon."));
      body.innerHTML = `<p>${introduction}</p>${playback && !inviteCode ? `<button type="button" class="cv-btn cv-btn--primary" data-create>${tr("Créer un salon avec ce titre")}</button>` : ""}
        ${!inviteCode ? `<button type="button" class="cv-btn cv-btn--secondary" data-plan>${tr("Préparer une soirée")}</button>` : ""}
        <form class="cv-video-social__form"><label>${tr("Lien d’invitation ou code")}<input name="code" maxlength="2048" required value="${escape(inviteCode)}" autocomplete="off" spellcheck="false"></label>
        <button type="submit" class="cv-btn cv-btn--secondary">${tr("Rejoindre")}</button></form>`;
      action(body.querySelector("[data-create]"), async () => {
        const current = Player.roomPlayback();
        if (!current) throw new Error(tr("Lance d’abord un film ou un épisode."));
        const epoch = generation;
        const result = await request("", "POST", { ...current, key: current.file_path });
        if (epoch !== generation) return;
        following = true;
        accept(result);
        schedule();
      });
      action(body.querySelector("[data-plan]"), openPlanner);
      const form = body.querySelector("form");
      form.onsubmit = async event => {
        event.preventDefault();
        const epoch = generation;
        const submit = form.querySelector("button");
        submit.disabled = true;
        try {
          const code = CvInvitations.from("room", form.elements.code.value);
          if (!code) throw new Error(tr("Entre un lien d’invitation ou un code de salon valide."));
          if (await loadPlan(code)) return;
          const result = await request("/join", "POST", { code });
          if (epoch !== generation) return;
          clearInvite();
          dialog?.close();
          following = true;
          accept(result, true);
          schedule();
        } catch (error) { if (epoch === generation) panelError(error.message); }
        finally { submit.disabled = false; }
      };
      return;
    }
    body.innerHTML = `<p><strong data-no-tr>${escape(roomTitle(room.media))}</strong></p>
      <p>${connected ? (room.host ? tr("Tu contrôles la lecture du salon.") : tr("La lecture suit l’hôte. Le son et les sous-titres restent personnels.")) : tr("Connexion interrompue. Reconnexion en cours…")}</p>
      <div class="cv-video-social__actions"><span class="cv-video-social__code" aria-label="${tr("Code du salon")}">${escape(room.code)}</span>
        <button type="button" class="cv-btn cv-btn--primary" data-copy>${room.invite_url ? tr("Copier le lien") : tr("Copier le code")}</button>
        ${room.invite_url ? `<button type="button" class="cv-btn cv-btn--ghost" data-copy-code>${tr("Copier le code")}</button>` : ""}</div>
      <label data-link hidden><span>${tr("Lien d’invitation")}</span><input readonly></label>
      <ul class="cv-video-social__members" aria-label="${tr("Participants au salon")}">${room.members.map(member => `<li data-no-tr>${escape(member.name)}${member.host ? " · " + tr("Hôte") : ""}${member.you ? " · " + tr("Toi") : ""}${member.online ? "" : " · " + tr("Déconnecté")}</li>`).join("")}</ul>
      <div class="cv-video-social__actions"><button type="button" class="cv-btn cv-btn--primary" data-sit>${following && playback ? tr("Retour à la lecture") : tr("Ouvrir le lecteur")}</button>
      ${room.host && playback && playback.file_path !== room.media.file_path ? `<button type="button" class="cv-btn cv-btn--secondary" data-switch>${tr("Partager le titre en cours")}</button>` : ""}
      <button type="button" class="cv-btn cv-btn--secondary" data-plan>${tr("Préparer une soirée")}</button>
      <button type="button" class="cv-btn cv-btn--ghost" data-leave>${room.host ? tr("Terminer le salon") : tr("Quitter le salon")}</button></div>`;
    const inviteField = body.querySelector("[data-link]");
    action(body.querySelector("[data-copy]"), () => copyInvite(inviteField, room.invite_url || room.code, room.invite_url ? tr("Lien d’invitation") : tr("Code du salon")));
    action(body.querySelector("[data-copy-code]"), () => copyInvite(inviteField, room.code, tr("Code du salon")));
    action(body.querySelector("[data-plan]"), openPlanner);
    action(body.querySelector("[data-sit]"), async () => {
      dialog?.close();
      following = true;
      sync(true);
      Player.expand();
      if (room?.playing) Player.resumeRoomPlayback();
    });
    action(body.querySelector("[data-switch]"), async () => {
      following = true;
      publish(Player.roomPlayback());
      dialog?.close();
    });
    action(body.querySelector("[data-leave]"), async () => {
      const epoch = generation;
      await request("/current", "DELETE");
      if (epoch !== generation) return;
      room = null;
      following = false;
      outgoing = null;
      clearTimeout(checkTimer);
      dialog?.close();
      refresh();
    });
  }

  function openPanel(opener = document.activeElement) {
    if (!Auth.user) { toast(tr("Connecte-toi pour rejoindre un salon vidéo.")); return; }
    if (dialog?.open) { refresh(); return; }
    const element = document.createElement("dialog");
    element.className = "cv-video-social";
    element.setAttribute("aria-labelledby", "cv-video-room-title");
    element.innerHTML = `<header class="cv-video-social__header"><h2 id="cv-video-room-title">${tr("Salon vidéo")}</h2>
      <button type="button" class="cv-btn cv-btn--ghost" data-close aria-label="${tr("Fermer")}">✕</button></header>
      <div class="cv-video-social__body" data-body></div><p class="cv-video-social__status" role="status"></p>`;
    document.body.append(element);
    dialog = element;
    panelKey = "";
    element.querySelector("[data-close]").onclick = () => element.close();
    element.addEventListener("close", () => {
      element.remove();
      if (dialog === element) {
        dialog = null;
        leavePlanner();
        if (account) clearInvite();
        opener?.focus();
      }
    }, { once: true });
    refresh();
    element.showModal();
  }

  function accountChanged() {
    const next = Auth.user?.id ?? null;
    if (next === account) return;
    generation++;
    clearTimeout(checkTimer);
    account = next;
    room = null;
    checking = false;
    connected = true;
    sending = false;
    outgoing = null;
    following = false;
    inviteCode = "";
    dialog?.close();
    refresh();
    if (account) {
      checkInvite();
      void check();
    }
  }

  function checkInvite() {
    const code = CvInvitations.current("room");
    if (!code || !account) return;
    inviteCode = code;
    leavePlanner();
    openPanel();
    void loadPlan(code, true).catch(error => panelError(error.message));
  }

  function blockPlayback({ allowResume = false } = {}) {
    if (!room || room.host || !following || applying) return false;
    if (allowResume && room.playing && !Player.roomPlayback()?.playing) return false;
    return true;
  }

  $("cv-video-rooms")?.addEventListener("click", event => {
    const button = event.currentTarget;
    openPanel(button.closest("#uqp-shortcuts") ? $("user-avatar-btn") : button);
  });
  document.querySelectorAll("[data-video-rooms]").forEach(button => button.addEventListener("click", () => openPanel(button)));
  $("player-room-btn")?.addEventListener("click", event => { event.stopPropagation(); openPanel(event.currentTarget); });
  document.addEventListener("cv:auth-changed", accountChanged);
  document.addEventListener("DOMContentLoaded", accountChanged);
  window.addEventListener("popstate", checkInvite);
  window.addEventListener("cv:invitation-open", event => {
    if (event.detail?.kind === "room") checkInvite();
    else if (inviteCode) {
      clearInvite();
      refresh();
    }
    if (event.detail?.kind === "film") dialog?.close();
  });
  document.addEventListener("visibilitychange", () => { if (!document.hidden && room) void check(true); });
  window.addEventListener("online", () => { if (room || !connected) void check(true); });

  window.CvVideoRooms = {
    blockPlayback,
    blocksOpen: path => blockPlayback() && room.media.file_path !== path,
    following: () => following && !!room,
    hasMedia: path => room?.media.file_path === path,
    autoplay: (path, fallback) => following && room?.media.file_path === path ? room.playing : fallback,
    opened: playback => {
      if (room?.host && following && playback && playback.file_path !== room.media.file_path) publish(playback);
      refresh();
    },
    changed: publish,
    closed: playback => {
      if (following && room?.host && playback?.file_path === room.media.file_path) publish(playback, { playing: false });
      following = false;
      refresh();
    },
  };
}());

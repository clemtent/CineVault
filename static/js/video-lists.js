(function () {
  "use strict";

  const base = "/api/video-lists";
  let active = null;
  let redraw = 0;

  function esc(value) {
    return String(value ?? "").replace(/[&<>"']/g, char => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
    })[char]);
  }

  async function request(path, method = "GET", body) {
    const response = await fetch(API.BASE + base + path, {
      method, headers: API._headers(), body: body === undefined ? undefined : JSON.stringify(body),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(result.error || tr("Les listes ne sont pas disponibles pour le moment."));
    return result;
  }

  function show(title, opener) {
    if (!active) {
      const dialog = document.createElement("dialog");
      dialog.className = "cv-video-social";
      dialog.setAttribute("aria-labelledby", "cv-video-lists-title");
      dialog.innerHTML = `<header class="cv-video-social__header"><h2 id="cv-video-lists-title" data-no-tr></h2>
        <button type="button" class="cv-btn cv-btn--ghost" data-close aria-label="${tr("Fermer")}">✕</button></header>
        <div class="cv-video-social__body" data-body></div><p class="cv-video-social__status" role="status" hidden></p>`;
      document.body.append(dialog);
      active = dialog;
      dialog.querySelector("[data-close]").addEventListener("click", () => dialog.close());
      dialog.addEventListener("close", () => {
        redraw++;
        dialog.remove();
        active = null;
        opener?.focus();
      }, { once: true });
      dialog.showModal();
    }
    active.querySelector("h2").textContent = title;
    const output = active.querySelector("[data-body]");
    output.replaceChildren();
    status("");
    return output;
  }

  function status(message) {
    const element = active?.querySelector('[role="status"]');
    if (element) {
      element.textContent = message;
      element.hidden = !message;
    }
  }

  function task(button, callback) {
    button.addEventListener("click", async () => {
      const dialog = active;
      button.disabled = true;
      status("");
      try { await callback(); }
      catch (error) { if (active === dialog) status(error.message); }
      finally { button.disabled = false; }
    });
  }

  function option(value, name, selected) {
    return `<option value="${esc(value)}"${value === selected ? " selected" : ""}>${esc(name)}</option>`;
  }

  function showInvite(field, value, label) {
    const input = field.querySelector("input");
    field.querySelector("span").textContent = label;
    field.hidden = false;
    input.value = value;
    return input;
  }

  async function copyInvite(field, value, label) {
    if (await CvInvitations.copy(showInvite(field, value, label), value)) {
      status(tr("{label} copié.", { label }));
    } else {
      status(tr("Copie le texte sélectionné."));
    }
  }

  async function overview(opener = document.activeElement) {
    const body = show(tr("Mes listes cinéma"), opener);
    const revision = ++redraw;
    body.innerHTML = `<div class="cv-video-social__actions">
      <button type="button" class="cv-btn cv-btn--primary" data-new>${tr("Nouvelle liste")}</button>
      <button type="button" class="cv-btn cv-btn--secondary" data-smart>${tr("Enregistrer des filtres")}</button>
      <button type="button" class="cv-btn cv-btn--ghost" data-join>${tr("Ouvrir une invitation")}</button></div>
      <div class="cv-video-social__rows" data-lists>${tr("Chargement…")}</div>`;
    body.querySelector("[data-new]").onclick = () => editor();
    body.querySelector("[data-smart]").onclick = () => editor(null, {});
    body.querySelector("[data-join]").onclick = () => joinForm();
    const rows = body.querySelector("[data-lists]");
    try {
      const result = await request("");
      if (revision !== redraw) return;
      rows.innerHTML = result.lists.map(list => `<button type="button" class="cv-video-social__row" data-id="${list.id}">
        <strong data-no-tr>${esc(list.name)}</strong><small>${[list.rules ? tr("Filtres enregistrés") : tr("Sélection manuelle"), ...(!list.owner ? [tr("Partagée avec toi")] : list.shared ? [tr("Partagée")] : [])].join(" · ")}</small></button>`).join("") || tr("Tu n’as aucune liste cinéma pour le moment.");
      rows.querySelectorAll("[data-id]").forEach(button => task(button, () => detail(Number(button.dataset.id))));
    } catch (error) {
      if (revision === redraw) {
        rows.textContent = tr("Chargement impossible.");
        status(error.message);
      }
    }
  }

  function editor(list = null, rules = list?.rules, onSave, opener) {
    const body = show(list ? tr("Modifier la liste") : rules ? tr("Enregistrer des filtres") : tr("Nouvelle liste cinéma"), opener);
    ++redraw;
    body.innerHTML = `<form class="cv-video-social__form">
      <label>${tr("Nom")}<input name="name" maxlength="80" required value="${esc(list?.name)}"></label>
      ${rules ? `<div class="cv-video-social__fields">
        <label>${tr("Contenu")}<select name="kind">${[["all", tr("Films et séries")], ["movie", tr("Films")], ["show", tr("Séries")]].map(([v, n]) => option(v, n, rules.kind || "all")).join("")}</select></label>
        <label>${tr("Genre")}<input name="genre" maxlength="100" value="${esc(rules.genre)}" placeholder="${tr("Ex. Comédie")}"></label>
        <label>${tr("Mot dans le titre")}<input name="search" maxlength="100" value="${esc(rules.search)}"></label>
        <label>${tr("Source")}<input name="source" maxlength="100" value="${esc(rules.source)}"></label>
        <label>${tr("Qualité des films")}<select name="quality">${[["", tr("Toutes")], ...["4K", "1440p", "1080p", "720p", "480p"].map(x => [x, x])].map(([v, n]) => option(v, n, rules.quality || "")).join("")}</select></label>
        <label>${tr("Depuis l’année")}<input name="year_from" type="number" min="0" max="2200" value="${esc(rules.year_from || "")}"></label>
        <label>${tr("Jusqu’à l’année")}<input name="year_to" type="number" min="0" max="2200" value="${esc(rules.year_to || "")}"></label>
        <label>${tr("Note minimale sur 10")}<input name="min_rating" type="number" min="0" max="10" step="0.1" value="${esc(rules.min_rating || "")}"></label>
        <label>${tr("Mon visionnage")}<select name="watched">${[["", tr("Tout")], ["seen", tr("Déjà vus")], ["unseen", tr("Jamais vus")], ["inprogress", tr("Films en cours")]].map(([v, n]) => option(v, n, rules.watched || "")).join("")}</select></label>
        <label>${tr("Tri")}<select name="sort">${[["recent", tr("Ajouts récents")], ["title", tr("Titre A–Z")], ["year", tr("Année de sortie")], ["rating", tr("Les mieux notés")], ["random", tr("Aléatoire chaque jour")]].map(([v, n]) => option(v, n, rules.sort || "recent")).join("")}</select></label>
      </div>` : ""}
      <div class="cv-video-social__actions"><button type="button" class="cv-btn cv-btn--ghost" data-back>${tr("Retour")}</button>
        <button type="submit" class="cv-btn cv-btn--primary">${tr("Enregistrer")}</button></div></form>`;
    body.querySelector("[data-back]").onclick = () => list ? detail(list.id) : overview();
    const form = body.querySelector("form");
    form.onsubmit = async event => {
      event.preventDefault();
      const revision = redraw;
      const button = form.querySelector("[type=submit]");
      button.disabled = true;
      status("");
      try {
        const fields = Object.fromEntries(new FormData(form));
        const { name, ...filters } = fields;
        for (const key of ["year_from", "year_to", "min_rating"]) filters[key] = Number(filters[key] || 0);
        const result = await request(list ? `/${list.id}` : "", list ? "PATCH" : "POST", { name, rules: rules ? filters : null });
        if (revision === redraw) await (onSave ? onSave(result.list) : detail(result.list.id));
      } catch (error) { if (revision === redraw) status(error.message); }
      finally { button.disabled = false; }
    };
    form.elements.name.focus();
  }

  async function detail(id, revealInvitation = false) {
    const body = show(tr("Liste cinéma"));
    const revision = ++redraw;
    body.textContent = tr("Chargement…");
    try {
      const result = await request(`/${id}`);
      if (revision !== redraw) return;
      const list = result.list;
      active.querySelector("h2").textContent = list.name;
      body.innerHTML = `<div class="cv-video-social__actions">
        <button class="cv-btn cv-btn--ghost" type="button" data-back>${tr("Mes listes")}</button>
        ${list.owner ? `<button class="cv-btn cv-btn--secondary" type="button" data-edit>${tr("Modifier")}</button>
          <button class="cv-btn cv-btn--primary" type="button" data-share>${list.shared ? (list.invite_url ? tr("Copier le lien") : tr("Copier le code")) : tr("Partager")}</button>
          ${list.shared && list.invite_url ? `<button class="cv-btn cv-btn--ghost" type="button" data-copy-code>${tr("Copier le code")}</button>` : ""}
          ${list.shared ? `<button class="cv-btn cv-btn--ghost" type="button" data-stop>${tr("Arrêter le partage")}</button>` : ""}` : ""}
        <button class="cv-btn cv-btn--ghost" type="button" data-delete>${list.owner ? tr("Supprimer") : tr("Retirer de mes listes")}</button></div>
        <p data-summary>${[tr(result.total === 1 ? "{n} titre" : "{n} titres", { n: result.total }), ...(list.rules ? [tr("Filtres mis à jour d’après le catalogue")] : []), ...(list.rules?.watched ? [tr("Selon ton historique")] : []), ...(!list.owner ? [tr("En lecture seule")] : [])].join(" · ")}</p>
         <label data-invite hidden><span>${tr("Lien d’invitation")}</span><input readonly></label>
        <div class="cv-video-social__rows" data-results></div><button class="cv-btn cv-btn--secondary" type="button" data-more hidden>${tr("Afficher la suite")}</button>`;
      body.querySelector("[data-back]").onclick = () => overview();
      const edit = body.querySelector("[data-edit]");
      if (edit) edit.onclick = () => editor(list);
      const share = body.querySelector("[data-share]");
      const inviteField = body.querySelector("[data-invite]");
      if (revealInvitation && list.code) {
        showInvite(inviteField, list.invite_url || list.code,
          list.invite_url ? tr("Lien d’invitation") : tr("Code d’invitation"));
        share?.focus();
      }
      if (share) task(share, async () => {
        if (!list.code) {
          await request(`/${id}/share`, "POST", { enabled: true });
          if (revision === redraw) await detail(id, true);
          return;
        }
        await copyInvite(inviteField, list.invite_url || list.code, list.invite_url ? tr("Lien d’invitation") : tr("Code d’invitation"));
      });
      const copyCode = body.querySelector("[data-copy-code]");
      if (copyCode) task(copyCode, () => copyInvite(inviteField, list.code, tr("Code d’invitation")));
      const stop = body.querySelector("[data-stop]");
      if (stop) task(stop, async () => {
        if (!window.confirm(tr("Retirer l’accès à toutes les personnes invitées ?"))) return;
        await request(`/${id}/share`, "POST", { enabled: false });
        await detail(id);
      });
      task(body.querySelector("[data-delete]"), async () => {
        if (list.owner && !window.confirm(tr("Supprimer cette liste cinéma ?"))) return;
        await request(`/${id}`, "DELETE");
        await overview();
      });
      const rows = body.querySelector("[data-results]");
      const more = body.querySelector("[data-more]");
      let next = result.next_offset;
      function append(items) {
        for (const item of items) {
          const row = document.createElement("div");
          row.className = "cv-video-social__item";
          row.innerHTML = `<button class="cv-video-social__row" type="button"><strong data-no-tr>${esc(item.title || tr("Sans titre"))}</strong>
            <small>${item.kind === "movie" ? tr("Film") : tr("Série")}${item.year ? " · " + item.year : ""}</small></button>
            ${list.owner && !list.rules ? `<button class="cv-btn cv-btn--ghost" type="button" data-remove aria-label="${tr("Retirer {title}", { title: esc(item.title) })}">${tr("Retirer")}</button>` : ""}`;
          row.firstElementChild.onclick = () => {
            active?.close();
            if (item.kind === "movie") openMovieDetail(item.file_path);
            else openSeriesDetail(item.show_key);
          };
          const remove = row.querySelector("[data-remove]");
          if (remove) task(remove, async () => {
            await request(`/${id}/items`, "POST", { action: "remove", kind: item.kind, key: item.key });
            await detail(id);
          });
          rows.append(row);
        }
      }
      append(result.items);
      if (!result.items.length) rows.textContent = list.rules ? tr("Aucun titre ne correspond à ces filtres.") : tr("Ajoute un titre depuis sa fiche ou son menu.");
      more.hidden = next == null;
      task(more, async () => {
        const page = await request(`/${id}?offset=${next}`);
        if (revision !== redraw) return;
        append(page.items);
        next = page.next_offset;
        more.hidden = next == null;
      });
    } catch (error) {
      if (revision === redraw) {
        body.innerHTML = '<button type="button" class="cv-btn cv-btn--ghost" data-back>' + tr("Mes listes") + '</button>';
        body.querySelector("[data-back]").onclick = () => overview();
        status(error.message);
      }
    }
  }

  function joinForm(code = "") {
    const body = show(tr("Rejoindre une liste cinéma"));
    ++redraw;
    body.innerHTML = `<form class="cv-video-social__form"><label>${tr("Lien d’invitation ou code")}<input name="code" required maxlength="2048" value="${esc(code)}"></label>
      <div class="cv-video-social__actions"><button type="button" class="cv-btn cv-btn--ghost" data-back>${tr("Mes listes")}</button>
      <button type="submit" class="cv-btn cv-btn--primary">${tr("Rejoindre")}</button></div></form>`;
    body.querySelector("[data-back]").onclick = () => { if (code) CvInvitations.clear("list", code); overview(); };
    const form = body.querySelector("form");
    form.onsubmit = async event => {
      event.preventDefault();
      const revision = redraw;
      const button = form.querySelector('[type="submit"]');
      button.disabled = true;
      const value = CvInvitations.from("list", form.elements.code.value);
      try {
        if (!value) throw new Error(tr("Entre un lien d’invitation ou un code de liste valide."));
        const result = await request("/join", "POST", { code: value });
        if (revision === redraw) { CvInvitations.clear("list", value); await detail(result.list.id); }
      } catch (error) { if (revision === redraw) status(error.message); }
      finally { button.disabled = false; }
    };
  }

  async function add(kind, key, title, opener = document.activeElement) {
    const body = show(tr("Ajouter à une liste cinéma"), opener);
    const revision = ++redraw;
    body.textContent = tr("Chargement…");
    try {
      const result = await request("");
      if (revision !== redraw) return;
      const lists = result.lists.filter(list => list.owner && !list.rules);
      const save = async list => {
        await request(`/${list.id}/items`, "POST", { kind, key });
        if (active) active.close();
        toast(tr("« {title} » ajouté à « {list} »", { title, list: list.name }));
      };
      body.innerHTML = `<p data-no-tr>${esc(title)}</p><div class="cv-video-social__rows">${lists.map(list => `<button type="button" class="cv-video-social__row" data-id="${list.id}" data-no-tr>${esc(list.name)}</button>`).join("")}</div>
        <button type="button" class="cv-btn cv-btn--secondary" data-new>${tr("Créer une liste")}</button>`;
      body.querySelectorAll("[data-id]").forEach(button => task(button, () => save(lists.find(list => list.id === Number(button.dataset.id)))));
      body.querySelector("[data-new]").onclick = () => editor(null, null, save);
    } catch (error) { if (revision === redraw) { body.replaceChildren(); status(error.message); } }
  }

  function followInvite() {
    const code = CvInvitations.current("list");
    if (!code || !Auth.user) return;
    joinForm(code);
    active.querySelector("form").requestSubmit();
  }

  function checkInvite() { if (!active) followInvite(); }

  document.getElementById("cv-video-lists")?.addEventListener("click", event => overview(event.currentTarget));
  document.addEventListener("cv:auth-changed", () => { if (!Auth.user) active?.close(); else checkInvite(); });
  document.addEventListener("DOMContentLoaded", checkInvite);
  window.addEventListener("popstate", checkInvite);
  window.addEventListener("cv:invitation-open", event => {
    if (event.detail?.kind === "list") followInvite();
    else if (event.detail?.kind === "film") active?.close();
  });
  window.CvVideoLists = { add, saveFilters: (rules, opener) => editor(null, rules, null, opener) };
}());

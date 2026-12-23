// Réglages du compte et de la lecture, + espace « CinéVault Plus » (options futures,
// pilotées par /api/features : rien n'est payant aujourd'hui).
import { api } from "./api.js";
import { h, icon } from "./ui.js";

const SECTIONS = [["compte", "Compte"], ["lecture", "Lecture"], ["plus", "CinéVault Plus"], ["apropos", "À propos"]];

export async function settingsView(root, ctx) {
  const tab = SECTIONS.some(([k]) => k === ctx.params.get("onglet")) ? ctx.params.get("onglet") : "compte";
  const nav = h("nav", { "aria-label": "Sections des réglages" }, SECTIONS.map(([k, l]) =>
    h("a", { class: `nav-link${k === tab ? " active" : ""}`, href: `#/reglages?onglet=${k}`, "aria-current": k === tab ? "page" : null }, l)));
  const body = h("div", {});
  root.append(h("div", { class: "page-head" }, h("h1", {}, "Réglages")), h("div", { class: "settings" }, nav, body));

  if (tab === "compte") {
    const u = ctx.user || {};
    body.append(h("section", { class: "panel" },
      h("h2", {}, "Compte"), h("p", {}, "Ton profil sur ce serveur."),
      field("Nom affiché", u.display_name || u.username),
      field("Identifiant", u.username),
      field("Bibliothèques accessibles", [...ctx.libraries].filter((l) => l !== "other").map(libLabel).join(", ") || "Aucune"),
      h("div", { class: "field" }, h("div", {}, h("b", {}, "Se déconnecter"), h("small", {}, "Sur ce navigateur seulement.")),
        h("button", { class: "btn", onclick: () => ctx.logout() }, icon("logout"), "Déconnexion"))));
  } else if (tab === "lecture") {
    const q = localStorage.getItem("cv2_quality") || "auto";
    const sel = h("select", { class: "select", "aria-label": "Qualité", onchange: (e) => localStorage.setItem("cv2_quality", e.target.value) },
      [["auto", "Automatique (recommandé)"], ["1080", "1080p maximum"], ["720", "720p (connexion lente)"]].map(([v, l]) => h("option", { value: v, selected: v === q }, l)));
    body.append(h("section", { class: "panel" },
      h("h2", {}, "Lecture"), h("p", {}, "Le serveur choisit la meilleure version que ce navigateur sait lire."),
      h("div", { class: "field" }, h("div", {}, h("b", {}, "Qualité"), h("small", {}, "Réduis-la si l'image saccade hors de la maison.")), sel),
      field("Raccourcis clavier", "Espace : pause · ← → : reculer / avancer · F : plein écran · M : muet · Échap : fermer")));
  } else if (tab === "plus") {
    const f = await api.features();
    const items = [
      ["Téléchargements hors ligne", "Emporte films et séries sur ton téléphone."],
      ["Accès hors de la maison simplifié", "Connexion à distance sans réglage du routeur."],
      ["Partage avec la famille", "Comptes invités, contrôle parental, limites de lecture."],
      ["Sous-titres automatiques", "Génération et traduction des sous-titres."],
      ["Statistiques avancées", "Ton année en films, recommandations détaillées."],
    ];
    body.append(h("section", { class: "panel plus-card" },
      h("h2", {}, "CinéVault Plus", h("span", { class: "tag" }, f.plan === "plus" ? "Actif" : "Bientôt")),
      h("p", {}, "Des options en plus pour ceux qui veulent aller plus loin. CinéVault reste complet et gratuit pour l'essentiel."),
      h("div", { class: "plus-list" }, items.map(([t, d]) => h("div", {}, h("b", {}, t), h("small", {}, d))))));
  } else {
    body.append(h("section", { class: "panel" },
      h("h2", {}, "À propos"), h("p", {}, "CinéVault — ta médiathèque, diffusée depuis ton propre serveur."),
      field("Interface", "Nouvelle interface (aperçu)"),
      h("div", { class: "field" }, h("div", {}, h("b", {}, "Ancienne interface"), h("small", {}, "Toujours disponible pendant la transition.")),
        h("a", { class: "btn", href: "/" }, icon("classic"), "Ouvrir"))));
  }
}

const libLabel = (l) => ({ movies: "Films", series: "Séries", music: "Musique", clips: "Clips", youtube: "YouTube" }[l] || l);
function field(label, value) {
  return h("div", { class: "field" }, h("div", {}, h("b", {}, label), h("small", {}, value || "—")), h("span", {}));
}

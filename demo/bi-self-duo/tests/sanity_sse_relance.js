/*
 * Banc — la démo bi-self relance un flux d'événements que le serveur a refusé.
 *
 * Usage : node demo/bi-self-duo/tests/sanity_sse_relance.js
 * Sort 0 si tout passe, 1 sinon. Ne demande que node.
 *
 * Ce qui est éprouvé est le VRAI fichier, frontend/js/sse-relance.js, avec un flux
 * de banc à la place d'EventSource et une minuterie de banc à la place de
 * setTimeout. Un refus se joue comme le navigateur le rend : un `error` alors que
 * readyState vaut CLOSED (2) ; une coupure en cours de route, un `error` alors
 * qu'il vaut CONNECTING (0). Puis chaque page est lue : elle charge le fichier et
 * son connectSSE() l'appelle.
 */
const fs = require('fs');
const path = require('path');
const demo = path.join(__dirname, '..');
const SseRelance = require(path.join(demo, 'frontend/js/sse-relance.js'));

let echecs = 0; let total = 0;
const verdict = (quoi, ok, detail = '') => {
  total++;
  if (!ok) echecs++;
  console.log(`  ${ok ? '✅' : '❌'} ${quoi}${!ok && detail ? ' — ' + detail : ''}`);
};

class FluxDeBanc {
  constructor() { this.readyState = 0; this.ecouteurs = {}; }
  addEventListener(type, f) { (this.ecouteurs[type] = this.ecouteurs[type] || []).push(f); }
  emettre(type) { (this.ecouteurs[type] || []).forEach((f) => f({})); }
  close() { this.readyState = 2; }
}

// Une page comme celles de la démo : connectSSE() ferme l'ancien flux, ouvre le
// suivant, le range dans `state`, puis le confie à SseRelance.
function page() {
  const p = { etat: {}, statuts: [], actifs: [], minuteries: [], ouvertures: 0 };
  p.connecter = () => {
    if (p.etat.eventSource) p.etat.eventSource.close();
    const es = new FluxDeBanc();
    p.etat.eventSource = es;
    p.ouvertures++;
    SseRelance.suivre(es, p.etat, p.connecter, (t, a) => { p.statuts.push(t); p.actifs.push(a); },
      (fn, ms) => p.minuteries.push({ fn, ms }));
    return es;
  };
  return p;
}
const refuser = (es) => { es.readyState = 2; es.emettre('error'); };
const dernier = (liste) => liste[liste.length - 1];

console.log('▸ La relance');
{
  const p = page(); refuser(p.connecter());
  const m = p.minuteries[0];
  if (m) m.fn();
  verdict('un flux refusé est relancé après 2 s', p.minuteries.length === 1 && m.ms === 2000 && p.ouvertures === 2,
    `minuteries ${JSON.stringify(p.minuteries.map((x) => x.ms))}, ouvertures ${p.ouvertures}`);
  verdict("pendant les relances, l'indicateur reste allumé", p.actifs[0] === true, `actif ${p.actifs[0]}`);
}
{
  const p = page(); refuser(p.connecter());
  for (let i = 0; i < 6 && p.minuteries[i]; i++) { p.minuteries[i].fn(); refuser(p.etat.eventSource); }
  const delais = p.minuteries.map((x) => x.ms);
  verdict('les délais montent : 2, 4, 8, 16 puis 30 s', JSON.stringify(delais) === '[2000,4000,8000,16000,30000]',
    JSON.stringify(delais));
  verdict('après cinq essais refusés, la page cesse et dit de recharger',
    p.ouvertures === 6 && dernier(p.statuts) === 'disconnected — reload the page',
    `ouvertures ${p.ouvertures}, statut « ${dernier(p.statuts)} »`);
  verdict("l'abandon éteint l'indicateur de la page", dernier(p.actifs) === false, `actif ${dernier(p.actifs)}`);
}
{
  const p = page(); const es = p.connecter();
  es.readyState = 0; es.emettre('error');
  verdict('une coupure en cours de route est laissée au navigateur',
    p.minuteries.length === 0 && dernier(p.statuts) === 'reconnecting…',
    `minuteries ${p.minuteries.length}, statut « ${dernier(p.statuts)} »`);
}
{
  const p = page(); refuser(p.connecter());
  p.minuteries[0].fn(); p.etat.eventSource.emettre('open'); refuser(p.etat.eventSource);
  verdict('une ouverture remet le compteur à zéro', p.minuteries.length === 2 && p.minuteries[1].ms === 2000,
    JSON.stringify(p.minuteries.map((x) => x.ms)));
}
{
  const p = page(); const ancien = p.connecter(); p.connecter();
  refuser(ancien);
  verdict('un flux déjà remplacé ne relance rien', p.minuteries.length === 0, `minuteries ${p.minuteries.length}`);
}
{
  const p = page(); refuser(p.connecter());
  p.connecter(); // la page a rouvert d'elle-même avant l'échéance
  p.minuteries[0].fn();
  verdict("une échéance dont le flux a été remplacé n'ouvre rien", p.ouvertures === 2, `ouvertures ${p.ouvertures}`);
}
{
  const p = page(); const es = p.connecter();
  es.emettre('close');
  verdict('la fin de session annoncée par le serveur ferme le flux sans relance',
    es.readyState === 2 && p.minuteries.length === 0 && dernier(p.statuts) === 'closed' && dernier(p.actifs) === false,
    `readyState ${es.readyState}, minuteries ${p.minuteries.length}`);
}

console.log('▸ Les pages');
for (const nom of ['recover.html', 'moderate.html', 'duo.html']) {
  const html = fs.readFileSync(path.join(demo, 'frontend', nom), 'utf8');
  const charge = html.indexOf('<script src="/js/sse-relance.js"></script>');
  const inline = html.indexOf('<script>');
  const debut = html.indexOf('function connectSSE()');
  const fin = html.indexOf('\n}\n', debut);
  const corps = debut >= 0 && fin > debut ? html.slice(debut, fin) : '';
  verdict(`${nom} charge sse-relance.js avant son script, et son connectSSE() l'appelle`,
    charge >= 0 && inline > charge && corps.includes('SseRelance.suivre(es, state, connectSSE'),
    `chargé ${charge >= 0}, avant le script ${inline > charge}, appelé ${corps.includes('SseRelance.suivre(es, state, connectSSE')}`);
  if (nom !== 'duo.html') { // duo.html n'a pas d'indicateur
    verdict(`${nom} éteint son indicateur quand le flux s'arrête`, corps.includes("classList.toggle('paused', !actif)"));
  }
}

console.log(`\n${echecs === 0 ? 'OK' : 'ÉCHEC'} — ${total - echecs}/${total} — la démo relance un flux refusé, un nombre borné de fois\n`);
process.exit(echecs === 0 ? 0 : 1);

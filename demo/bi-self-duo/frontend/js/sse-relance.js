/*
 * Bi-Self Demo — relance d'un flux d'événements que le serveur a REFUSÉ.
 *
 * Un flux coupé en cours de route, le navigateur le rouvre seul, au rythme du
 * `retry:` qu'envoie api/events.php. Un flux refusé d'emblée — une réponse qui
 * n'est pas un 200 — il le ferme pour de bon : readyState passe à CLOSED et plus
 * rien ne se passe. Deux refus sont attendus :
 *   - 429, du frein du vhost : un seul flux à la fois par réseau
 *     (`limit_conn biself_flux 1`, deploy/bi-self/nginx-bi-self.conf), et le flux
 *     d'un onglet quitté garde sa place jusqu'à ce que le serveur s'en aperçoive ;
 *   - 404, d'une session échue (api/events.php).
 * La page relance donc elle-même, un nombre borné de fois : le 404 d'une session
 * échue reviendrait à chaque essai.
 *
 * Usage, dans le connectSSE() de la page, une fois `state.eventSource = es` posé :
 *   SseRelance.suivre(es, state, connectSSE, (texte, actif) => { ...afficher... });
 * `actif` vaut false quand plus rien ne viendra : la page a renoncé, ou le serveur a
 * clos la session. L'indicateur de la page s'éteint alors avec le texte.
 */
(function () {
  'use strict';

  // Le délai avant chaque nouvel essai ; leur nombre borne la relance.
  const DELAIS_MS = [2000, 4000, 8000, 16000, 30000];
  const FERME = 2; // EventSource.CLOSED

  function suivre(es, etat, connecter, afficher, planifier) {
    const dire = typeof afficher === 'function' ? afficher : () => {};
    const attendre = typeof planifier === 'function' ? planifier : setTimeout;

    es.addEventListener('open', () => { etat.sseEssais = 0; });

    // Fin de vie de la session, annoncée par le serveur : rien à relancer.
    es.addEventListener('close', () => {
      es.close();
      dire('closed', false);
    });

    es.addEventListener('error', () => {
      // Un flux que la page a déjà remplacé ne décide plus de rien.
      if (etat.eventSource !== es) return;
      // Coupure en cours de route : le navigateur relance lui-même.
      if (es.readyState !== FERME) {
        dire('reconnecting…', true);
        return;
      }
      const n = etat.sseEssais || 0;
      if (n >= DELAIS_MS.length) {
        dire('disconnected — reload the page', false);
        return;
      }
      etat.sseEssais = n + 1;
      dire(`refused — retrying in ${DELAIS_MS[n] / 1000} s`, true);
      attendre(() => { if (etat.eventSource === es) connecter(); }, DELAIS_MS[n]);
    });
  }

  const SseRelance = { suivre, DELAIS_MS };
  if (typeof window !== 'undefined') window.SseRelance = SseRelance;
  if (typeof module !== 'undefined' && module.exports) module.exports = SseRelance;
})();

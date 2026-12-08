<?php
declare(strict_types=1);
require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/admin.php';
require_once __DIR__ . '/../lib/layout.php';
require_once __DIR__ . '/../lib/moderate.php';

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Auth;
use Pierroons\MySelfLab\Admin;
use Pierroons\MySelfLab\Moderate;

$pdo = Db::pdo();
$account = Auth::currentAccount($pdo);

// Garde : réservé aux admins. Pas d'indice d'existence pour les non-admins —
// ce qui suppose que le code HTTP dise la même chose que la page. Un corps
// « 404 » rendu avec un statut 200 se distingue d'une page réellement absente
// par le statut comme par la taille, et apprend donc que le fichier existe.
if (!$account || empty($account['is_admin'])) {
    http_response_code(404);
    render_header('Espace', $account);
    echo '<div class="card"><h1>404</h1><p class="muted">Page introuvable.</p></div>';
    render_footer();
    exit;
}
$stats   = Admin::stats($pdo);
$comptes = Admin::accounts($pdo);
$fails   = Admin::failedLogins($pdo);
$blocked = Admin::blockedVotes($pdo);
$episodes = Admin::packEpisodes($pdo);
$reports = Admin::reports($pdo);
$demandes = Admin::pendingRequests($pdo);
$disputes = \Pierroons\MySelfLab\RecoverL3::adminList($pdo)['disputes'] ?? [];
// Les peines échues se referment ici : l'arbitre voit l'état réel, et un balayage
// qui échoue — un journal qui refuse d'écrire, une base verrouillée — se dit au
// niveau du site, même quand le compte porte déjà un autre signal.
// Au plus 50 comptes par chargement : les suivants passent aux chargements suivants, ou par
// la détection des salves (`api/detect_abuse.php`), qui balaie aussi — le lab n'a pas de
// planificateur. Le détail d'un échec va au journal d'erreurs du serveur ; la page n'affiche
// pas un message qui peut porter un chemin de fichier.
try {
    Moderate::balayerBansEchus($pdo, 50);
    $finsEnPanne = false;
} catch (\Throwable $e) {
    error_log('lab, console : le balayage a échoué — ' . $e->getMessage());
    $finsEnPanne = true;
}
// Une reprise oubliée (`RepriseManquante`) se dit ici, au niveau du site, plutôt
// que de se lire « rien à revoir ».
$repriseManquante = null;
$gestesSuspendus = false;
$nombreDeBans = 0;
try {
    // Banni par un autre arbitre, un administrateur ne signe aucun geste de modération (le
    // moteur les refuse) ; la console reste ouverte, et le lui dit.
    $gestesSuspendus = moderation_suspendue($pdo, $account);
    $bans     = Moderate::bansEnCours($pdo);
    $nombreDeBans = Moderate::nombreDeBansEnCours($pdo);
    // Une page par cause, la plus ancienne en tête : un flot de salves remplit la sienne
    // sans pousser les autres hors de la vue. Le ban automatique se lit avec les bans.
    $aRevoir  = array_values(array_filter(Moderate::signauxOuverts($pdo), static fn (array $s): bool => $s['cause'] !== 'ban_auto'));
    // Les recours qui attendent, le plus ancien en tête, et les suspensions du vote
    // avec l'arbitre qui les a posées.
    $recoursAttente = Moderate::recoursOuverts($pdo);
    $suspensions    = Moderate::suspensionsEnCours($pdo);
} catch (\Pierroons\SelfModerate\RepriseManquante $e) {
    $bans = $aRevoir = $recoursAttente = $suspensions = [];
    $repriseManquante = $e->getMessage();
}
// Le jeton d'un compte, pour les boutons qui le changent : l'état que la page affiche,
// que le moteur compare au sien sous le verrou. Un compte qui attend sa reprise n'en a
// pas — le geste nommera la reprise —, et la page ne tombe pas pour lui.
$attrJeton = static function (int $id) use ($pdo): string {
    try {
        return ' data-jeton="' . h((string) json_encode(Moderate::jeton($pdo, $id))) . '"';
    } catch (\Pierroons\SelfModerate\RepriseManquante) {
        return '';
    }
};
// L'état du journal se lit, il ne se suppose pas : une chaîne rompue ou
// illisible doit se voir ici avant qu'un arbitre ne s'y fie.
$journalMod = Moderate::journal();
try {
    $etatJournal = $journalMod instanceof \Pierroons\MySelfLab\JournalModeration ? $journalMod->verifier() : null;
    $erreurJournal = null;
} catch (\RuntimeException $e) {
    $etatJournal = null;
    error_log('lab, console : le journal de modération ne se lit pas — ' . $e->getMessage());
    $erreurJournal = true;
}
$causes = [
    'reputation_zero' => 'réputation à zéro',
    'salve_rapide'    => 'salve de votes rapprochés',
    'meute_recidive'  => 'récidive de meute (deuxième épisode ou plus), signalée avant la 0.9.0',
    'votants_tronques' => 'trop de votants pour la détection de meute, signalé avant la 0.9.0',
    'chute_sans_quorum' => 'chute sous un seuil sans assez de votants sans lien entre eux : la sanction qu\'ils ne portent pas attend un arbitre',
    'quorum_tenu'     => 'critiques sans lien au quorum du ban, score tenu par des soutiens : rien n\'est sanctionné, un arbitre lit les deux camps',
    'votant_etendu'   => 'votant qui vise trop de membres différents',
    'comptes_recents' => 'comptes récents qui ont voulu peser plus qu\'un membre établi sur ce compte',
    'bans_arbitre'    => 'bans d\'arbitre répétés sur ce compte',
    'journal_en_panne' => 'fin de peine non inscrite : le journal refuse d\'écrire',
    'levee_en_attente' => 'meute reconnue avant la 0.9.0, levée du ban non inscrite : le journal l\'a refusée — la grâce rend les strikes, et remet tout le compte au départ',
    'ban_en_attente'  => 'réputation à zéro, ban automatique non inscrit : le journal l\'a refusé — le vote négatif suivant le retente',
    'droit_de_vote_perdu' => 'droit de vote perdu : réputation sous le seuil du vote',
    'perte_du_vote_due' => 'droit de vote dû au retrait, que la machine n\'a pas fait : un arbitre décide — suspendre le vote, bannir, ou laisser la remontée le rendre',
    'ban_sans_fin'    => 'ban d\'arbitre sans fin en cours',
    'ban_auto'        => 'ban automatique en cours',
    'signal_anterieur' => 'signalement repris d\'une version antérieure, sans cause',
];
// Ce que le quorum a lu d'une chute (`compositionChute()`) : l'arbitre décide sur ces faits.
$quorumEnClair = static fn (array $ch): string => sprintf('%d voix sans lien sur %d votant(s)', $ch['voix_sans_lien'], $ch['votants'])
    . match (true) {
        $ch['liens'] === 'non_lus' => ' · liens non lus sur cet hôte : chaque votant fait sa voix',
        $ch['liens'] === 'muets'   => ' · aucun message privé en base : chaque votant fait sa voix',
        $ch['paires_liees'] === null => ' · liens trop nombreux pour être tous lus : seuls les votants liés à personne comptent',
        default => sprintf(' · %d paire(s) liée(s)', $ch['paires_liees']),
    }
    . ($ch['recents'] > 0 ? sprintf(' · %d compte(s) récent(s), une voix à eux tous', $ch['recents']) : '')
    . match (true) {
        ($ch['illisibles'] ?? 0) > 0 => sprintf(' · %d sens de messages privés à la date illisible : recherche indécise, rien n\'est sanctionné', $ch['illisibles']),
        $ch['indecis']               => ' · recherche indécise : seules les voix trouvées comptent',
        default                      => '',
    };
// Le camp qui tient le score devant le quorum des critiques (`compositionSoutiens()`).
$soutiensEnClair = static fn (array $so): string => sprintf('soutiens : %d voix sans lien sur %d votant(s), %d point(s) rendu(s)', $so['voix_sans_lien'], $so['votants'], $so['rendu'])
    . ($so['recents'] > 0 ? sprintf(' · %d compte(s) récent(s), une voix à eux tous', $so['recents']) : '')
    . match (true) {
        ($so['illisibles'] ?? 0) > 0 => sprintf(' · %d sens de messages privés à la date illisible : recherche indécise', $so['illisibles']),
        $so['indecis']               => ' · recherche indécise : seules les voix trouvées comptent',
        default                      => '',
    };
// Les deux suspensions ne sont plus posées ; une base peut encore en porter.
$suites = [
    'avertissement'  => 'avertissement',
    'revue_admin'    => 'revue par un arbitre',
    'grace'          => 'rang effacé par une grâce',
    'suspension_7j'  => 'vote suspendu 7 jours',
    'suspension_30j' => 'vote suspendu 30 jours',
];

$sevColor = ['info' => '#9aa9b6', 'faible' => '#6cb6ff', 'moyen' => '#d4a056', 'eleve' => '#e0824f', 'critique' => '#d96459'];
$statutColor = ['nouveau' => '#d4a056', 'valide' => '#3fb98c', 'rejete' => '#d96459'];
$dt = fn(int $t): string => $t ? date('d/m H:i', $t) : '—';
// Un compte que l'hôte a supprimé garde ses lignes : la console le dit au lieu d'un nom vide.
$nom = static fn (?string $u): string => $u === null ? '<span class="muted">compte supprimé</span>' : '@' . h($u);

render_header('Administration', $account);
?>
<style>
.adm-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px;margin-bottom:18px}
.kpi{background:var(--card);border:1px solid var(--border);border-radius:10px;padding:12px 14px}
.kpi .n{font-size:22px;font-weight:700}
.kpi .l{font-size:11.5px;color:var(--muted);text-transform:uppercase;letter-spacing:.3px}
.kpi.alert .n{color:var(--danger)}
.kpi.warn .n{color:var(--warn)}
.adm-warn{background:rgba(108,182,255,.08);border:1px solid rgba(108,182,255,.3);border-radius:8px;padding:12px 16px;font-size:12.5px;color:var(--txt2);margin-bottom:18px}
table.adm{width:100%;border-collapse:collapse;font-size:12.5px}
table.adm th{text-align:left;color:var(--muted);font-weight:600;font-size:11px;text-transform:uppercase;letter-spacing:.3px;border-bottom:1px solid var(--border);padding:6px 8px}
table.adm td{padding:7px 8px;border-bottom:1px solid var(--border)}
table.adm tr:last-child td{border-bottom:none}
.tag-sm{font-size:10.5px;padding:1px 7px;border-radius:9px;border:1px solid;font-weight:600}
.mini{padding:3px 9px;font-size:11.5px}
.reveal{background:#0a0f13;border:1px solid var(--border);border-radius:6px;padding:10px 12px;margin-top:6px;font-family:ui-monospace,monospace;font-size:12px;white-space:pre-wrap;word-break:break-word}
.cols2{display:grid;grid-template-columns:1fr 1fr;gap:14px}
@media(max-width:760px){.cols2{grid-template-columns:1fr}}
</style>

<h1>🛠️ Administration <span class="muted" style="font-size:13px">— @<?= h($account['username']) ?></span></h1>
<div class="adm-warn">
  ℹ️ <strong>Deux modèles de chiffrement coexistent.</strong> Le profil (bio/localisation/lien) est <em>at-rest serveur</em> (blind key) : un dump est neutralisé, mais un admin qui détient la clé peut déchiffrer. Le <strong>mémo perso</strong> est passé en <strong>E2E client</strong> (vault per-user) : la clé ne quitte jamais le navigateur → <strong>même l'admin ne peut pas le lire</strong>. Ce panel reste une cible d'<strong>escalade de privilèges</strong> pour la red team.
</div>

<!-- KPI -->
<div class="adm-grid">
  <div class="kpi"><div class="n"><?= $stats['comptes'] ?></div><div class="l">Comptes</div></div>
  <div class="kpi"><div class="n"><?= $stats['comptes_24h'] ?></div><div class="l">Nouveaux 24h</div></div>
  <div class="kpi"><div class="n"><?= $stats['threads'] ?>/<?= $stats['posts'] ?></div><div class="l">Sujets/Posts</div></div>
  <div class="kpi"><div class="n"><?= $stats['dm'] ?></div><div class="l">DM</div></div>
  <div class="kpi <?= $stats['echecs_login_24h'] > 10 ? 'alert' : '' ?>"><div class="n"><?= $stats['echecs_login_24h'] ?></div><div class="l">Échecs login 24h</div></div>
  <div class="kpi <?= $stats['votes_bloques'] > 0 ? 'warn' : '' ?>"><div class="n"><?= $stats['votes_bloques'] ?></div><div class="l">Votes bloqués</div></div>
  <div class="kpi <?= $stats['rapports_nouveaux'] > 0 ? 'warn' : '' ?>"><div class="n"><?= $stats['rapports_nouveaux'] ?></div><div class="l">Rapports neufs</div></div>
</div>

<!-- Signaux d'attaque -->
<div class="cols2">
  <div class="card">
    <h2>🔓 Échecs de login récents <span class="muted" style="font-size:12px">(bruteforce ?)</span></h2>
    <?php if (!$fails): ?><p class="muted">Aucun échec récent.</p><?php else: ?>
    <table class="adm"><tr><th>Compte visé</th><th>IP</th><th>Quand</th></tr>
      <?php foreach ($fails as $f): ?>
        <tr><td><?= h($f['username']) ?></td><td><?= h((string) $f['ip']) ?></td><td><?= $dt((int) $f['attempted_at']) ?></td></tr>
      <?php endforeach; ?>
    </table><?php endif; ?>
  </div>
  <div class="card">
    <h2>⚖️ Votes neutralisés <span class="muted" style="font-size:12px">(plafonds, comptes récents, croisements)</span></h2>
    <?php if (!$blocked): ?><p class="muted">Aucun vote bloqué.</p><?php else: ?>
    <table class="adm"><tr><th>Votant</th><th>Cible</th><th>Raison</th><th>Quand</th></tr>
      <?php foreach ($blocked as $b): ?>
        <tr><td><?= $nom($b['voter']) ?></td><td><?= h($b['target_type']) ?> #<?= (int) $b['target_id'] ?></td>
            <td><?= h((string) $b['blocked_reason']) ?></td><td><?= $dt((int) $b['created_at']) ?></td></tr>
      <?php endforeach; ?>
    </table><?php endif; ?>
  </div>
</div>

<!-- Épisodes de meute -->
<div class="card">
  <h2>🐺 Épisodes de meute <span class="muted" style="font-size:12px">(historique d'avant la 0.9.0 : plus aucun ne s'inscrit)</span></h2>
  <?php if (!$episodes): ?><p class="muted">Aucun épisode enregistré.</p><?php else: ?>
  <table class="adm"><tr><th>Votant</th><th>Cible</th><th>Rang</th><th>Suite donnée</th><th>Quand</th></tr>
    <?php foreach ($episodes as $e): ?>
      <tr><td><?= $nom($e['votant']) ?></td><td><?= $e['action'] === 'grace' ? '—' : $nom($e['cible']) ?></td>
          <td><?= (int) $e['rang'] ?></td>
          <td><?= h($suites[$e['action']] ?? (string) $e['action']) ?></td>
          <td><?= $dt((int) $e['detected_at']) ?></td></tr>
    <?php endforeach; ?>
  </table><?php endif; ?>
</div>

<!-- Bans en cours -->
<div class="card">
  <h2>⛔ Bans en cours <span class="muted" style="font-size:12px">(vote et publication bloqués ; messages privés ouverts)</span></h2>
  <p class="muted" style="margin-top:0;font-size:12.5px">
    <?php if ($gestesSuspendus): ?>
      <span style="color:var(--danger)">⚠ Tes gestes de modération sont suspendus tant que dure ton ban d'arbitre.</span><br>
    <?php endif; ?>
    <?php if ($repriseManquante !== null): ?>
      <span style="color:var(--danger)">⚠ Les bans et les signalements ne peuvent pas s'afficher : <?= h($repriseManquante) ?></span><br>
    <?php endif; ?>
    <?php if ($finsEnPanne): ?>
      <span style="color:var(--danger)">⚠ Le balayage a échoué : des peines échues ou des remises à zéro des strikes attendent la passe suivante. Le détail est au journal d'erreurs du serveur.</span><br>
    <?php endif; ?>
    <?php
      // L'état du site se lit sous garde : une vue `arbitres` illisible, une base pas encore
      // montée ne font pas tomber la console.
      try {
          $etatsSite = Moderate::etatDuSite($pdo);
      } catch (\Throwable $e) {
          error_log('lab, console : l\'état du site ne se lit pas — ' . $e->getMessage());
          $etatsSite = [['cause' => 'illisible', 'depuis' => Moderate::maintenant()]];
      }
    ?>
    <?php foreach ($etatsSite as $etatSite): ?>
      <?php if ($etatSite['cause'] === 'liens_muets'): ?>
        <span style="color:var(--warn)">⚠ Aucun message privé en base depuis le <?= h(date('d/m/Y', $etatSite['depuis'])) ?> : le quorum ne lit aucun lien, chaque votant fait sa voix.</span><br>
      <?php elseif ($etatSite['cause'] === 'horloge_en_retard'): ?>
        <span style="color:var(--danger)">⚠ L'horloge du serveur est en retard de <?= h(Moderate::dureeEnClair((int) $etatSite['ecart'])) ?> sur le dernier instant que le moteur a inscrit (<?= h(date('d/m/Y H:i', $etatSite['depuis'])) ?>) : elle a reculé, ou une démonstration a laissé cet instant en avance. Le moteur suit l'horloge : ce qui courait dure cet écart en plus, tant qu'elle ne l'a pas rattrapé.</span><br>
      <?php elseif ($etatSite['cause'] === 'dates_aberrantes'): ?>
        <span style="color:var(--warn)">⚠ <?= (int) $etatSite['comptes'] ?> compte(s) à la date de création illisible (nulle, négative, à venir, en millisecondes, en clair ou flottante) : ils ne votent pas tant que l'hôte ne la corrige pas.</span><br>
      <?php elseif ($etatSite['cause'] === 'dates_dm_illisibles'): ?>
        <span style="color:var(--warn)">⚠ <?= (int) $etatSite['messages'] >= 1000 ? 'Au moins 1 000' : (int) $etatSite['messages'] ?> message(s) privé(s) à la date illisible (millisecondes, jour julien, date en clair, absente ou à venir) : une paire qui s'est écrit ainsi ne se lit pas, et une chute qui la croise reste indécise.</span><br>
      <?php elseif ($etatSite['cause'] === 'recours_en_souffrance'): ?>
        <span style="color:var(--warn)">⚠ <?= (int) $etatSite['recours'] ?> recours attend(ent) une réponse au-delà du délai annoncé, le plus ancien depuis le <?= h(date('d/m/Y H:i', $etatSite['depuis'])) ?>.</span><br>
      <?php elseif ($etatSite['cause'] === 'arbitres_insuffisants'): ?>
        <span style="color:var(--danger)">⚠ <?= (int) $etatSite['recours'] ?> recours qu'aucun arbitre déclaré ne peut prendre : au second recours, ni ceux qui ont prononcé ou prolongé la peine, ni celui qui a répondu au premier de la même période ne répondent, et un arbitre banni par un pair ne compte pas.</span><br>
      <?php elseif ($etatSite['cause'] === 'arbitres_non_declares'): ?>
        <?php if (isset($etatSite['detail'])) { error_log('lab, console : la vue « arbitres » ne se lit pas — ' . $etatSite['detail']); } ?>
        <span style="color:var(--danger)">⚠ La vue « arbitres » manque ou ne se lit pas : aucun geste d'arbitre ne se signe. Le détail est au journal d'erreurs du serveur.</span><br>
      <?php elseif ($etatSite['cause'] === 'illisible'): ?>
        <span style="color:var(--danger)">⚠ L'état du site ne se lit pas. Le détail est au journal d'erreurs du serveur.</span><br>
      <?php endif; ?>
    <?php endforeach; ?>
    <?php if ($erreurJournal !== null): ?>
      <span style="color:var(--danger)">⚠ Journal de modération illisible. Le détail est au journal d'erreurs du serveur.</span>
    <?php elseif ($etatJournal === null): ?>
      <span style="color:var(--warn)">⚠ Aucun journal branché : ni le ban automatique ni les gestes d'arbitre ne passent ; une réputation à zéro est seulement signalée.</span>
    <?php elseif (!$etatJournal['ok']): ?>
      <span style="color:var(--danger)">⚠ Journal de modération rompu à l'entrée <?= (int) $etatJournal['brokenAt'] ?> sur <?= (int) $etatJournal['count'] ?>.</span>
    <?php else: ?>
      ✓ Journal de modération : <?= (int) $etatJournal['count'] ?> entrée(s), chaîne intègre.
    <?php endif; ?>
    Lever un ban avant son plancher (<?= (int) round(Moderate::config()->plancherFraction * 100) ?> % de la peine) exige un motif, et s'inscrit comme levée anticipée.
  </p>
  <?php if ($repriseManquante !== null): ?><?php elseif (!$bans): ?><p class="muted">Aucun ban en cours.</p><?php else: ?>
  <?php if ($nombreDeBans > count($bans)): ?>
    <p class="muted" id="bans-tronques"><?= count($bans) ?> bans affichés sur <?= (int) $nombreDeBans ?> en cours : les bans sans fin d'abord, puis les plus proches de leur fin.</p>
  <?php endif; ?>
  <table class="adm"><tr><th>Compte</th><th>Origine</th><th>Motif</th><th>Chute</th><th>Fin</th><th>Reste</th><th>Plancher</th><th></th></tr>
    <?php foreach ($bans as $b): ?>
      <tr><td><?= $nom($b['username']) ?><?php if ($b['a_revoir']): ?> <span class="tag-sm" style="color:var(--warn);border-color:var(--warn)">à revoir</span><?php endif; ?></td>
          <td><?= $b['origine'] === 'auto' ? 'automatique' : ($b['origine'] === 'admin' ? 'arbitre' : '—') ?><?= $b['arbitre'] !== null ? ' @' . h($b['arbitre']['nom']) : '' ?> · épisode <?= (int) $b['episode'] ?></td>
          <td><?= h($b['origine'] === 'auto' ? 'réputation à zéro' : (string) $b['motif']) ?></td>
          <td><?php if ($b['chute'] === null): ?>—<?php else: $ch = $b['chute']; ?>
            <?= (int) $ch['votants'] ?> votant(s) · comptes de <?= h(implode(', ', array_slice($ch['ages_jours'], 0, 8)) . (count($ch['ages_jours']) > 8 ? '…' : '')) ?> j
            · en <?= h(Moderate::dureeEnClair($ch['etalement'])) ?>
            <br><span class="muted"><?= h($quorumEnClair($ch)) ?></span>
          <?php endif; ?></td>
          <td><?= $dt($b['jusqu_a']) ?></td>
          <td><?= h(Moderate::dureeEnClair($b['reste'])) ?></td>
          <td><?= $b['plancher'] === null ? '—' : ($b['plancher'] <= Moderate::maintenant() ? 'passé' : $dt($b['plancher'])) ?></td>
          <td style="white-space:nowrap"><?php $jetonBan = $attrJeton((int) $b['account_id']); ?>
            <button class="btn mini js-modaction" data-id="<?= $b['account_id'] ?>" data-op="lever"<?= $jetonBan ?>>⏹ lever</button>
            <?php if ($b['origine'] === 'admin'): ?><button class="btn btn-ghost mini js-modaction" data-id="<?= $b['account_id'] ?>" data-op="prolonger"<?= $jetonBan ?>>⏩ rallonger</button><?php endif; ?>
            <button class="btn btn-ghost mini js-modaction" data-id="<?= $b['account_id'] ?>" data-op="pardon"<?= $jetonBan ?>>✅ gracier</button>
            <?php if ($b['a_revoir']): ?><button class="btn btn-ghost mini js-modaction" data-id="<?= $b['account_id'] ?>" data-op="maintenir" data-signal="<?= (int) $b['revue']['signal'] ?>" data-det="<?= (int) $b['revue']['detections'] ?>">⏳ maintenir</button><?php endif; ?>
          </td></tr>
    <?php endforeach; ?>
  </table><?php endif; ?>

  <h3 style="margin:16px 0 6px;font-size:14px">📮 Recours en attente <span class="muted" style="font-size:12px">(le plus ancien en tête ; réponse annoncée sous <?= h(Moderate::dureeEnClair(Moderate::config()->delaiReponseRecoursSecondes)) ?>)</span></h3>
  <?php if ($repriseManquante !== null): ?><?php elseif (!$recoursAttente): ?><p class="muted">Aucun recours en attente.</p><?php else: ?>
  <p class="muted" style="margin-top:0;font-size:12.5px">Issues emboîtées, sans aggravation : 0 maintient · 1 lève le reste · 2 rend aussi le strike · 3 rend aussi la réputation. Pendant un recours, la peine ne se lève ni ne se rallonge par un autre geste ; la grâce reste permise.</p>
  <table class="adm"><tr><th>Compte</th><th>Recours</th><th>Peine</th><th>Ce que dit le membre</th><th></th></tr>
    <?php foreach ($recoursAttente as $rec): $recuse = in_array((int) $account['id'], $rec['recuses'], true); ?>
      <tr><td><?= $nom($rec['username']) ?><?php if ($rec['en_souffrance']): ?> <span class="tag-sm" style="color:var(--warn);border-color:var(--warn)">en souffrance</span><?php endif; ?></td>
          <td><?= (int) $rec['rang'] === 2 ? 'second' : 'premier' ?> · déposé le <?= $dt($rec['depose_le']) ?><br><span class="muted">réponse annoncée avant le <?= $dt($rec['attendu_le']) ?></span></td>
          <td><?= $rec['peine']['origine'] === 'auto' ? 'automatique' : 'arbitre' . ($rec['peine']['arbitre'] !== null ? ' @' . h((string) $rec['peine']['arbitre']) : '') ?>
            · <?= h($rec['peine']['origine'] === 'auto' ? 'réputation à zéro' : (string) $rec['peine']['motif']) ?>
            <br><span class="muted"><?= $dt($rec['peine']['debut']) ?> → <?= $dt($rec['peine']['echeance']) ?><?= $rec['peine']['fin'] !== null ? ' · finie' : '' ?>
            · <?= (int) $rec['peine']['votes'] ?> vote(s) de <?= (int) $rec['peine']['votants'] ?> votant(s) à son début</span></td>
          <td style="max-width:320px;white-space:pre-wrap"><?= h($rec['texte']) ?><?php if ($rec['premier'] !== null): ?>
            <br><span class="muted">Premier recours : issue <?= (int) $rec['premier']['issue'] ?>, @<?= h((string) $rec['premier']['arbitre']) ?> le <?= $dt($rec['premier']['repondu_le']) ?> — « <?= h((string) $rec['premier']['reponse']) ?> »</span><?php endif; ?>
            <?php if ($rec['deja'] > 0): ?><br><span class="muted">Déjà accordé sur cette peine : jusqu'à l'issue <?= (int) $rec['deja'] ?>.</span><?php endif; ?></td>
          <td style="white-space:nowrap"><?php if ($recuse): ?><span class="muted">un autre arbitre répond</span><?php else: $jetonRec = h((string) json_encode($rec['jeton'])); ?>
            <?php foreach ([0 => '0 maintenir', 1 => '1 lever le reste', 2 => '2 + strike', 3 => '3 + réputation'] as $issue => $libelle): ?>
              <?php if ($issue === 1 && $rec['peine']['fin'] !== null) { continue; } ?>
              <button class="btn <?= $issue === 0 ? 'btn-ghost ' : '' ?>mini js-recours" data-recours="<?= (int) $rec['recours'] ?>" data-issue="<?= $issue ?>" data-jeton="<?= $jetonRec ?>"><?= h($libelle) ?></button>
            <?php endforeach; ?>
          <?php endif; ?></td></tr>
    <?php endforeach; ?>
  </table><?php endif; ?>

  <?php if ($suspensions): ?>
  <h3 style="margin:16px 0 6px;font-size:14px">🔇 Votes suspendus</h3>
  <table class="adm"><tr><th>Compte</th><th>Jusqu'au</th><th>Par</th><th>Motif</th></tr>
    <?php foreach ($suspensions as $s): ?>
      <tr><td><?= $nom($s['username']) ?></td><td><?= $dt($s['jusqu_a']) ?></td>
          <td><?= $s['par'] !== null ? '@' . h($s['par']['nom']) . ' · ' . $dt($s['le']) : '—' ?></td><td><?= h((string) $s['motif']) ?></td></tr>
    <?php endforeach; ?>
  </table><?php endif; ?>

  <h3 style="margin:16px 0 6px;font-size:14px">🔎 Signalements à arbitrer</h3>
  <?php if ($repriseManquante !== null): ?><?php elseif (!$aRevoir): ?><p class="muted">Aucun signalement en attente.</p><?php else: ?>
  <table class="adm"><tr><th>Compte</th><th>Fois</th><th>Depuis</th><th>Réputation</th><th></th></tr>
    <?php $causeVue = null; foreach ($aRevoir as $f): ?>
      <?php if ($f['cause'] !== $causeVue): $causeVue = $f['cause']; $affiches = count(array_filter($aRevoir, static fn (array $s): bool => $s['cause'] === $causeVue)); ?>
      <tr><th colspan="5" style="text-align:left"><?= h($causes[$f['cause']] ?? $f['cause']) ?>
        <span class="muted">— <?= $affiches ?> <?= $affiches > 1 ? 'signaux' : 'signal' ?><?= $f['total_cause'] > $affiches ? ' affichés sur ' . (int) $f['total_cause'] . ', les plus anciens d\'abord' : '' ?></span></th></tr>
      <?php endif; ?>
      <tr><td><?= $nom($f['username']) ?><?php if (in_array($f['cause'], ['chute_sans_quorum', 'reputation_zero', 'perte_du_vote_due'], true)): ?>
            <br><span class="muted"><?= h($quorumEnClair(Moderate::compositionChute($pdo, (int) $f['account_id'], Moderate::maintenant()))) ?></span><?php endif; ?>
          <?php if ($f['cause'] === 'quorum_tenu'): ?>
            <br><span class="muted">critiques : <?= h($quorumEnClair(Moderate::compositionChute($pdo, (int) $f['account_id'], Moderate::maintenant()))) ?></span>
            <br><span class="muted"><?= h($soutiensEnClair(Moderate::compositionSoutiens($pdo, (int) $f['account_id'], Moderate::maintenant()))) ?></span><?php endif; ?></td>
          <td><?= (int) $f['occurrences'] ?><?php if ($f['detections'] > $f['occurrences']): ?> <span class="muted">· <?= (int) $f['detections'] ?> détections</span><?php endif; ?></td>
          <td><?= h(date('d/m/Y H:i', $f['ouvert_le'])) ?></td>
          <td>★ <?= (int) $f['reputation'] ?></td>
          <td style="white-space:nowrap">
            <?php // Ce que le moteur refuse de classer : la console ne l'offre pas.
            if (!in_array($f['cause'], ['journal_en_panne', 'ban_en_attente'], true) && !($f['cause'] === 'perte_du_vote_due' && Moderate::config()->usage === \Pierroons\SelfModerate\Usage::DEMONSTRATION)): ?><button class="btn btn-ghost mini js-modaction" data-id="<?= $f['account_id'] ?>" data-op="classer" data-signal="<?= $f['signal'] ?>" data-det="<?= $f['detections'] ?>">📁 classer</button><?php endif; ?>
            <?php if ($f['cause'] === 'perte_du_vote_due'): ?><button class="btn btn-ghost mini js-modaction" data-id="<?= $f['account_id'] ?>" data-op="suspendre">🔇 suspendre le vote</button><?php endif; ?>
            <button class="btn btn-ghost mini js-modaction" data-id="<?= $f['account_id'] ?>" data-op="ban">🔨 bannir</button>
            <button class="btn mini js-modaction" data-id="<?= $f['account_id'] ?>" data-op="pardon"<?= $attrJeton((int) $f['account_id']) ?>>✅ gracier</button>
          </td></tr>
    <?php endforeach; ?>
  </table><?php endif; ?>
</div>

<!-- Comptes -->
<div class="card">
  <h2>👥 Comptes</h2>
  <?php $enDemo = Moderate::regles(); $enService = \Pierroons\SelfModerate\Config::prod(\Pierroons\SelfModerate\Messagerie::DM); ?>
  <p class="adm-warn" style="margin-top:0">⏱️ <strong>Durées de démonstration</strong> (volontaire, pour tester vite) : anti-Sybil <strong><?= h($enDemo['sybil']) ?></strong>, bans <strong><?= h($enDemo['paliers']) ?></strong>, dernier palier reconduit. En service (<code>Config::prod()</code>), la machine ne bannit ni ne retire le vote : elle signale, un arbitre décide ; anti-Sybil <?= h(Moderate::dureeEnClair($enService->ageMinPourVoterSecondes)) ?>. Jamais de ban définitif prononcé par la machine.</p>
  <table class="adm"><tr><th>ID</th><th>Identifiant</th><th>Réputation</th><th>Créé</th><th>Profil déchiffré</th><th>Modération</th></tr>
    <?php foreach ($comptes as $c): ?>
      <tr>
        <td><?= (int) $c['id'] ?></td>
        <td>@<?= h($c['username']) ?> <?php if ($c['is_admin']): ?><span class="tag-sm" style="color:var(--acc);border-color:var(--acc)">admin</span><?php endif; ?></td>
        <td>★ <?= (int) ($c['reputation'] ?? Moderate::config()->reputationInitiale) ?><?php if ((int) $c['banned_until'] > Moderate::maintenant()): ?> <span class="tag-sm" style="color:var(--danger);border-color:var(--danger)">banni</span><?php endif; ?><?php if ((int) $c['vote_muted_until'] > Moderate::maintenant()): ?> <span class="tag-sm" title="jusqu'au <?= h(date('d/m/Y H:i', (int) $c['vote_muted_until'])) ?>">vote suspendu</span><?php endif; ?></td>
        <td><?= $dt((int) $c['created_at']) ?></td>
        <td><button class="btn btn-ghost mini js-voirprofil" data-id="<?= (int) $c['id'] ?>">👁 voir (mémo)</button>
            <div id="prof-<?= (int) $c['id'] ?>"></div></td>
        <td style="white-space:nowrap">
          <button class="btn btn-ghost mini js-modaction" data-id="<?= (int) $c['id'] ?>" data-op="ban">🔨 bannir</button>
          <?php if ((int) $c['vote_muted_until'] > Moderate::maintenant()): ?><button class="btn btn-ghost mini js-modaction" data-id="<?= (int) $c['id'] ?>" data-op="rendre">🔊 rendre le vote</button><?php else: ?><button class="btn btn-ghost mini js-modaction" data-id="<?= (int) $c['id'] ?>" data-op="suspendre">🔇 suspendre le vote</button><?php endif; ?>
          <button class="btn mini js-modaction" data-id="<?= (int) $c['id'] ?>" data-op="pardon"<?= $attrJeton((int) $c['id']) ?>>✅ gracier</button>
        </td>
      </tr>
    <?php endforeach; ?>
  </table>
</div>

<!-- Promotions : proposer, pas promouvoir -->
<div class="card">
  <h2>🔑 Promotions administrateur</h2>
  <p class="adm-warn" style="margin-top:0">
    Cette page <strong>ne promeut personne</strong>. Un administrateur propose, le
    super-utilisateur tranche depuis le serveur — il n'a pas d'interface distante,
    et son accord s'inscrit au journal avant d'être appliqué.
    Décision&nbsp;: <code>selfrecover-su approve-request &lt;id&gt; "&lt;observation&gt;"</code>.
  </p>

  <?php if ($demandes): ?>
    <table class="adm"><tr><th>#</th><th>Demandeur</th><th>Cible</th><th>Motif</th><th>Déposée</th></tr>
      <?php foreach ($demandes as $d): ?>
        <tr>
          <td><?= (int) $d['id'] ?></td>
          <td>@<?= h($d['requester_username']) ?></td>
          <td>@<?= h($d['target_username']) ?></td>
          <td><?= h((string) $d['reason']) ?></td>
          <td><?= $dt((int) $d['created_at']) ?></td>
        </tr>
      <?php endforeach; ?>
    </table>
  <?php else: ?>
    <p class="muted">Aucune demande en attente.</p>
  <?php endif; ?>

  <div style="margin-top:14px;display:flex;gap:8px;flex-wrap:wrap;align-items:flex-start">
    <input id="promo-cible" type="text" placeholder="identifiant du compte" autocomplete="off"
           style="flex:0 0 190px;padding:7px 10px;border-radius:8px;border:1px solid var(--border);background:var(--card);color:inherit">
    <input id="promo-motif" type="text" placeholder="pourquoi ce compte doit être promu"
           style="flex:1 1 280px;padding:7px 10px;border-radius:8px;border:1px solid var(--border);background:var(--card);color:inherit">
    <button class="btn" id="promo-envoi">Déposer la demande</button>
  </div>
  <div id="promo-retour" class="muted" style="font-size:12.5px;margin-top:8px"></div>
</div>

<!-- Rapports red team -->
<div class="card">
  <h2>⚖️ Litiges — récupération niveau 3</h2>
  <p class="muted" style="margin-top:0;font-size:12.5px">Accepter n'ouvre aucun accès : la décision est tracée, la remise en main se fait hors ligne. Un bouton qui rendrait le compte serait exactement le chemin automatique que ce niveau existe pour éviter.</p>
  <?php if (!$disputes): ?><p class="muted">Aucun litige déposé.</p><?php else: ?>
  <table class="adm"><tr><th>Litige</th><th>Compte revendiqué</th><th>Statut</th><th>Ouvert</th><th>Actions</th></tr>
    <?php foreach ($disputes as $d): ?>
      <tr>
        <td><code><?= h((string) $d['dispute_number']) ?></code></td>
        <td>@<?= h((string) $d['username']) ?></td>
        <td><span class="tag-sm"><?= h((string) $d['status']) ?></span>
          <?php if ((int) ($d['init_collisions'] ?? 0) > 0): ?>
            <span class="tag-sm" style="color:var(--warn)" title="Plusieurs personnes ont ouvert une procédure pour ce compte">multi-demandeur ×<?= (int) $d['init_collisions'] ?></span>
          <?php endif; ?>
        </td>
        <td class="muted"><?= date('d/m H:i', (int) $d['created_at']) ?></td>
        <td>
          <?php if (in_array($d['status'], ['open', 'awaiting_admin'], true)): ?>
            <button class="btn btn-ghost js-decider" data-n="<?= h((string) $d['dispute_number']) ?>" data-v="grant" style="padding:3px 9px;font-size:12px;color:var(--acc)">Confirmer l'identité</button>
            <button class="btn btn-ghost js-decider" data-n="<?= h((string) $d['dispute_number']) ?>" data-v="refuse" style="padding:3px 9px;font-size:12px;color:var(--danger)">Refuser</button>
          <?php else: ?>
            <span class="muted" style="font-size:12px">—</span>
          <?php endif; ?>
        </td>
      </tr>
      <!--
        Le faisceau est affiché tel quel, sans total ni note globale : agréger
        ces faits en un chiffre ferait lire le chiffre à la place des faits.
      -->
      <tr><td colspan="5">
        <?php
          $sig     = $d['faisceau'] ?? [];
          $ctx     = $sig['contexte'] ?? [];
          $etats   = ['concorde' => '✅', 'diverge' => '❌', 'indisponible' => '—'];
          // Les trois libellés étaient au dictionnaire et ne passaient par
          // personne : l'arbitre anglophone lisait le faisceau en français.
          $libelle = ['annee_creation' => tc('Année de création'),
                      'mois_connexion' => tc('Dernière connexion (mois)'),
                      'frequence'      => tc('Fréquence d\'usage')];
        ?>
        <?php if (!$sig): ?>
          <span class="muted" style="font-size:12px">Faisceau pas encore soumis.</span>
        <?php else: ?>
          <div style="display:flex;gap:18px;flex-wrap:wrap;font-size:12.5px">
            <div style="flex:1;min-width:240px">
              <strong style="color:var(--acc)">Contexte</strong> <span class="muted">— ce que le serveur sait, sans que personne l'ait déclaré</span>
              <ul style="margin:4px 0 0;padding-left:18px">
                <li>Compte créé le <strong><?= h((string) ($ctx['compte_cree_le'] ?? '?')) ?></strong></li>
                <li>Dernière connexion : <strong><?= $ctx['derniere_connexion'] === null ? '<em>non enregistrée</em>' : h((string) $ctx['derniere_connexion']) ?></strong></li>
                <li>Connexions comptées : <strong><?= $ctx['nombre_connexions'] === null ? '<em>non enregistrées</em>' : (int) $ctx['nombre_connexions'] ?></strong></li>
                <li>Codes de niveau 2 restants : <strong><?= (int) ($ctx['codes_l2_restants'] ?? 0) ?></strong></li>
                <li>Refus sur ce compte (<?= h(\Pierroons\MySelfLab\RecoverL3::reglesDuGel($pdo)['fenetre']) ?>) : <strong><?= (int) ($ctx['refus_precedents'] ?? 0) ?></strong></li>
              </ul>
            </div>
            <div style="flex:1;min-width:240px">
              <strong style="color:var(--warn)">Déclaratif</strong> <span class="muted">— affirmé par le demandeur, devinable</span>
              <ul style="margin:4px 0 0;padding-left:18px">
                <?php foreach (($sig['declaratif'] ?? []) as $cle => $f): ?>
                  <?php // ⚠️ Trois états. « — » veut dire que le serveur n'a rien
                        // enregistré sur ce point : ce n'est PAS une divergence, et
                        // l'afficher comme un refus mettrait à charge une réponse
                        // honnête. C'est pour ça que le libellé le dit en toutes lettres. ?>
                  <li><?= $etats[$f['etat'] ?? ''] ?? '?' ?> <?= h($libelle[$cle] ?? (string) $cle) ?>
                    <span class="muted">— déclaré <strong><?= h((string) ($f['declare'] ?? '—')) ?></strong>
                    <?php if (($f['reel'] ?? null) === null): ?>
                      · <em>rien d'enregistré côté serveur</em>
                    <?php else: ?>
                      · réel <strong><?= h((string) $f['reel']) ?></strong>
                    <?php endif; ?></span></li>
                <?php endforeach; ?>
              </ul>
            </div>
          </div>
          <p class="muted" style="font-size:12px;margin:8px 0 0">
            <?php // Aucun décompte agrégé : ni note, ni score, ni « n/m concordants ».
                  // Un chiffre se lirait à la place des faits, et c'est un humain qui
                  // doit trancher ici. ?>
            <?php if (!empty($sig['avertissement'])): ?>⚠️ <?= h((string) $sig['avertissement']) ?><br><?php endif; ?>
            Demandeurs concurrents : <?= (int) ($d['init_collisions'] ?? 0) ?>
            <?php if (!empty($d['decided_by'])): ?> · tranché par <strong><?= h((string) $d['decided_by']) ?></strong><?php endif; ?>
            <?php if (!empty($d['gele_jusqu_a'])): ?> · 🧊 ouverture gelée jusqu'au <?= h(date('d/m/Y', (int) $d['gele_jusqu_a'])) ?> — <em>le compte, lui, fonctionne</em><?php endif; ?>
          </p>
        <?php endif; ?>
      </td></tr>
      <?php endforeach; ?>
  </table>
  <?php endif; ?>
</div>

<div class="card">
  <h2>📨 Rapports red team</h2>
  <?php if (!$reports): ?><p class="muted">Aucun rapport reçu.</p><?php else: ?>
  <table class="adm"><tr><th>#</th><th>Pseudo</th><th>Sévérité</th><th>Cible</th><th>Statut</th><th>Reçu</th><th>Actions</th></tr>
    <?php foreach ($reports as $r): ?>
      <tr>
        <td><?= (int) $r['id'] ?></td>
        <td><?= h((string) $r['handle']) ?: '<span class="muted">anonyme</span>' ?></td>
        <td><span class="tag-sm" style="color:<?= $sevColor[$r['severity']] ?? '#9aa9b6' ?>;border-color:<?= $sevColor[$r['severity']] ?? '#9aa9b6' ?>"><?= h($r['severity']) ?></span></td>
        <td><?= h((string) $r['target']) ?></td>
        <td><span class="tag-sm" style="color:<?= $statutColor[$r['status']] ?? '#9aa9b6' ?>;border-color:<?= $statutColor[$r['status']] ?? '#9aa9b6' ?>"><?= h($r['status']) ?></span></td>
        <td><?= $dt((int) $r['created_at']) ?></td>
        <td style="white-space:nowrap">
          <button class="btn btn-ghost mini js-voirrapport" data-id="<?= (int) $r['id'] ?>">🔓 lire</button>
          <button class="btn mini js-statut" data-id="<?= (int) $r['id'] ?>" data-status="valide">✓ valider</button>
          <button class="btn btn-ghost mini js-statut" data-id="<?= (int) $r['id'] ?>" data-status="rejete">✗</button>
          <div id="rep-<?= (int) $r['id'] ?>"></div>
        </td>
      </tr>
    <?php endforeach; ?>
  </table><?php endif; ?>
</div>

<script nonce="<?= nonce() ?>">
function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
function voirProfil(id,btn){
  const box=document.getElementById('prof-'+id);
  labPost('/api/admin.php',{action:'profile',account_id:id}).then(d=>{
    if(!d.ok){box.innerHTML='<div class="reveal">'+esc(d.message)+'</div>';return;}
    const p=d.profile.profil;
    const memoLigne = d.profile.memo_e2e
      ? '🎯 mémo : 🔒 chiffré E2E — illisible même pour l\'admin (aucune clé côté serveur)'
      : '🎯 mémo : (pas de coffre E2E)';
    const illisible = d.profile.profil_illisible
      ? '⚠️ profil illisible : il existe, mais le serveur ne sait pas l\'ouvrir — les champs ci-dessous sont vides pour cette raison\n'
      : '';
    box.innerHTML='<div class="reveal">'+illisible+memoLigne+'\nbio : '+(esc(p.bio)||'—')+'\nloc : '+(esc(p.localisation)||'—')+'\nlien : '+(esc(p.lien)||'—')+'</div>';
  });
}
function voirRapport(id,btn){
  const box=document.getElementById('rep-'+id);
  labPost('/api/admin.php',{action:'report',id:id}).then(d=>{
    if(!d.ok){box.innerHTML='<div class="reveal">'+esc(d.message)+'</div>';return;}
    const r=d.report;
    // Le contenu n'est PAS déchiffrable ici : la clé privée n'est pas sur ce
    // serveur, et c'est précisément la garantie faite aux chercheurs. Le panneau
    // affiche le bloc à copier ; le déchiffrement se fait hors ligne.
    if(!r.chiffre){ box.innerHTML='<div class="reveal">'+esc(r.pgp)+'</div>'; return; }
    box.innerHTML='<div class="reveal" style="font-size:11px;max-height:220px;overflow:auto">'+esc(r.pgp)+'</div>'
      +'<p class="muted" style="font-size:12px;margin:6px 0 0">Chiffré vers la clé du programme. '
      +'Pour lire : copier le bloc puis <code>gpg -d</code> sur une machine qui détient la clé privée — jamais ici.</p>'
      +'<p><button class="btn btn-ghost mini js-copierpgp">Copier le bloc</button></p>';
    const cp=box.querySelector('.js-copierpgp');
    if(cp) cp.addEventListener('click',function(){
      navigator.clipboard.writeText(r.pgp).then(function(){ cp.textContent='Copié ✓'; });
    });
  });
}
function statutRapport(id,status){
  labPost('/api/admin.php',{action:'report_status',id:id,status:status}).then(d=>{
    if(d.ok){location.reload();}
  });
}
// `jeton` : l'état du compte tel que la page l'a affiché ; le moteur refuse si un
// autre geste l'a changé depuis.
function modAction(id,op,vu,jeton){
  const invites={
    ban:'Motif du ban — une phrase de 40 caractères au moins, que le membre pourra lire :',
    lever:'Motif de la levée — exigé avant le plancher de la peine, facultatif ensuite. La peine s\'arrête, la récidive reste comptée :',
    pardon:'Motif de la grâce — exigé avant le plancher de la peine, facultatif ensuite. La grâce remet le compte au départ, récidive comprise :',
    prolonger:'Motif du rallongement — pourquoi la peine s\'allonge :',
    maintenir:'Motif du maintien — pourquoi la peine continue :',
    classer:'Motif du classement — pourquoi ce signalement n\'appelle aucun geste :',
    suspendre:'Motif de la suspension du vote — une phrase de 40 caractères au moins, inscrite au journal :',
    rendre:'Motif du retour du vote — facultatif :'
  };
  // Le moteur juge la durée : une saisie illisible part à 0, et il la refuse.
  let secondes=0;
  if(op==='prolonger'){
    const minutes=prompt('Durée à ajouter à la peine, en minutes :','10');
    if(minutes===null) return;
    secondes=Math.round(parseFloat(minutes)*60)||0;
  }
  if(op==='suspendre'){
    // Vide : la durée d'un ban d'arbitre.
    const minutes=prompt('Durée de la suspension, en minutes (vide : celle d\'un ban d\'arbitre) :','');
    if(minutes===null) return;
    secondes=Math.round(parseFloat(minutes)*60)||0;
  }
  const motif=prompt(invites[op]||'Motif :','');
  if(motif===null) return;
  labPost('/api/admin.php',{action:'moderate',account_id:id,op:op,motif:motif,vu:vu,jeton:jeton||null,secondes:secondes}).then(d=>{
    if(d.ok){ location.reload(); } else { alert(d.message||'Erreur'); }
  });
}
function repondreRecours(recours,issue,jeton){
  const libelles=['maintenir la peine','lever le reste de la peine','lever le reste et rendre le strike','lever le reste, rendre le strike et la réputation'];
  const motif=prompt('Réponse au recours — '+libelles[issue]+'. Le membre la lira : une phrase de 40 caractères au moins.','');
  if(motif===null) return;
  labPost('/api/admin.php',{action:'recours',recours:recours,issue:issue,motif:motif,jeton:jeton}).then(d=>{
    if(d.ok){ location.reload(); } else { alert(d.message||'Erreur'); }
  });
}
document.querySelectorAll('.js-voirprofil').forEach(b=>b.addEventListener('click',()=>voirProfil(+b.dataset.id,b)));
document.querySelectorAll('.js-voirrapport').forEach(b=>b.addEventListener('click',()=>voirRapport(+b.dataset.id,b)));
document.querySelectorAll('.js-statut').forEach(b=>b.addEventListener('click',()=>statutRapport(+b.dataset.id,b.dataset.status)));
// Le signal affiché et son compte de détections : le moteur refuse s'il a été redétecté depuis.
document.querySelectorAll('.js-modaction').forEach(b=>b.addEventListener('click',()=>modAction(+b.dataset.id,b.dataset.op,
  b.dataset.signal?{signal:+b.dataset.signal,detections:+b.dataset.det}:null, b.dataset.jeton?JSON.parse(b.dataset.jeton):null)));
document.querySelectorAll('.js-recours').forEach(b=>b.addEventListener('click',()=>repondreRecours(+b.dataset.recours,+b.dataset.issue,
  JSON.parse(b.dataset.jeton))));

function deciderDispute(num, decision){
  // Confirmer n'ouvre AUCUN accès : la décision est enregistrée, et c'est le
  // propriétaire qui repose ensuite ses secrets depuis son fil de litige.
  if(!confirm(decision==='grant'
      ? 'Confirmer l\'identité pour '+num+' ?\n\nCela n\'ouvre pas le compte : le propriétaire reposera lui-même ses secrets.'
      : 'Refuser la demande '+num+' ?')) return;
  labPost('/api/admin_dispute_decide.php',{dispute_number:num,decision:decision}).then(d=>{
    if(d.ok) location.reload(); else alert(d.message||'Échec');
  });
}
function deposerPromotion(){
  var cible = document.getElementById('promo-cible').value.trim();
  var motif = document.getElementById('promo-motif').value.trim();
  var out = document.getElementById('promo-retour');
  out.textContent = '…';
  labPost('/api/admin_request_promotion.php',{target:cible,reason:motif}).then(d=>{
    out.textContent = d.message || (d.ok ? 'Demande déposée.' : 'Échec.');
    out.style.color = d.ok ? 'var(--ok, #3fb98c)' : 'var(--danger)';
    if(d.ok) setTimeout(()=>location.reload(), 1200);
  });
}
document.getElementById('promo-envoi').addEventListener('click', deposerPromotion);

document.querySelectorAll('.js-decider').forEach(b=>b.addEventListener('click',()=>deciderDispute(b.dataset.n,b.dataset.v)));
</script>
<?php render_footer(); ?>

<?php
declare(strict_types=1);
require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/profile.php';
require_once __DIR__ . '/../lib/moderate.php';
require_once __DIR__ . '/../lib/memo_vault.php';
require_once __DIR__ . '/../lib/dm.php';
require_once __DIR__ . '/../lib/layout.php';

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Profile;
use Pierroons\MySelfLab\Moderate;
use Pierroons\MySelfLab\MemoVault;
use Pierroons\MySelfLab\DM;
use Pierroons\MySelfLab\Auth;

$pdo = Db::pdo();
$account = Auth::currentAccount($pdo);

// Libellés JS partagés par les deux vues (profil d'un membre / son propre espace).
// Une seule source : la vue publique se terminant par un exit, dupliquer la liste
// garantissait qu'une clé ajoutée d'un côté manquerait de l'autre.
$prfJs = json_encode(['saved'=>t('prf.js.saved'),'required'=>t('prf.js.required'),'weakpass'=>t('prf.js.weakpass'),'created'=>t('prf.js.created'),'deriving'=>t('prf.js.deriving'),'sealing'=>t('prf.js.sealing'),'oldvault'=>t('prf.js.oldvault'),'decrypted'=>t('prf.js.decrypted'),'locked'=>t('prf.js.locked'),'saved2'=>t('prf.js.saved2'),'err'=>t('log.error')], JSON_UNESCAPED_UNICODE);

// Vue publique d'un membre : ?u=username
$voirUsername = $_GET['u'] ?? null;
if ($voirUsername !== null) {
    $vue = Profile::getByUsername($pdo, $voirUsername);
    render_header('Profil @' . $voirUsername, $account);
    if (!$vue) {
        echo '<div class="card"><p class="muted">Membre introuvable.</p></div>';
    } else {
        $p = $vue['profil'];
        // Récupère l'account_id + réputation du membre vu
        $stmt = $pdo->prepare('SELECT id FROM accounts WHERE username = ?');
        $stmt->execute([strtolower($vue['username'])]);
        $memberId = (int) $stmt->fetchColumn();
        $stmt->closeCursor();
        $rep = Moderate::getReputation($pdo, $memberId);
        $repScore = $rep['reputation'];
        $repPct = (int) round($repScore / Moderate::config()->reputationMax * 100);
        $repColor = palier_reputation($repScore)['couleur'];   // même source que le libellé et le seuil
        $mine = $account ? Moderate::userVote($pdo, (int) $account['id'], 'member', $memberId) : null;
        $isSelf = $account && (int) $account['id'] === $memberId;
        // La réputation est publique — elle sert à décider de faire confiance,
        // c'est l'objet d'une modération communautaire. L'état de sanction ne
        // l'est pas : « banni jusqu'au <date et heure> », la perte du droit de
        // vote et la convalescence disent ce qu'un tiers a fait et quand il en
        // sortira. L'intéressé le voit sur son propre profil, un admin partout.
        $voitLesSanctions = $isSelf || ($account && !empty($account['is_admin']));
        [$canVote, $whyNot] = $account ? Moderate::canVote($pdo, (int) $account['id']) : [false, ''];
        ?>
        <h1>@<?= h($vue['username']) ?></h1>
        <div class="card">
            <?php
              // 🔑 Sous le seuil de sanction, le palier remplace le nombre : à 0 la
              // valeur publique DISAIT « banni en ce moment », et la barre
              // ci-dessous le montrait sans qu'on lise le chiffre. L'intéressé et
              // un arbitre gardent la valeur exacte — ils ont déjà le droit de
              // voir l'état lui-même.
              // Les paliers et la règle « sous le seuil, pas de chiffre » vivent
              // dans `palier_reputation()`, source unique des quatre seuils.
              $palier = palier_reputation($repScore);
              $montrerLeChiffre = $palier['chiffrable'] || $voitLesSanctions;
              $repTexte = $montrerLeChiffre
                  ? '★ ' . $repScore . '/' . Moderate::config()->reputationMax
                  : h($palier['libelle']);
              // La barre dirait le nombre que le texte vient de taire.
              $repLargeur = $montrerLeChiffre ? $repPct : 100;
            ?>
          <p style="margin-top:0"><strong><?= h(t('prf.rep')) ?></strong> · <span style="color:<?= $repColor ?>;font-weight:700"><?= $repTexte ?></span>
            <?php if ($voitLesSanctions): ?>
              <?php if ($rep['banned']): ?><span style="color:#d96459"> · <?= h(sprintf(t('prf.banned.until'), Moderate::finDeBan($rep))) ?></span><?php endif; ?>
              <?php if (!$rep['voting_rights']): ?><span style="color:#d4a056"> · <?= h(t('prf.novote')) ?></span><?php endif; ?>
              <?php if ($rep['convalescent']): ?><span style="color:#d4a056"> · <?= h(t('prf.convalescent')) ?></span><?php endif; ?>
            <?php endif; ?>
          </p>
          <div style="height:8px;background:var(--elev);border-radius:4px;overflow:hidden;margin-bottom:14px">
            <div style="height:100%;width:<?= $repLargeur ?>%;background:<?= $repColor ?>"></div>
          </div>
          <?php if ($account && !$isSelf): ?>
            <div id="vmsg"></div>
            <button class="btn js-votembr" data-mid="<?= $memberId ?>" data-val="1" <?= (!$canVote || $mine !== null) ? 'disabled' : '' ?> style="padding:6px 14px"><?= h(t('prf.support')) ?></button>
            <button class="btn btn-ghost js-votembr" data-mid="<?= $memberId ?>" data-val="-1" <?= (!$canVote || $mine !== null) ? 'disabled' : '' ?> style="padding:6px 14px"><?= h(t('prf.report')) ?></button>
            <?php if ($mine !== null): ?><span class="muted" style="margin-left:8px"><?= h(t('prf.voted', $mine === 1 ? '▲' : '▼')) ?></span><?php endif; ?>
            <?php if (!$canVote && $whyNot): ?><p class="muted" style="margin-top:8px">⚠ <?= h($whyNot) ?></p><?php endif; ?>
            <?php $bloque = DM::aBloque($pdo, (int) $account['id'], $memberId); ?>
            <p style="margin:10px 0 0"><button class="btn btn-ghost js-bloquer" data-membre="<?= h($vue['username']) ?>" data-action="<?= $bloque ? 'debloquer' : 'bloquer' ?>" style="padding:4px 12px;font-size:12px"><?= h(t($bloque ? 'prf.unblock' : 'prf.block')) ?></button></p>
          <?php endif; ?>
        </div>
        <div class="card">
          <?php if ($vue['illisible']): ?><p class="muted" style="margin-top:0"><?= h(t('prf.illisible.vue')) ?></p><?php endif; ?>
          <p style="margin-top:0"><strong>Bio</strong><br><?= h($p['bio']) ?: '<span class="muted">—</span>' ?></p>
          <p><strong>Localisation</strong><br><?= h($p['localisation']) ?: '<span class="muted">—</span>' ?></p>
          <p><strong>Lien</strong><br><?php
            if ($p['lien'] === '') { echo '<span class="muted">—</span>'; }
            elseif (Profile::lienSur($p['lien'])) { echo '<a href="' . h($p['lien']) . '" rel="noopener nofollow">' . h($p['lien']) . '</a>'; }
            else { echo h($p['lien']); /* schéma non sûr : jamais cliquable */ }
          ?></p>
        </div>
        <?php if ($account && !$isSelf && $canVote) { render_vote_reason_dialog(); } ?>
        <script nonce="<?= nonce() ?>">
const PRF = <?= $prfJs ?>;
        function voteMembre(id, value, reason, code){
          labPost('/api/vote.php',{target_type:'member',target_id:id,value:value,reason:reason||null,reason_code:code||null}).then(d=>{
            if(d.ok){ location.reload(); }
            else{ document.getElementById('vmsg').innerHTML='<div class="toast err">'+(d.message||PRF.err)+'</div>'; }
          });
        }
        document.querySelectorAll('.js-bloquer').forEach(function(b){
          b.addEventListener('click', function(){
            labPost('/api/dm_block.php',{action:b.dataset.action,membre:b.dataset.membre}).then(d=>{
              if(d.ok){ location.reload(); }
              else{ document.getElementById('vmsg').innerHTML='<div class="toast err">'+(d.message||PRF.err)+'</div>'; }
            });
          });
        });
        document.querySelectorAll('.js-votembr').forEach(function(b){
          b.addEventListener('click', function(){
            const mid = +b.dataset.mid, val = +b.dataset.val;
            if (val === 1 || typeof demanderMotif !== 'function') { voteMembre(mid, val); return; }
            demanderMotif(function(texte, code){ voteMembre(mid, -1, texte, code); });
          });
        });
        </script>
        <?php
    }
    render_footer();
    exit;
}

// Édition de son propre profil
if (!$account) {
    header('Location: /login.php');
    exit;
}
$lu = Profile::lire($pdo, (int) $account['id']);
$p = $lu['champs'];
$profilIllisible = $lu['illisible'];
$myId = (int) $account['id'];

// Mon état de modération
$rep = Moderate::getReputation($pdo, $myId);
$repScore = $rep['reputation'];
$repPct = (int) round($repScore / Moderate::config()->reputationMax * 100);
$repColor = palier_reputation($repScore)['couleur'];   // même source que le libellé et le seuil
// Son propre profil : le chiffre reste, il a le droit de le voir. Seul le
// libellé vient de la source commune, pour que les quatre seuils n'aient qu'un
// endroit — ils étaient recopiés ici avec un 5 en dur.
$repLabel = palier_reputation($repScore)['libelle'];
// Activité
$cnt = function (string $sql) use ($pdo, $myId): int {
    $s = $pdo->prepare($sql);
    $s->execute([$myId]);
    return (int) $s->fetchColumn();
};
$nbPosts      = $cnt('SELECT COUNT(*) FROM posts WHERE account_id = ?');
$nbThreads    = $cnt('SELECT COUNT(*) FROM threads WHERE account_id = ?');
// Ses votes émis comptent tous : un vote croisé ou annulé qui sortirait du compte
// dirait à son auteur ce qu'en a fait le moteur (`userVote()` le rend de même).
$nbVotesEmis  = $cnt('SELECT COUNT(*) FROM mod_votes WHERE voter_id = ?');
// Ses votes reçus sont ceux qui ont porté, dont il lit les motifs : au croisement,
// le compte ne bouge pas (`votesRecus()`).
$nbVotesRecus = Moderate::votesRecus($pdo, $myId);
[$canVote, $whyNot] = Moderate::canVote($pdo, $myId);

// 🔑 L'âge de la passphrase de secours. Il INFORME — rien n'expire, et c'est une
// décision : une passphrase de récupération sert quand tout le reste est perdu,
// parfois des années après, et une échéance la tuerait au moment précis où elle
// sert, sans que personne puisse le savoir avant d'essayer. Il n'y a pas d'email
// pour prévenir, c'est tout le propos du protocole.
//
// ⚠️ `null` se dit, il ne se remplace pas par zéro : un compte antérieur à la
// colonne ne sait pas quand sa passphrase a été émise, et afficher « émise il y a
// 56 ans » serait un fait inventé.
$sPass = $pdo->prepare('SELECT pass_emise_le FROM accounts WHERE id = ?');
$sPass->execute([$myId]);
$passEmiseLe = $sPass->fetchColumn();
$sPass->closeCursor();
$passEmiseLe = ($passEmiseLe === false || $passEmiseLe === null) ? null : (int) $passEmiseLe;
$passAgeJours = $passEmiseLe === null ? null : intdiv(max(0, time() - $passEmiseLe), 86400);

render_header(t('prf.title'), $account);
?>
<h1>Mon espace — @<?= h($account['username']) ?></h1>

<!-- Passphrase de secours : une date qui informe, jamais qui expire -->
<div class="card">
  <h2 style="margin-top:0"><?= h(t('prf.pass.h2')) ?></h2>
<?php if ($passEmiseLe === null): ?>
  <p class="muted" style="margin:0"><?= h(t('prf.pass.inconnue')) ?></p>
<?php else: ?>
  <p style="margin:0 0 6px"><strong><?= h(sprintf(t('prf.pass.age'), $passAgeJours)) ?></strong>
     <span class="muted">— <?= h(gmdate('d/m/Y', $passEmiseLe)) ?></span></p>
  <?php if ($passAgeJours >= 730): ?>
  <p class="muted" style="margin:0;font-size:13px">⏳ <?= h(t('prf.pass.ancienne')) ?></p>
  <?php endif; ?>
<?php endif; ?>
  <p class="muted" style="margin:8px 0 0;font-size:13px"><?= h(t('prf.pass.jamais')) ?></p>
</div>

<!-- Panel modération -->
<div class="card">
  <h2 style="margin-top:0"><?= t('prf.mod.h2') ?></h2>
  <p style="margin:0 0 6px"><span style="color:<?= $repColor ?>;font-weight:700;font-size:18px">★ <?= $repScore ?>/<?= Moderate::config()->reputationMax ?></span>
     <span class="cat-pill" style="color:<?= $repColor ?>;border-color:<?= $repColor ?>;margin-left:8px"><?= $repLabel ?></span></p>
  <div style="height:9px;background:var(--elev);border-radius:5px;overflow:hidden;margin:8px 0 14px">
    <div style="height:100%;width:<?= $repPct ?>%;background:<?= $repColor ?>"></div>
  </div>
  <div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px;font-size:13px">
    <div><span class="muted"><?= h(t('prf.mod.right')) ?></span><br><strong style="color:<?= $canVote ? 'var(--acc)' : 'var(--warn)' ?>"><?= $canVote ? t('prf.mod.active') : '✗ '. t($rep['voting_rights'] ? 'prf.mod.limited' : 'prf.mod.removed') ?></strong></div>
    <div><span class="muted"><?= h(t('prf.mod.strikes')) ?></span><br><strong><?= $rep['strikes'] ?></strong></div>
    <div><span class="muted"><?= h(t('prf.mod.status')) ?></span><br><strong style="color:<?= $rep['banned'] ? 'var(--danger)' : 'var(--acc)' ?>"><?= $rep['banned'] ? h(sprintf(t('prf.banned.until'), Moderate::finDeBan($rep))) : t('prf.mod.st.active') ?></strong></div>
  </div>
  <?php if ($rep['banned']): ?>
    <div style="margin:14px 0 0;padding:10px 12px;border-left:3px solid #d96459;background:var(--elev);border-radius:0 6px 6px 0">
      <strong style="color:#d96459"><?= h(t('prf.mod.ban.h')) ?></strong>
      <p class="muted" style="margin:4px 0 0;font-size:13px"><?= h(sprintf(
          t('prf.mod.ban.txt'),
          Moderate::finDeBan($rep),
          $rep['ban_origine'] === 'auto' ? t('prf.mod.ban.auto') : (string) $rep['ban_motif']
      )) ?></p>
    </div>
  <?php endif; ?>
  <?php
    // Le recours : la peine la plus récente que le membre peut contester, et ce qu'il a
    // déjà déposé, avec la réponse. Une reprise oubliée sur le site les rend illisibles :
    // le bloc se tait, la page reste.
    try {
        $aContester = array_values(array_filter(Moderate::recoursPossibles($pdo, $myId), static fn (array $p): bool => $p['rang'] !== null))[0] ?? null;
        $mesRecours = Moderate::recoursDe($pdo, $myId, 5);
    } catch (\Pierroons\SelfModerate\RepriseManquante) {
        $aContester = null;
        $mesRecours = [];
    }
  ?>
  <?php
    // Une peine se nomme par son heure de début ; une peine automatique, ramenée au jour,
    // par son jour et sa fin affichée : deux peines du même jour restent distinctes.
    $nomDePeine = static fn (?string $origine, int $debut, int $jusqua): string => $origine === 'auto'
        ? sprintf(t('prf.mod.rec.peine_auto'), date('d/m/Y', $debut), date('d/m/Y H:i', $jusqua))
        : date('d/m/Y H:i', $debut);
  ?>
  <?php if ($aContester !== null || $mesRecours): ?>
    <div style="margin:14px 0 0;padding:10px 12px;border-left:3px solid var(--acc);background:var(--elev);border-radius:0 6px 6px 0">
      <strong><?= h(t('prf.mod.rec.h')) ?></strong>
      <?php foreach ($mesRecours as $mr): ?>
        <p class="muted" style="margin:6px 0 0;font-size:13px"><?php if ($mr['clos_cause'] === null): ?>
          <?= h(sprintf(t('prf.mod.rec.attente'), date('d/m/Y H:i', $mr['depose_le']), $nomDePeine($mr['peine_origine'], $mr['peine_le'], $mr['peine_jusqu_a']), date('d/m/Y H:i', $mr['attendu_le']))) ?>
        <?php elseif ($mr['clos_cause'] === 'sans_objet'): ?>
          <?= h(sprintf(t('prf.mod.rec.sansobjet'), date('d/m/Y H:i', $mr['depose_le']))) ?>
        <?php else:
          // Ce que la réponse a réellement fait, pas le libellé de l'issue choisie ; une
          // réponse qui n'a rien fait a été devancée par un recours précédent, ou n'avait
          // rien à rendre.
          $fait = array_keys(array_filter($mr['applique'] ?? []));
          $effet = match (true) {
              (int) $mr['issue'] === 0 => t('prf.mod.rec.maintenue'),
              $fait !== [] => implode(', ', array_map(static fn (string $f): string => t('prf.mod.rec.fait.' . $f), $fait)),
              (int) $mr['issue'] <= $mr['deja'] => t('prf.mod.rec.dejaaccorde'),
              default => t('prf.mod.rec.rienarendre'),
          };
        ?>
          <?= h(sprintf(t('prf.mod.rec.repondu'), date('d/m/Y H:i', $mr['depose_le']), $nomDePeine($mr['peine_origine'], $mr['peine_le'], $mr['peine_jusqu_a']), date('d/m/Y H:i', (int) $mr['repondu_le']), (string) $mr['arbitre'], $effet, (string) $mr['reponse'])) ?>
        <?php endif; ?></p>
      <?php endforeach; ?>
      <?php if ($aContester !== null): ?>
        <p class="muted" style="margin:8px 0 6px;font-size:13px"><?= h(sprintf(
            t('prf.mod.rec.form'),
            $nomDePeine($aContester['origine'], (int) $aContester['debut'], Moderate::finAffichee((int) $aContester['echeance'], $aContester['origine'])),
            t($aContester['rang'] === 2 ? 'prf.mod.rec.rang2' : 'prf.mod.rec.rang1'),
            date('d/m/Y H:i', (int) $aContester['fenetre_fin'])
        )) ?></p>
        <textarea id="recours-texte" rows="3" style="width:100%" maxlength="1000"></textarea>
        <button class="btn mini" id="recours-deposer" data-peine="<?= (int) $aContester['peine'] ?>"><?= h(t('prf.mod.rec.btn')) ?></button>
      <?php endif; ?>
    </div>
  <?php endif; ?>
  <?php if (!$canVote && $whyNot): ?>
    <p class="muted" style="margin:12px 0 0">⚠ <?= h($whyNot) ?></p>
  <?php endif; ?>
  <?php if ($rep['convalescent']): ?>
    <div style="margin:14px 0 0;padding:10px 12px;border-left:3px solid #d4a056;background:var(--elev);border-radius:0 6px 6px 0">
      <strong style="color:#d4a056"><?= h(t('prf.mod.conv.h')) ?></strong>
      <p class="muted" style="margin:4px 0 0;font-size:13px"><?php $r = Moderate::regles(); ?><?= h(sprintf(t('prf.mod.conv.txt'), $r['sortie'], $r['convalescence'])) ?></p>
    </div>
  <?php endif; ?>
  <?php
  // Un épisode de meute consigné avant la 0.9.0. Visible sur son propre profil
  // seulement : ailleurs, une pastille « a fait partie d'une meute » serait une
  // peine publique que personne n'a décidée.
  $rangMeute = Moderate::rangDe($pdo, $myId);
  if ($rangMeute > 0): ?>
    <div style="margin:14px 0 0;padding:10px 12px;border-left:3px solid #d96459;background:var(--elev);border-radius:0 6px 6px 0">
      <strong style="color:#d96459"><?= h(t('prf.mod.meute.h')) ?></strong>
      <p class="muted" style="margin:4px 0 0;font-size:13px"><?= h(t('prf.mod.meute.warn')) ?></p>
    </div>
  <?php endif; ?>
  <?php if ($rep['vote_muted']): ?>
    <div style="margin:14px 0 0;padding:10px 12px;border-left:3px solid #d96459;background:var(--elev);border-radius:0 6px 6px 0">
      <strong style="color:#d96459"><?= h(t('prf.mod.suspension.h')) ?></strong>
      <p class="muted" style="margin:4px 0 0;font-size:13px"><?= h(sprintf(t('prf.mod.suspension'), date('d/m/Y H:i', $rep['vote_muted_until']))) ?></p>
    </div>
  <?php endif; ?>
</div>

<?php $motifs = Moderate::reasonsFor($pdo, $myId); ?>
<div class="card">
  <h2 style="margin-top:0"><?= t('prf.reasons.h2') ?></h2>
  <p class="muted" style="margin:0 0 12px;font-size:13px"><?= h(t('prf.reasons.anon')) ?></p>
  <?php if (!$motifs): ?>
    <p class="muted" style="margin:0"><?= h(t('prf.reasons.empty')) ?></p>
  <?php else: ?>
    <?php foreach ($motifs as $m): ?>
      <div style="padding:8px 0;border-top:1px solid var(--border)">
        <span style="color:<?= (int) $m['value'] === 1 ? 'var(--acc)' : 'var(--warn)' ?>"><?= (int) $m['value'] === 1 ? '▲' : '▼' ?></span>
        <?php if ($m['reason_code']): ?><span class="cat-pill"><?= h(t('vote.reason.' . $m['reason_code'])) ?></span><?php endif; ?>
        <span class="muted" style="font-size:12px;margin-left:6px"><?= h((string) $m['jour']) ?></span>
        <p style="margin:6px 0 0"><?= h((string) $m['reason']) ?></p>
      </div>
    <?php endforeach; ?>
  <?php endif; ?>
</div>

<!-- Panel activité -->
<div class="card">
  <h2 style="margin-top:0"><?= t('prf.act.h2') ?></h2>
  <div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px;font-size:13px">
    <div><span class="muted"><?= h(t('prf.act.threads')) ?></span><br><strong style="font-size:18px"><?= $nbThreads ?></strong></div>
    <div><span class="muted"><?= h(t('prf.act.posts')) ?></span><br><strong style="font-size:18px"><?= $nbPosts ?></strong></div>
    <div><span class="muted"><?= h(t('prf.act.given')) ?></span><br><strong style="font-size:18px"><?= $nbVotesEmis ?></strong></div>
    <div><span class="muted"><?= h(t('prf.act.got')) ?></span><br><strong style="font-size:18px"><?= $nbVotesRecus ?></strong></div>
  </div>
  <p style="margin:12px 0 0"><a href="/profile.php?u=<?= h($account['username']) ?>"><?= h(t('prf.act.public')) ?></a></p>
</div>

<h2 style="margin-top:24px"><?= t('prf.edit.h2') ?> <span class="cat-pill" style="color:var(--warn);border-color:var(--warn)"><?= h(t('prf.edit.tag')) ?></span></h2>
<p class="muted" style="background:rgba(212,160,86,.10);border:1px solid rgba(212,160,86,.35);border-radius:8px;padding:10px 13px">
  <?= t('prf.public.warn') ?></p>
<?php $gele = $rep['banned'] ? ' disabled' : ''; ?>
<div class="card" style="max-width:560px">
  <div id="msg"></div>
  <?php if ($rep['banned']): ?><p class="muted" style="margin-top:0;color:#d96459"><?= h(sprintf(t('prf.edit.banni'), Moderate::finDeBan($rep))) ?></p><?php endif; ?>
  <?php if ($profilIllisible): ?>
    <p style="color:var(--danger)"><?= h(t('prf.illisible')) ?></p>
    <label class="muted"><input type="checkbox" id="remplacer-illisible"> <?= h(t('prf.illisible.remplacer')) ?></label>
  <?php endif; ?>
  <div class="field"><label>Bio</label><textarea id="bio" rows="3"<?= $gele ?>><?= h($p['bio']) ?></textarea></div>
  <div class="field"><label>Localisation</label><input id="localisation" value="<?= h($p['localisation']) ?>"<?= $gele ?>></div>
  <div class="field"><label>Lien (site, blog…)</label><input id="lien" value="<?= h($p['lien']) ?>" placeholder="https://…"<?= $gele ?>></div>
  <button class="btn" id="btn-saveprofil"<?= $gele ?>>Enregistrer le profil public</button>
</div>

<?php $vaultExiste = \Pierroons\MySelfLab\MemoVault::exists($pdo, $myId); ?>
<h2 style="margin-top:24px"><?= t('prf.memo.h2') ?></h2>
<p class="muted"><?= t('prf.memo.note') ?></p>
<div class="card" style="max-width:600px;border-color:var(--danger)">
  <div id="msgmemo"></div>

  <!-- État A : aucun coffre → création -->
  <div id="memo-create" style="display:<?= $vaultExiste ? 'none' : 'block' ?>">
    <p style="margin:0 0 10px;padding:8px 11px;background:rgba(63,185,140,.08);border-left:3px solid var(--acc);border-radius:5px;font-size:12.5px;color:var(--txt2)"><?= t('prf.memo.create_once') ?></p>
    <p class="muted" style="margin-top:0"><?= t('prf.memo.create') ?></p>
    <div class="field"><label><?= h(t('prf.memo.pw')) ?> <span style="text-transform:none;font-weight:400;color:var(--muted)"><?= h(t('prf.memo.pw_hint')) ?></span></label><input type="password" id="c-pw" autocomplete="off"></div>
    <div class="field"><label><?= h(t('prf.memo.pass')) ?> <span style="text-transform:none;font-weight:400;color:var(--muted)"><?= h(t('prf.memo.pass_hint')) ?></span></label><input type="password" id="c-pass" autocomplete="off" placeholder="<?= h(t('prf.memo.pass_ph')) ?>"><span class="muted" style="font-size:11px"><?= h(t('prf.memo.pass_note')) ?></span></div>
    <!-- Le mémo ne s'écrit PAS ici : cet écran ne fait que sceller le coffre.
         Champ conservé masqué — createVault() attend un texte initial. -->
    <textarea id="c-memo" style="display:none"></textarea>
    <button class="btn" id="btn-memocreer"><?= h(t('prf.memo.btncreate')) ?></button>
  </div>

  <!-- État B : coffre existant → déverrouillage -->
  <div id="memo-locked" style="display:<?= $vaultExiste ? 'block' : 'none' ?>">
    <p style="margin-top:0"><?= h(t('prf.memo.locked')) ?></p>
    <div class="field"><label><?= h(t('prf.memo.pw')) ?></label><input type="password" id="u-pw" autocomplete="off"></div>
    <button class="btn" id="btn-memodev"><?= h(t('prf.memo.unlock')) ?></button>
    <button class="btn btn-ghost" id="btn-memoforgot"><?= h(t('prf.memo.forgot')) ?></button>
    <div id="memo-recover" style="display:none;margin-top:12px">
      <div class="field"><label>Passphrase de secours</label><input type="password" id="r-pass" autocomplete="off"></div>
      <button class="btn" id="btn-memorecup"><?= h(t('prf.memo.recover')) ?></button>
    </div>
  </div>

  <!-- État C : déverrouillé → édition -->
  <div id="memo-open" style="display:none">
    <div class="field"><label><?= h(t('prf.memo.decrypted')) ?></label><textarea id="o-memo" rows="14" autocomplete="off" autocorrect="off" spellcheck="false" style="resize:vertical;min-height:220px;line-height:1.6"></textarea></div>
    <button class="btn" id="btn-memosave"><?= h(t('prf.memo.save')) ?></button>
    <button class="btn btn-ghost" id="btn-memolock">Verrouiller</button>
  </div>
</div>
<script nonce="<?= nonce() ?>">
// ⚠️ PRF était défini uniquement dans la branche « profil d'un autre membre »,
// qui se termine par un exit. Sur son propre espace cette branche ne s'exécute
// pas : toutes les fonctions du mémo référençaient donc un objet inexistant, et
// la première à en avoir besoin échouait sur « PRF is not defined ».
const PRF = <?= $prfJs ?>;
// Le dépôt d'un recours : le texte part tel quel, le moteur le contrôle comme un motif.
const boutonRecours = document.getElementById('recours-deposer');
if (boutonRecours) {
  boutonRecours.addEventListener('click', () => {
    labPost('/api/recours.php', {peine: +boutonRecours.dataset.peine, texte: document.getElementById('recours-texte').value}).then(d => {
      if (d.ok) { location.reload(); } else { alert(d.message || PRF.err); }
    });
  });
}
function enregistrer(){
  const casseIllisible = document.getElementById('remplacer-illisible');
  labPost('/api/profile_save.php',{
    bio:document.getElementById('bio').value,
    localisation:document.getElementById('localisation').value,
    lien:document.getElementById('lien').value,
    remplacer_illisible: casseIllisible ? casseIllisible.checked : false
  }).then(d=>{
    document.getElementById('msg').innerHTML = d.ok
      ? '<div class="toast ok">'+PRF.saved+'</div>'
      : '<div class="toast err">'+(d.message||'Erreur')+'</div>';
  });
}
document.getElementById('btn-saveprofil').addEventListener('click', enregistrer);
</script>

<!-- Mémo E2E : toute la crypto est ici, côté navigateur. argon2id.js avant
     sr-kdf.js, et les deux avant e2e-memo.js, qui dérive par srKdfDeriver. -->
<script src="/js/argon2id.js"></script>
<script src="/js/sr-kdf.js"></script>
<script src="/js/e2e-memo.js"></script>
<script nonce="<?= nonce() ?>">
let _vaultKeyB64 = null; // vault_key déverrouillée, en mémoire de page uniquement
const memoMsg = (ok, txt) => { document.getElementById('msgmemo').innerHTML =
  '<div class="toast '+(ok?'ok':'err')+'">'+txt+'</div>'; };
const show = (id, on) => document.getElementById(id).style.display = on ? 'block' : 'none';

async function memoCreer(btn){
  const pw=document.getElementById('c-pw').value, pass=document.getElementById('c-pass').value, memo=document.getElementById('c-memo').value;
  // Le mémo n'est plus demandé ici : cet écran scelle le coffre, on écrit ensuite.
  if(!pw||!pass){ return memoMsg(false,PRF.required); }
  // Garde-fou : passphrase de récupération FORTE (≥4 mots, ≥16 car.) — c'est le wrap volable/bruteforçable offline
  const mots = pass.trim().split(/\s+/).filter(Boolean);
  if(mots.length < 4 || pass.trim().length < 16){
    return memoMsg(false,PRF.weakpass);
  }
  btn.disabled=true; memoMsg(true,PRF.sealing);
  try{
    const blobs = await E2EMemo.createVault(pw, pass, memo);
    const cle = blobs._vaultKeyB64; delete blobs._vaultKeyB64;   // ne part jamais au serveur
    const d = await labPost('/api/memo_vault.php', blobs);
    if(!d.ok){ throw new Error(d.message||'Erreur serveur'); }
    memoMsg(true,PRF.created);
    // Coffre scellé → on enchaîne sur l'écriture. Redemander le mot de passe
    // à l'instant où l'utilisateur vient de le saisir n'apporterait rien.
    _vaultKeyB64 = cle;
    document.getElementById('o-memo').value = '';
    show('memo-create',false); show('memo-locked',false); show('memo-open',true);
    document.getElementById('o-memo').focus();
  }catch(e){ memoMsg(false,e.message); } finally{ btn.disabled=false; }
}

async function _ouvrir(secret, which, btn){
  btn.disabled=true; memoMsg(true,PRF.deriving);
  try{
    const r = await fetch('/api/memo_vault.php').then(x=>x.json());
    if(!r.ok||!r.exists){ throw new Error('Coffre introuvable.'); }
    const out = await E2EMemo.unlock(secret, r.vault, which);
    _vaultKeyB64 = out.vaultKeyB64;
    document.getElementById('o-memo').value = out.memo;
    show('memo-locked',false); show('memo-recover',false); show('memo-open',true);
    memoMsg(true,PRF.decrypted);
  }catch(e){
    memoMsg(false, e.message==='secret_incorrect' ? 'Secret incorrect.'
      : e.message==='coffre_ancien' ? PRF.oldvault : e.message);
  }finally{ btn.disabled=false; }
}
const memoDeverrouiller = (btn) => _ouvrir(document.getElementById('u-pw').value,'pw',btn);
const memoRecuperer     = (btn) => _ouvrir(document.getElementById('r-pass').value,'rec',btn);

async function memoEnregistrer(btn){
  if(!_vaultKeyB64){ return memoMsg(false,PRF.locked); }
  btn.disabled=true;
  try{
    const upd = await E2EMemo.reEncryptMemo(_vaultKeyB64, document.getElementById('o-memo').value);
    const d = await labPost('/api/memo_vault.php', {action:'update_memo', memo_iv:upd.memo_iv, memo_ct:upd.memo_ct});
    memoMsg(d.ok, d.ok ? PRF.saved2 : (d.message||'Erreur'));
  }catch(e){ memoMsg(false,e.message); } finally{ btn.disabled=false; }
}
function memoVerrouiller(avecMessage){
  _vaultKeyB64 = null;
  var o = document.getElementById('o-memo'); if (o) o.value = '';
  var pw = document.getElementById('u-pw'); if (pw) pw.value = '';
  show('memo-open', false); show('memo-locked', true);
  if (avecMessage === true) { memoMsg(true, PRF.locked); }
}
document.getElementById('btn-memocreer').addEventListener('click', function(){ memoCreer(this); });
document.getElementById('btn-memodev').addEventListener('click', function(){ memoDeverrouiller(this); });
document.getElementById('btn-memorecup').addEventListener('click', function(){ memoRecuperer(this); });
document.getElementById('btn-memosave').addEventListener('click', function(){ memoEnregistrer(this); });

// ⚠️ Remise à l'état verrouillé à CHAQUE affichage de la page.
// La clé ne survit pas au rechargement, mais le navigateur, lui, restaure les
// champs d'un formulaire et peut resservir la page depuis son cache arrière
// (bfcache) avec le DOM tel qu'il était — donc un mémo déchiffré à l'écran,
// sans mot de passe. Ce n'est pas une fuite de secret : rien n'est stocké côté
// application. C'en est une d'affichage, ce qui suffit sur un poste partagé.
<?php if ($vaultExiste): ?>
memoVerrouiller();
// pageshow couvre le retour depuis le cache arrière, que 'load' ne voit pas.
window.addEventListener('pageshow', function(){ memoVerrouiller(); });
<?php endif; ?>
document.getElementById('btn-memolock').addEventListener('click', function(){ memoVerrouiller(true); });
document.getElementById('btn-memoforgot').addEventListener('click', function(){ document.getElementById('memo-recover').style.display='block'; this.style.display='none'; });
</script>
<?php render_footer(); ?>

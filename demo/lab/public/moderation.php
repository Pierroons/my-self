<?php
declare(strict_types=1);
require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/moderate.php';
require_once __DIR__ . '/../lib/layout.php';

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Moderate;
use Pierroons\MySelfLab\Auth;

$pdo = Db::pdo();
$account = Auth::currentAccount($pdo);
$estArbitre = $account && !empty($account['is_admin']);
// Un vote croisé, sa riposte ou un vote tombé pendant la trêve ne se publient pas :
// la ligne dirait à chacun des deux que l'autre a voté contre lui. Ils s'écartent
// dans la requête, avant la limite : retirés après, ils feraient baisser le compte,
// qui les daterait. L'arbitre les voit.
$blocked = Moderate::blockedVotes($pdo, 30, $estArbitre ? [] : Moderate::RAISONS_DU_CROISEMENT);

// Le protocole veut qu'on voie les motifs sans voir qui a voté : Moderate::reasonsFor()
// arrondit même la date au jour pour qu'un recoupement ne désigne pas l'auteur. Les
// noms sont donc retirés ici, et non masqués à l'affichage — ce qui n'est pas chargé
// ne peut pas être réaffiché par mégarde.
if (!$estArbitre) {
    $blocked = array_map(static fn (array $v): array => ['blocked_reason' => $v['blocked_reason']], $blocked);
}

render_header(t('mod.title'), $account);
?>
<h1><?= t('mod.h1') ?></h1>
<p class="muted"><?= t('mod.intro') ?></p>

<div class="card">
  <h2><?= h(t('mod.how.h2')) ?></h2>
  <?php $r = Moderate::regles(); ?>
  <ul style="color:var(--txt2);font-size:13px;line-height:1.7;margin:0;padding-left:18px"><?= t('mod.how.body', $r['initiale'], $r['max'], h($r['sybil']), $r['farmingMax'], $r['farmingJours'], $r['perteVote'], h($r['paliers']), $r['quorumVote'], $r['quorumBan'], h($r['recents'])) ?></ul>
</div>

<?php if ($account && !empty($account['is_admin'])): ?>
<div class="card">
  <h2><?= h(t('mod.detect.h2')) ?></h2>
  <p class="muted"><?= h(t('mod.detect.note')) ?></p>
  <div id="dmsg"></div>
  <button class="btn" id="btn-detecter"><?= h(t('mod.detect.btn')) ?></button>
</div>
<script nonce="<?= nonce() ?>">
const MOD_I18N = <?= json_encode(['salves'=>t('mod.js.salves'),'target'=>t('mod.js.target'),'none'=>t('mod.js.none'),'sautes'=>t('mod.js.sautes'),'fins'=>t('mod.js.fins'),'err'=>t('log.error')], JSON_UNESCAPED_UNICODE) ?>;
function detecter(){
  labPost('/api/detect_abuse.php',{}).then(d=>{
    const m=document.getElementById('dmsg');
    if(d.ok){
      if((d.salves||[]).length){
        let html='<div class="toast ok">✓ '+d.salves.length+' '+MOD_I18N.salves+'<ul>';
        d.salves.forEach(s=>{html+='<li>'+MOD_I18N.target+' #'+Number(s.target_author)+' — '+s.voters.map(Number).join(', ')+'</li>';});
        html+='</ul></div>';
        m.innerHTML=html;
      } else {
        m.innerHTML='<div class="toast ok">'+MOD_I18N.none+'</div>';
      }
      // Ce que la détection a sauté, et les fins qui attendent le journal : à voir dans la console.
      const sautes=(d.comptes_sautes||[]).map(s=>'#'+Number(s.compte)+' ('+String(s.raison).replace(/[^a-z_]/g,'')+')');
      if(sautes.length||d.fins_en_attente){
        m.innerHTML+='<div class="toast err">'+(sautes.length?MOD_I18N.sautes+' '+sautes.join(', ')+'. ':'')+(d.fins_en_attente?MOD_I18N.fins:'')+'</div>';
      }
    } else { m.innerHTML='<div class="toast err">'+(d.message||MOD_I18N.err)+'</div>'; }
  });
}
document.getElementById('btn-detecter').addEventListener('click', detecter);
</script>
<?php else: ?>
<div class="card"><p class="muted"><?= t('mod.detect.login', h($r['balayage'])) ?></p></div>
<?php endif; ?>

<div class="card">
  <h2><?= h(t('mod.blocked.h2', count($blocked))) ?></h2>
  <?php if (!$blocked): ?>
    <p class="muted"><?= h(t('mod.blocked.none')) ?></p>
  <?php elseif (!$estArbitre): ?>
    <p class="muted"><?= h(t('mod.blocked.anonyme')) ?></p>
    <?php
    $parMotif = [];
    foreach ($blocked as $v) {
        $parMotif[$v['blocked_reason']] = ($parMotif[$v['blocked_reason']] ?? 0) + 1;
    }
    arsort($parMotif);
    ?>
    <ul style="color:var(--txt2);font-size:13px;line-height:1.7;margin:0;padding-left:18px">
      <?php foreach ($parMotif as $motif => $combien): ?>
        <li><span style="color:var(--danger)"><?= h((string) $motif) ?></span> — <?= (int) $combien ?></li>
      <?php endforeach; ?>
    </ul>
  <?php else: ?>
    <table style="width:100%;border-collapse:collapse;font-size:12.5px">
      <thead><tr style="text-align:left;color:var(--muted)"><th style="padding:6px 8px"><?= h(t('mod.col.date')) ?></th><th><?= h(t('mod.col.voter')) ?></th><th><?= h(t('mod.col.target')) ?></th><th><?= h(t('mod.col.type')) ?></th><th><?= h(t('mod.col.reason')) ?></th></tr></thead>
      <tbody>
      <?php $nom = static fn (?string $u): string => $u === null ? '<span style="color:var(--muted)">' . h(t('mod.compte_supprime')) . '</span>' : '@' . h($u); ?>
      <?php foreach ($blocked as $b): ?>
        <tr style="border-top:1px solid var(--border)">
          <td style="padding:6px 8px"><?= date('d/m H:i', (int) $b['created_at']) ?></td>
          <td><?= $nom($b['voter']) ?></td>
          <td><?= $nom($b['cible']) ?></td>
          <td><?= $b['value'] == 1 ? '▲' : '▼' ?> <?= h($b['target_type']) ?></td>
          <td><span style="color:var(--danger)"><?= h($b['blocked_reason']) ?></span></td>
        </tr>
      <?php endforeach; ?>
      </tbody>
    </table>
  <?php endif; ?>
</div>
<?php render_footer(); ?>

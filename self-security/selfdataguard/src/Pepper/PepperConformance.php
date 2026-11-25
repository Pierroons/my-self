<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Pepper;

use InvalidArgumentException;
use Throwable;

/**
 * The duties of PepperSource, played against an implementation: the vectors
 * a second implementation wrote (`tests/vecteurs-poivre.json`), usage by
 * usage, and the refusal of a source that cannot answer.
 *
 * A source right under one usage and wrong under another — a cache keyed on
 * the data without the usage, a route that sends one usage elsewhere — seals
 * locks that nothing opens, without a sound at the time of writing. The check
 * the database records covers every usage, and refuses such a source at its
 * first use; these cases name the usage it gets wrong, before any database.
 *
 * It takes a factory, `$make(string $pepper, bool $down): PepperSource`: the
 * host's source holding $pepper — the 32 bytes of a vector, never a pepper
 * that serves —, or, when $down, one that cannot reach it. That one throws
 * PepperUnavailableException from mac(), or refuses to be built
 * (PepperFileException, PepperUnavailableException); one that answers all the
 * same falls back on something, which the contract forbids.
 */
final class PepperConformance
{
    private const VECTORS = __DIR__ . '/../../tests/vecteurs-poivre.json';

    private function __construct()
    {
    }

    /**
     * @param callable(string, bool): mixed $make
     * @return list<array{case: string, outcome: string, detail: string}> outcome is pass or fail
     * @throws InvalidArgumentException when the factory does not return a PepperSource
     */
    public static function run(callable $make): array
    {
        $vectors = json_decode((string) file_get_contents(self::VECTORS), true, flags: JSON_THROW_ON_ERROR);
        $results = [];
        foreach ($vectors['cas'] as $case) {
            $source = self::source($make((string) hex2bin($case['poivre_hex']), false));
            $salt   = (string) hex2bin($case['sel_compte_hex']);
            $expected = ['check' => [$case['attendu_check'], static fn (): string => Pepper::check($source)]];
            foreach ($case['attendu_sonde'] as $usage => $probe) {
                $expected["probe under {$usage}"] = [$probe, static fn (): string => bin2hex($source->mac($usage, ''))];
            }
            $expected += [
                'lock input of wrap_pwd' => [$case['attendu_entree_wrap_pwd'],
                    static fn (): string => Pepper::lockInput($source, Pepper::USAGE_WRAP_PWD, $salt, $case['mot_de_passe'])],
                'lock input of wrap_recov' => [$case['attendu_entree_wrap_recov'],
                    static fn (): string => Pepper::lockInput($source, Pepper::USAGE_WRAP_RECOV, $salt, $case['mot_memorise'])],
                'layer key of wrap_pwd' => [$case['attendu_cle_couche_wrap_pwd'],
                    static fn (): string => bin2hex(Pepper::layerKey($source, Pepper::USAGE_WRAP_PWD_LAYER, $salt))],
                'layer key of wrap_recov' => [$case['attendu_cle_couche_wrap_recov'],
                    static fn (): string => bin2hex(Pepper::layerKey($source, Pepper::USAGE_WRAP_RECOV_LAYER, $salt))],
            ];
            foreach ($expected as $what => [$value, $compute]) {
                try {
                    $got = $compute();
                    $results[] = self::result("{$case['nom']}: {$what}", hash_equals($value, $got), "gave {$got}");
                } catch (Throwable $e) {
                    $results[] = self::result("{$case['nom']}: {$what}", false, get_class($e) . ': ' . $e->getMessage());
                }
            }
        }
        $results[] = self::down($make, (string) hex2bin($vectors['cas'][0]['poivre_hex']));
        return $results;
    }

    /** @return array{case: string, outcome: string, detail: string} */
    private static function down(callable $make, string $pepper): array
    {
        $case = 'down: a source that cannot answer throws PepperUnavailableException';
        try {
            $source = $make($pepper, true);
        } catch (PepperFileException | PepperUnavailableException) {
            return self::result($case, true, '');
        } catch (Throwable $e) {
            return self::result($case, false, 'building it threw ' . get_class($e));
        }
        $source = self::source($source);
        try {
            $source->mac(Pepper::USAGE_CHECK, '');
            return self::result($case, false, 'it answered');
        } catch (PepperUnavailableException) {
            return self::result($case, true, '');
        } catch (Throwable $e) {
            return self::result($case, false, 'it threw ' . get_class($e) . ', where the contract names PepperUnavailableException');
        }
    }

    private static function source(mixed $source): PepperSource
    {
        if (!$source instanceof PepperSource) {
            throw new InvalidArgumentException('The factory does not return a PepperSource: ' . get_debug_type($source));
        }
        return $source;
    }

    /** @return array{case: string, outcome: string, detail: string} */
    private static function result(string $case, bool $pass, string $detail): array
    {
        return ['case' => $case, 'outcome' => $pass ? 'pass' : 'fail', 'detail' => $pass ? '' : $detail];
    }
}

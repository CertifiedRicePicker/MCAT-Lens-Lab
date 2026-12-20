#!/usr/bin/env python3
"""Deterministic simulation: does a naive binomial Wilson interval stay calibrated
for observed recall when a card contributes several dependent reviews?

Each replicate samples one latent recall probability per card from Beta(3, 1.5)
(true population pass rate = 3 / 4.5 = 2/3). Each card contributes m Bernoulli
reviews with that same latent probability. The pooled pass count is treated as n
independent trials by the naive Wilson formula (same formula as LensCore.Counts).
Reported coverage is the share of 95% intervals that contain the true mean 2/3.
"""

import math
import random

Z = 1.95996398454
TRUE_MEAN = 3.0 / 4.5
CARDS = 300
REPLICATES = 2000
SEED = 20261220


def wilson95(k, n):
    if n == 0:
        return None
    p = k / n
    d = 1 + Z * Z / n
    mid = (p + Z * Z / (2 * n)) / d
    half = Z * math.sqrt(p * (1 - p) / n + Z * Z / (4 * n * n)) / d
    lower = 0.0 if k == 0 else max(0.0, min(1.0, mid - half))
    upper = 1.0 if k == n else max(0.0, min(1.0, mid + half))
    return lower, upper


def run_scenario(name, reviews_per_card, heterogeneous, rng):
    covered = 0
    proportions = []
    widths = []
    for _ in range(REPLICATES):
        passes = 0
        for _card in range(CARDS):
            if heterogeneous:
                p = rng.betavariate(3.0, 1.5)
            else:
                p = TRUE_MEAN
            for _review in range(reviews_per_card):
                if rng.random() < p:
                    passes += 1
        n = CARDS * reviews_per_card
        lo, hi = wilson95(passes, n)
        if lo <= TRUE_MEAN <= hi:
            covered += 1
        proportions.append(passes / n)
        widths.append(hi - lo)
    mean_p = sum(proportions) / len(proportions)
    var = sum((x - mean_p) ** 2 for x in proportions) / (len(proportions) - 1)
    binom_var = TRUE_MEAN * (1 - TRUE_MEAN) / (CARDS * reviews_per_card)
    print(f"scenario={name}")
    print(f"  cards={CARDS} reviews_per_card={reviews_per_card} n_per_replicate={CARDS * reviews_per_card}")
    print(f"  replicates={REPLICATES} seed={SEED} latent={'Beta(3,1.5)' if heterogeneous else 'constant 2/3'}")
    print(f"  true_mean={TRUE_MEAN:.6f}")
    print(f"  naive_wilson_coverage={covered / REPLICATES:.4f}")
    print(f"  empirical_sd_pooled_rate={math.sqrt(var):.6f}")
    print(f"  binomial_sd_under_independence={math.sqrt(binom_var):.6f}")
    print(f"  variance_ratio_empirical_over_binomial={var / binom_var:.3f}")
    print(f"  mean_naive_wilson_width={sum(widths) / len(widths):.6f}")


def main():
    rng = random.Random(SEED)
    run_scenario("one_review_per_card_heterogeneous", 1, True, rng)
    run_scenario("ten_reviews_per_card_heterogeneous", 10, True, rng)
    run_scenario("ten_reviews_per_card_homogeneous", 10, False, rng)


if __name__ == "__main__":
    main()

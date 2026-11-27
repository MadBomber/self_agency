# Airdrop Planner (14)

A relief aircraft has to land a parachuted supply bundle on a drop zone. The demo recommends a release point, a run-in heading and one of six canopies for each drop, then corrects from the observed miss so the drop zone is hit in as few drops as possible.

It shows generated methods being used as trusted parts of a larger program: the LLM writes the planner's calculations, examples computed from reference physics decide whether each one is correct, and the planner does not fly until every one passes.

```bash
bundle exec ruby examples/14_airdrop/main.rb              # skills written by the LLM
bundle exec ruby examples/14_airdrop/main.rb --offline    # hand-written physics, no LLM
bundle exec ruby examples/14_airdrop/main.rb --seed 42    # different per-drop winds
bundle exec ruby examples/14_airdrop/main.rb --save DIR   # where to save the generated source
```

## The Scenario

- **Positions** are decimal latitude and longitude: a fixed airfield and a drop zone about 46 km away.
- **Met report:** three layers of atmosphere, each with the direction the wind blows from and its speed.
- **Canopies:** six sizes with descent rates from 4 to 9 m/s. The planner picks the fastest one the cargo survives, because less time under canopy means less drift.
- **On target** means landing within 15 m of the center of the drop zone.

The simulated world knows things the planner does not. The met report is slightly wrong (the real winds are 8% stronger and veered 5 degrees), the canopy opens later than the manual says, and on every drop each layer's wind varies by up to 3% of its speed. The first two are steady errors that can be learned from misses. The third is noise that no plan removes.

## The Files

| File | Role |
|------|------|
| `reference.rb` | Constants, pure helpers, and `Airdrop::Reference`: the hand-written physics |
| `world.rb` | `Airdrop::World`: where a bundle really lands |
| `planner.rb` | `Airdrop::Planner`: includes `SelfAgency`; its skills are generated |
| `archive.rb` | `Airdrop::SkillArchive`: writes each generation of each skill to a file |
| `mission.rb` | `Airdrop::Mission`: the drop, observe, correct loop |
| `main.rb` | Runs a mission and prints the report |

## Teaching the Planner

`Planner::SKILLS` holds a description and a list of argument sets for three methods:

| Skill | Returns |
|-------|---------|
| `wind_drift(layers, altitude, descent_rate)` | `[east_m, north_m]` the wind carries the bundle |
| `offset_position(lat, lon, east_m, north_m)` | `[lat, lon]` that far from a position |
| `miss_vector(target_lat, target_lon, lat, lon)` | `[east_m, north_m]` from the target to a position |

For each skill, `learn!` builds examples by running the argument sets through `Airdrop::Reference`, generates the method with `_(description, examples: examples)`, and calls `_improve`. A method that already passes every example costs no further LLM calls. One that fails is revised until it passes or `improvement_rounds` runs out.

`main.rb` refuses to start the mission if any skill is left failing an example:

```
Not flying: wind_drift did not pass every example.
```

The descriptions tell the LLM to round results (to 0.1 m, or to 6 decimal places of a degree) because examples are compared with `==`, and two correct floating-point calculations can differ in their last bits.

## Reading the Generated Source

Every run with the LLM saves the source of each skill, one file per generation, in a timestamped folder under `examples/14_airdrop/generated/` (ignored by git; change the location with `--save DIR`):

```
generated/20261127-152011/
  wind_drift/
    gen0_original.rb     the method the LLM wrote first
    gen1_rejected.rb     an improvement round that was turned down
    gen2_accepted.rb     the round that replaced the original
  offset_position/
    gen0_original.rb
  miss_vector/
    gen0_original.rb
```

Generation 0 is what `_()` produced. Each `_improve` round adds one generation, whether it was accepted or rejected. A skill that passes every example at generation 0 has only that one file. Each file starts with a comment header, followed by the source:

```ruby
# wind_drift, generation 2
# Status:   accepted (the version the planner uses)
# Examples: 6/6 pass
# Written:  2026-11-27 15:20:11
#
# Examples:
#   PASS  wind_drift([{floor: 0, ceiling: 1000, from: 270, speed: 10.0}], 500, 5.0) returned [1000.0, 0.0]
#   ...

def wind_drift(layers, altitude, descent_rate)
  ...
end
```

A rejected generation also lists why it was rejected. Compare two generations with `diff`, or two runs by comparing their folders.

`SkillArchive` builds these files from what `_improve` returns: `report.before` for generation 0, and the `:code`, `:accepted`, `:reason` and `:results` of each entry in `report.attempts` for the rest.

## The Mission Loop

`Planner#plan(correction)` is plain Ruby built on the generated skills: the release point is the drop zone, moved back by the predicted wind drift and the distance the bundle travels before the canopy opens, then shifted by `correction`.

After each drop, `Mission.next_correction` works out what every earlier miss would have been with no correction, averages them, and uses the opposite as the next correction. Averaging matters: a single miss mixes the steady error with that drop's wind variation, and correcting fully from one miss chases the noise.

Typical output:

```
drop  release point          course from airfield  run-in  canopy  landing                miss
  1   8.751838, 27.394312   039.7 deg  46423 m     250 deg    3    8.749163, 27.400053     93.4 m
  2   8.752676, 27.394259   039.6 deg  46491 m     250 deg    3    8.749938, 27.399965      7.9 m

On target with drop 2: 7.9 m from the center of the drop zone.
```

Across 1,000 seeds with the reference physics, 72% of missions were on target with the second drop, 95% by the third, and all by the fifth. The first drop misses by roughly 100 m, because the steady errors cannot be known before a bundle has been dropped.

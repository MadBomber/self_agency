#!/usr/bin/env ruby
# frozen_string_literal: true

# 14_airdrop/main.rb — Humanitarian airdrop planner
#
# A relief aircraft has to land a parachuted supply bundle on a drop zone.
# The demo recommends, for each drop, the release point, the run-in heading
# and which of six canopies to use, then corrects from the observed miss so
# the drop zone is hit in as few drops as possible.
#
# Demonstrates:
#   - _(description, examples: [...]) to have the LLM write the planner's
#     calculation skills, with examples computed from reference physics
#   - _improve to revise any skill that fails an example before it is trusted
#   - Refusing to fly when a skill is not certified
#   - Saving every generation of each generated method to its own file
#   - A plain-Ruby feedback loop built on top of the generated methods
#
# Usage:
#   ruby examples/14_airdrop/main.rb [--seed N] [--offline] [--verbose]
#
#   --seed N    seed for the per-drop wind variation (default 7)
#   --offline   use the hand-written physics instead of generating skills
#   --verbose   show each stage of the generation pipeline with a timestamp
#   --save DIR  where to save the generated source (default: generated/ beside
#               this file); each run gets its own timestamped folder holding
#               one file per generation of each skill
#
# Without --offline this requires a running LM Studio server
# (lms server start) with the configured model.

require "optparse"
require_relative "planner"
require_relative "world"
require_relative "mission"

$stdout.sync = true # skills take a while to generate; show progress as it happens

options = { seed: 7, offline: false, verbose: false, save: File.join(__dir__, "generated") }
OptionParser.new do |parser|
  parser.on("--seed N", Integer) { |value| options[:seed] = value }
  parser.on("--offline")         { options[:offline] = true }
  parser.on("--verbose")         { options[:verbose] = true }
  parser.on("--save DIR")        { |value| options[:save] = File.expand_path(value) }
end.parse!

if options[:verbose]
  SelfAgency.configuration.logger = ->(stage, message) { puts "    #{Time.now.strftime('%T')} [#{stage}] #{message}" }
end

AIRFIELD         = [8.4310, 27.1250].freeze
DROP_ZONE        = [8.7500, 27.4000].freeze
ALTITUDE         = 600    # meters above ground at release
AIRSPEED         = 60.0   # meters per second over the ground
OPENING_TIME     = 2.0    # seconds, from the canopy manual
MAX_IMPACT_SPEED = 6.5    # meters per second the cargo can take
RADIUS           = 15.0   # meters; a landing inside this counts as on target
MET = [
  { floor: 0,   ceiling: 200, from: 250, speed: 4.5 },
  { floor: 200, ceiling: 400, from: 275, speed: 8.0 },
  { floor: 400, ceiling: 600, from: 300, speed: 11.5 }
].freeze

met_lines = MET.map do |layer|
  format("  %3d-%3d m   from %03d at %4.1f m/s", layer[:floor], layer[:ceiling], layer[:from], layer[:speed])
end

puts <<~BRIEFING
  === Humanitarian Airdrop Planner ===

  Airfield:   #{format('%.4f, %.4f', *AIRFIELD)}
  Drop zone:  #{format('%.4f, %.4f', *DROP_ZONE)}
  Release:    #{ALTITUDE} m above ground at #{AIRSPEED} m/s
  Cargo:      survives a landing of #{MAX_IMPACT_SPEED} m/s or slower
  On target:  within #{RADIUS} m

  Met report:
  #{met_lines.join("\n")}

BRIEFING

# The reference physics is hand-written, so there is nothing to archive offline.
archive = options[:offline] ? nil : Airdrop::SkillArchive.new(File.join(options[:save], Time.now.strftime("%Y%m%d-%H%M%S")))

planner = Airdrop::Planner.new(
  target: DROP_ZONE, airfield: AIRFIELD, met: MET, altitude: ALTITUDE,
  airspeed: AIRSPEED, opening_time: OPENING_TIME, max_impact_speed: MAX_IMPACT_SPEED,
  archive: archive
)

puts "=== Teaching the planner its skills #{options[:offline] ? '(offline: reference physics)' : '(LLM-generated)'} ==="
show = lambda do |cert|
  revised = cert.rounds.zero? ? "" : "  (#{cert.passed_first}/#{cert.total} at first, #{cert.rounds} improvement round(s))"
  puts format("  %-16s %d/%d examples pass%s", cert.skill, cert.passed_final, cert.total, revised)
end

begin
  certifications = options[:offline] ? planner.learn_offline!.each(&show) : planner.learn!(&show)
rescue SelfAgency::Error => e
  abort "\nCould not teach the planner: #{e.message}"
end

puts "  Source of every generation saved in #{archive.dir}" if archive

failed = certifications.reject(&:certified?)
unless failed.empty?
  abort "\nNot flying: #{failed.map(&:skill).join(', ')} did not pass every example."
end

world   = Airdrop::World.new(met: MET, seed: options[:seed])
mission = Airdrop::Mission.new(
  planner: planner, world: world, target: DROP_ZONE,
  altitude: ALTITUDE, airspeed: AIRSPEED, radius: RADIUS
)

puts <<~HEADER

  === Drops ===
  drop  release point          course from airfield  run-in  canopy  landing                miss
HEADER

drops = mission.run do |drop|
  plan = drop.plan
  puts format(
    "  %d   %.6f, %.6f   %05.1f deg %6d m     %03d deg    %d    %.6f, %.6f   %6.1f m",
    drop.number, *plan.release, *plan.course, plan.heading, plan.canopy, *drop.landing, drop.miss_distance
  )
end

last   = drops.last
result = if mission.on_target?(last)
  "On target with drop #{last.number}: #{last.miss_distance.round(1)} m from the center of the drop zone."
else
  "Not on target after #{drops.size} drops; the closest was #{drops.map(&:miss_distance).min.round(1)} m."
end

puts <<~SUMMARY

  === Result ===
  #{result}
  Canopy #{last.plan.canopy} (#{Airdrop::CANOPIES.fetch(last.plan.canopy)} m/s descent) was chosen as the fastest the cargo survives.
  Final release-point correction: #{last.correction.map { |meters| meters.round(1) }.inspect} m [east, north].
SUMMARY

# frozen_string_literal: true

require_relative "../lib/setup"
require_relative "reference"
require_relative "archive"

module Airdrop
  # One recommended drop.
  #   release  [lat, lon] where the bundle leaves the aircraft
  #   heading  run-in heading in compass degrees
  #   canopy   canopy number, 1..6
  #   drift    predicted wind drift, [east_m, north_m]
  #   course   [bearing_degrees, distance_m] from the airfield to the release point
  Plan = Data.define(:release, :heading, :canopy, :drift, :course)

  # Result of teaching the planner one skill.
  Certification = Data.define(:skill, :passed_first, :passed_final, :total, :rounds) do
    def certified? = passed_final == total
  end

  # Plans drops. Its three calculation skills are not written here: an LLM
  # writes them at runtime from the descriptions in SKILLS, and each one is
  # checked against examples computed by Airdrop::Reference. A skill that
  # fails an example is revised with _improve until it passes or the rounds
  # run out.
  class Planner
    include SelfAgency

    SAMPLE_MET = [
      { floor: 0,   ceiling: 200, from: 270, speed: 5.0 },
      { floor: 200, ceiling: 400, from: 300, speed: 8.0 },
      { floor: 400, ceiling: 600, from: 330, speed: 12.0 }
    ].freeze

    SKILLS = {
      wind_drift: {
        description:
          "an instance method named 'wind_drift' with parameters (layers, altitude, descent_rate). " \
          "It returns how far wind carries a parachute bundle while it descends from altitude " \
          "(meters above ground) to the ground at descent_rate (meters per second). " \
          "layers is an Array of Hashes with Symbol keys :floor and :ceiling (meters above ground), " \
          ":from (compass degrees the wind blows FROM, 0 = north, 90 = east) and :speed (meters per second). " \
          "The bundle spends (depth / descent_rate) seconds in each layer, where depth is the part of the " \
          "layer between :floor and :ceiling that lies at or below altitude; a layer entirely above " \
          "altitude contributes nothing. Wind blowing FROM a direction pushes the bundle TOWARD that " \
          "direction plus 180 degrees. Sum the east and north displacement over all layers, where for a " \
          "push toward compass direction t, east = speed * sin(t) * seconds and north = speed * cos(t) * seconds. " \
          "Return a two-element Array [east_meters, north_meters], each rounded to 1 decimal place.",
        cases: [
          [[{ floor: 0, ceiling: 1000, from: 270, speed: 10.0 }], 500, 5.0],
          [[{ floor: 0, ceiling: 1000, from: 0, speed: 4.0 }], 600, 6.0],
          [SAMPLE_MET, 600, 6.0],
          [SAMPLE_MET, 300, 5.0],
          [SAMPLE_MET, 600, 8.0],
          [[{ floor: 0, ceiling: 500, from: 45, speed: 0.0 }], 500, 5.0]
        ]
      },
      offset_position: {
        description:
          "an instance method named 'offset_position' with parameters (lat, lon, east_m, north_m). " \
          "lat and lon are decimal degrees. It returns the position east_m meters east and north_m " \
          "meters north of (lat, lon), using a flat-earth approximation: one degree of latitude is " \
          "111320.0 meters, and one degree of longitude is 111320.0 * cos(lat in radians) meters, using " \
          "the starting lat. Negative east_m means west and negative north_m means south. " \
          "Return a two-element Array [new_lat, new_lon], each rounded to 6 decimal places.",
        cases: [
          [0.0, 0.0, 111_320.0, 111_320.0],
          [8.75, 27.4, 500.0, -250.0],
          [8.75, 27.4, -812.4, 310.7],
          [-33.9, 18.4, 1000.0, 1000.0],
          [45.0, -93.0, 0.0, 0.0]
        ]
      },
      miss_vector: {
        description:
          "an instance method named 'miss_vector' with parameters (target_lat, target_lon, lat, lon), " \
          "all decimal degrees. It returns where the position (lat, lon) lies relative to the target, " \
          "using a flat-earth approximation: north_meters = (lat - target_lat) * 111320.0, and " \
          "east_meters = (lon - target_lon) * 111320.0 * cos(target_lat in radians). " \
          "Return a two-element Array [east_meters, north_meters], each rounded to 1 decimal place.",
        cases: [
          [0.0, 0.0, 1.0, 1.0],
          [8.75, 27.4, 8.7512, 27.3981],
          [8.75, 27.4, 8.75, 27.4],
          [-33.9, 18.4, -33.91, 18.42],
          [45.0, -93.0, 44.9991, -93.0007]
        ]
      }
    }.freeze

    # +archive+ is an optional Airdrop::SkillArchive; when given, every
    # generation of every skill is written to a file as it is learned.
    def initialize(target:, airfield:, met:, altitude:, airspeed:, opening_time:, max_impact_speed:, archive: nil)
      @target           = target
      @airfield         = airfield
      @met              = met
      @altitude         = altitude
      @airspeed         = airspeed
      @opening_time     = opening_time
      @max_impact_speed = max_impact_speed
      @archive          = archive
    end

    # Have the LLM write every skill, then revise any that fail an example.
    # Each generation of each skill goes to the archive, if there is one.
    # Yields each Certification as it completes and returns them all.
    def learn!
      SKILLS.map do |skill, spec|
        certification = learn_skill(skill, spec[:description], self.class.examples_for(skill))
        yield certification if block_given?
        certification
      end
    end

    # Generate one skill and improve it against its examples.
    def learn_skill(skill, description, examples)
      names = _(description, examples: examples)
      unless names == [skill]
        raise SelfAgency::Error, "expected the LLM to define #{skill}, but it defined #{names.join(', ')}"
      end

      original = self.class._source_versions_for(skill).last[:code]
      report   = _improve(skill)
      @archive&.record(skill, original, report)

      Certification.new(
        skill:        skill,
        passed_first: report.passed_before,
        passed_final: report.passed_after,
        total:        report.total,
        rounds:       report.attempts.size
      )
    end

    # Skip the LLM and use the hand-written physics. For checking the
    # simulation without a model server.
    def learn_offline!
      extend Reference
      SKILLS.keys.map do |skill|
        total = SKILLS[skill][:cases].size
        Certification.new(skill: skill, passed_first: total, passed_final: total, total: total, rounds: 0)
      end
    end

    # Recommend a drop. +correction+ is an [east_m, north_m] shift of the
    # release point learned from earlier misses.
    def plan(correction = [0.0, 0.0])
      canopy  = Airdrop.choose_canopy(@max_impact_speed)
      heading = @met.first[:from] # run in against the surface wind
      drift   = wind_drift(@met, @altitude, CANOPIES.fetch(canopy))
      thrown  = Airdrop.forward_throw(heading, @airspeed, @opening_time)
      release = offset_position(
        *@target,
        correction[0] - drift[0] - thrown[0],
        correction[1] - drift[1] - thrown[1]
      )

      Plan.new(
        release: release,
        heading: heading,
        canopy:  canopy,
        drift:   drift,
        course:  Airdrop.course(miss_vector(*@airfield, *release))
      )
    end

    # Build the examples for +skill+: each case's arguments paired with the
    # answer the reference physics gives.
    def self.examples_for(skill)
      reference = Object.new.extend(Reference)
      SKILLS.fetch(skill)[:cases].map { |args| { args: args, returns: reference.public_send(skill, *args) } }
    end
  end
end

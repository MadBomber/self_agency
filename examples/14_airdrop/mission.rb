# frozen_string_literal: true

require_relative "reference"

module Airdrop
  # One drop that was flown.
  #   correction  the [east_m, north_m] shift that was applied to the release point
  #   landing     [lat, lon] where the bundle came down
  #   miss        landing relative to the target, [east_m, north_m]
  Drop = Data.define(:number, :plan, :correction, :landing, :miss) do
    def miss_distance = Airdrop.distance(miss)
  end

  # Flies drops until one lands within +radius+ meters of the target, or
  # +max_drops+ have been used. After every drop the release point is
  # shifted to cancel the steady part of the misses seen so far.
  class Mission
    include Reference

    def initialize(planner:, world:, target:, altitude:, airspeed:, radius: 15.0, max_drops: 6)
      @planner   = planner
      @world     = world
      @target    = target
      @altitude  = altitude
      @airspeed  = airspeed
      @radius    = radius
      @max_drops = max_drops
    end

    # Returns the drops flown, in order. The mission succeeded when the
    # last one is on target.
    def run
      drops = []
      until drops.size == @max_drops || (drops.any? && on_target?(drops.last))
        drop = fly(drops.size + 1, self.class.next_correction(drops))
        yield drop if block_given?
        drops << drop
      end
      drops
    end

    def on_target?(drop) = drop.miss_distance <= @radius

    # Plan one drop with +correction+, release it, and measure the miss.
    def fly(number, correction)
      plan    = @planner.plan(correction)
      landing = @world.drop(
        release: plan.release, heading: plan.heading, canopy: plan.canopy,
        altitude: @altitude, airspeed: @airspeed
      )
      Drop.new(number: number, plan: plan, correction: correction, landing: landing,
               miss: miss_vector(*@target, *landing))
    end

    # The release-point shift to use next. Each earlier drop tells us what
    # its miss would have been with no correction (its miss minus the
    # correction it flew with). Averaging those estimates the steady error
    # while smoothing out the per-drop wind variation; the next correction
    # is the opposite of that average.
    def self.next_correction(drops)
      return [0.0, 0.0] if drops.empty?

      errors = drops.map { |drop| [drop.miss[0] - drop.correction[0], drop.miss[1] - drop.correction[1]] }
      [-errors.sum { |east, _| east } / errors.size, -errors.sum { |_, north| north } / errors.size]
    end
  end
end

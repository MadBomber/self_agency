# frozen_string_literal: true

require_relative "reference"

module Airdrop
  # The simulated world. It knows things the planner does not:
  #
  #   - the met report is slightly wrong (winds a little stronger and veered)
  #   - the canopy takes longer to open than the manual says
  #   - on every drop, each layer's wind differs from the last by up to 3%
  #
  # The first two are steady errors a planner can learn from its misses.
  # The third is noise no plan can remove.
  class World
    include Reference

    def initialize(met:, seed:, wind_error: 1.08, veer: 5.0, opening_time: 2.6, variation: 0.03)
      @met          = met
      @rng          = Random.new(seed)
      @wind_error   = wind_error
      @veer         = veer
      @opening_time = opening_time
      @variation    = variation
    end

    # Release a bundle and return where it lands, as [lat, lon].
    def drop(release:, heading:, canopy:, altitude:, airspeed:)
      winds  = @met.map { |layer| vary(biased(layer)) }
      drift  = wind_drift(winds, altitude, CANOPIES.fetch(canopy))
      thrown = Airdrop.forward_throw(heading, airspeed, @opening_time)

      offset_position(*release, drift[0] + thrown[0], drift[1] + thrown[1])
    end

    # The layer as it really is, as opposed to how the met report describes it.
    def biased(layer)
      layer.merge(speed: layer[:speed] * @wind_error, from: (layer[:from] + @veer) % 360)
    end

    # The layer on this particular drop: its wind vector nudged by up to
    # +variation+ of its speed, in a random direction.
    def vary(layer)
      toward = (layer[:from] + 180) * Math::PI / 180
      gust   = layer[:speed] * @variation * @rng.rand
      angle  = @rng.rand * 2 * Math::PI
      east   = layer[:speed] * Math.sin(toward) + gust * Math.sin(angle)
      north  = layer[:speed] * Math.cos(toward) + gust * Math.cos(angle)

      layer.merge(speed: Math.hypot(east, north), from: (Math.atan2(east, north) * 180 / Math::PI + 180) % 360)
    end
  end
end

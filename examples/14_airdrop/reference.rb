# frozen_string_literal: true

# Airdrop — shared constants, pure helpers, and the reference physics.
#
# All positions are [latitude, longitude] in decimal degrees.
# All ground offsets are [east_m, north_m] in meters.
# A met layer is a Hash with Symbol keys:
#   :floor, :ceiling  meters above ground
#   :from             compass degrees the wind blows FROM
#   :speed            meters per second
module Airdrop
  METERS_PER_DEGREE = 111_320.0

  # Canopy number => descent rate in meters per second.
  # A bigger number is a smaller canopy: it falls faster and lands harder.
  CANOPIES = { 1 => 4.0, 2 => 5.0, 3 => 6.0, 4 => 7.0, 5 => 8.0, 6 => 9.0 }.freeze

  module_function

  # The fastest canopy the cargo can survive. Less time under canopy means
  # less wind drift, and so less drift error.
  def choose_canopy(max_impact_speed)
    canopy, = CANOPIES.select { |_, rate| rate <= max_impact_speed }.max_by { |_, rate| rate }
    canopy or raise ArgumentError, "no canopy lands at #{max_impact_speed} m/s or slower"
  end

  # Ground distance the bundle carries along the aircraft's heading before
  # the canopy opens.
  def forward_throw(heading, airspeed, opening_time)
    radians  = heading * Math::PI / 180
    distance = airspeed * opening_time
    [distance * Math.sin(radians), distance * Math.cos(radians)]
  end

  # Turn an [east_m, north_m] offset into [bearing_degrees, distance_m].
  def course(offset)
    east, north = offset
    bearing = (Math.atan2(east, north) * 180 / Math::PI) % 360
    [bearing.round(1), Math.hypot(east, north).round]
  end

  # Straight-line size of an [east_m, north_m] offset, in meters.
  def distance(offset) = Math.hypot(*offset)

  # The physics the simulated world obeys, written by hand. The planner's
  # LLM-generated skills must reproduce these methods' results before the
  # planner is allowed to fly a mission.
  module Reference
    # Total drift of a bundle descending from +altitude+ to the ground at
    # +descent_rate+, through +layers+. Wind from X pushes toward X + 180.
    def wind_drift(layers, altitude, descent_rate)
      east = north = 0.0
      layers.each do |layer|
        depth   = [[layer[:ceiling], altitude].min - layer[:floor], 0].max
        seconds = depth / descent_rate.to_f
        toward  = (layer[:from] + 180) * Math::PI / 180
        east   += layer[:speed] * Math.sin(toward) * seconds
        north  += layer[:speed] * Math.cos(toward) * seconds
      end
      [east.round(1), north.round(1)]
    end

    # The position +east_m+ / +north_m+ meters from [lat, lon].
    def offset_position(lat, lon, east_m, north_m)
      new_lat = lat + north_m / METERS_PER_DEGREE
      new_lon = lon + east_m / (METERS_PER_DEGREE * Math.cos(lat * Math::PI / 180))
      [new_lat.round(6), new_lon.round(6)]
    end

    # Where [lat, lon] lies relative to the target, as [east_m, north_m].
    def miss_vector(target_lat, target_lon, lat, lon)
      north = (lat - target_lat) * METERS_PER_DEGREE
      east  = (lon - target_lon) * METERS_PER_DEGREE * Math.cos(target_lat * Math::PI / 180)
      [east.round(1), north.round(1)]
    end
  end
end

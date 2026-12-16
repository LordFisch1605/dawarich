# frozen_string_literal: true

# Snaps a Track to the road and path network with Valhalla and stores the
# result in tracks.matched_path. original_path, distance and stats are left
# as recorded: the matched line only changes what the map can draw.
#
# The Track is cut into runs of one transportation mode (from its segments,
# else its dominant mode). Runs on foot, by bike, car, motorcycle or bus are
# matched with the fitting Valhalla costing; every other run (train, boat,
# flight, stationary, unknown) keeps its recorded points. A matched run is
# only used when it stays close to the recorded points and does not take a
# detour; otherwise the recorded points are kept for that run too. Snapping a
# line to the wrong road is worse than leaving it as recorded.
class Tracks::MapMatcher
  COSTING_BY_MODE = {
    'walking' => 'pedestrian',
    'running' => 'pedestrian',
    'cycling' => 'bicycle',
    'driving' => 'auto',
    'motorcycle' => 'motorcycle',
    'bus' => 'bus'
  }.freeze

  # Valhalla's trace limit is far higher; smaller chunks keep one bad stretch
  # from costing the whole run its match.
  MAX_SHAPE_POINTS = 500
  # 90 % of the recorded points must lie within this distance of the matched
  # line, or the match is taken to have picked the wrong road.
  MAX_OFF_ROUTE_METERS = 100
  # The matched line may be at most this much longer than the recorded one.
  # Recorded lines zigzag and are already too long, so a match that is longer
  # still has wandered off on a detour.
  MAX_LENGTH_RATIO = 1.5
  DEFAULT_GPS_ACCURACY = 15
  MIN_GPS_ACCURACY = 5
  MAX_GPS_ACCURACY = 100

  def initialize(track, client: Valhalla::Client.new)
    @track = track
    @client = client
  end

  # Raises Valhalla::Client::Unavailable without touching the Track when the
  # server cannot be reached, so the Track is tried again on the next run.
  def call
    line, matched = build_line
    path = matched && line.size >= 2 ? line_string(line) : nil

    track.update!(matched_path: path, matched_lock_version: track.lock_version + 1)
    path
  rescue ActiveRecord::StaleObjectError
    # The Track changed while it was being matched; its new version is matched
    # on the next run.
    nil
  end

  private

  attr_reader :track, :client

  def build_line
    matched_any = false
    line = runs.flat_map do |costing, run|
      snapped = costing && run.size >= 2 ? match_run(run, costing) : nil
      matched_any ||= snapped.present?
      snapped || run.map { |point| coordinates(point) }
    end
    [line, matched_any]
  end

  # Consecutive points sharing one costing (nil: keep as recorded).
  def runs
    points.each_with_index
          .map { |point, index| [costing_for(point, index), point] }
          .chunk_while { |(a, _), (b, _)| a == b }
          .map { |run| [run.first.first, run.map(&:last)] }
  end

  # Matches a run chunk by chunk; a chunk that fails or does not pass the
  # checks keeps its recorded points. Chunks overlap by one point so the line
  # stays connected.
  def match_run(run, costing)
    pieces = run.each_slice(MAX_SHAPE_POINTS - 1).each_with_index.map do |slice, index|
      chunk = index.zero? ? slice : [run[(index * (MAX_SHAPE_POINTS - 1)) - 1], *slice]
      recorded = chunk.map { |point| coordinates(point) }
      snapped = client.trace_route(recorded, costing:, gps_accuracy: gps_accuracy(chunk))
      [plausible?(snapped, recorded) ? snapped : nil, recorded]
    end
    return nil if pieces.none?(&:first)

    pieces.flat_map { |snapped, recorded| snapped || recorded }
  end

  def plausible?(snapped, recorded)
    return false if snapped.blank? || recorded.size < 2

    row = Track.connection.select_one(Track.sanitize_sql_array([<<~SQL.squish, line_wkt(snapped), line_wkt(recorded)]))
      WITH snapped AS (SELECT ST_GeomFromText(?, 4326)::geography AS line),
           recorded AS (SELECT ST_GeomFromText(?, 4326) AS line)
      SELECT
        (SELECT percentile_cont(0.9) WITHIN GROUP (ORDER BY ST_Distance(snapped.line, dump.geom::geography))
           FROM ST_DumpPoints(recorded.line) AS dump) AS off_route_p90,
        ST_Length(snapped.line) AS snapped_length,
        ST_Length(recorded.line::geography) AS recorded_length
      FROM snapped, recorded
    SQL

    row['off_route_p90'].to_f <= MAX_OFF_ROUTE_METERS &&
      row['snapped_length'].to_f <= [row['recorded_length'].to_f, 1.0].max * MAX_LENGTH_RATIO
  end

  def costing_for(point, index)
    segment = segments.find { |candidate| covers?(candidate, point, index) }
    mode = segment&.transportation_mode || track.dominant_mode
    COSTING_BY_MODE[mode.to_s]
  end

  def covers?(segment, point, index)
    if segment.start_at && segment.end_at
      point.timestamp.between?(segment.start_at.to_i, segment.end_at.to_i)
    elsif segment.start_index && segment.end_index
      index.between?(segment.start_index, segment.end_index)
    else
      false
    end
  end

  def gps_accuracy(chunk)
    accuracies = chunk.filter_map(&:accuracy).sort
    return DEFAULT_GPS_ACCURACY if accuracies.empty?

    accuracies[accuracies.size / 2].clamp(MIN_GPS_ACCURACY, MAX_GPS_ACCURACY)
  end

  def points
    @points ||= track.points.not_anomaly.route_observations
                     .order(:timestamp, :id)
                     .select(:id, :lonlat, :timestamp, :accuracy)
                     .to_a
  end

  def segments
    @segments ||= track.track_segments.to_a
  end

  def coordinates(point)
    [point.lonlat.x, point.lonlat.y]
  end

  def line_wkt(coordinates)
    "LINESTRING(#{coordinates.map { |lon, lat| "#{lon} #{lat}" }.join(', ')})"
  end

  def line_string(coordinates)
    RGeo::Geographic.spherical_factory(srid: 4326).parse_wkt(line_wkt(coordinates))
  end
end

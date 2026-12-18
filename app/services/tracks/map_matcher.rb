# frozen_string_literal: true

# Snaps a Track to the road, path and railway network and stores the result in
# tracks.matched_path. original_path, distance and stats are left as recorded:
# the matched line only changes what the map can draw.
#
# The Track is cut into runs of one transportation mode (from its segments,
# else its dominant mode). Runs on foot, by bike, car, motorcycle or bus are
# matched with the fitting Valhalla costing. Train runs, and car and bus runs
# too, are also matched to the railway with OpenRailRouting when it is set up:
# speed alone cannot tell a regional train from a car, so whichever match lies
# closer to the recorded points wins. Every other run (boat, flight,
# stationary, unknown) keeps its recorded points. A matched run is only used
# when it stays close to the recorded points and does not take a detour;
# otherwise the recorded points are kept for that run too. Snapping a line to
# the wrong road is worse than leaving it as recorded.
class Tracks::MapMatcher
  COSTING_BY_MODE = {
    'walking' => 'pedestrian',
    'running' => 'pedestrian',
    'cycling' => 'bicycle',
    'driving' => 'auto',
    'motorcycle' => 'motorcycle',
    'bus' => 'bus'
  }.freeze
  RAIL_MODES = %w[driving bus train].freeze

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
  # On foot the map often lacks the way actually taken (a car park, a square,
  # a path nobody mapped) or has only the road centre where the walk was on
  # the pavement. Where this many recorded points in a row lie further than
  # DETOUR_METERS from the matched line, the smoothed recording is kept there.
  DETOUR_METERS = 20
  DETOUR_MIN_POINTS = 3
  DEFAULT_GPS_ACCURACY = 15
  MIN_GPS_ACCURACY = 5
  MAX_GPS_ACCURACY = 100

  def initialize(track, client: Valhalla::Client.new, rail_client: default_rail_client)
    @track = track
    @client = client
    @rail_client = rail_client
  end

  # Raises Valhalla::Client::Unavailable or OpenRailRouting::Client::Unavailable
  # without touching the Track when a server cannot be reached, so the Track is
  # tried again on the next run.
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

  attr_reader :track, :client, :rail_client

  def default_rail_client
    OPENRAILROUTING_URL.present? ? OpenRailRouting::Client.new : nil
  end

  def build_line
    matched_any = false
    line = runs.flat_map do |mode, run|
      snapped = run.size >= 2 ? match_run(run, mode) : nil
      matched_any ||= snapped.present?
      snapped || run.map { |point| coordinates(point) }
    end
    [line, matched_any]
  end

  # Consecutive points sharing one transportation mode.
  def runs
    points.each_with_index
          .map { |point, index| [mode_for(point, index), point] }
          .chunk_while { |(a, _), (b, _)| a == b }
          .map { |run| [run.first.first, run.map(&:last)] }
  end

  # Matches a run chunk by chunk; a chunk that fails or does not pass the
  # checks keeps its recorded points. Chunks overlap by one point so the line
  # stays connected.
  def match_run(run, mode)
    costing = COSTING_BY_MODE[mode]
    rail = rail_client && RAIL_MODES.include?(mode)
    return nil unless costing || rail

    pieces = run.each_slice(MAX_SHAPE_POINTS - 1).each_with_index.map do |slice, index|
      chunk = index.zero? ? slice : [run[(index * (MAX_SHAPE_POINTS - 1)) - 1], *slice]
      recorded = chunk.map { |point| coordinates(point) }
      [best_match(chunk, recorded, costing, rail), recorded]
    end
    return nil if pieces.none?(&:first)

    pieces.flat_map { |snapped, recorded| snapped || recorded }
  end

  # The plausible candidate that lies closest to the recorded points.
  def best_match(chunk, recorded, costing, rail)
    accuracy = gps_accuracy(chunk)
    candidates = []
    candidates << client.trace_route(recorded, costing:, gps_accuracy: accuracy) if costing
    candidates << rail_client.match(recorded, times: chunk.map(&:timestamp), gps_accuracy: accuracy) if rail

    best = candidates.compact
                     .filter_map { |line| (fit = fit(line, recorded)) && [line, fit] }
                     .min_by { |_line, fit| fit }
                     &.first
    best && costing == 'pedestrian' && best.equal?(candidates.first) ? keep_detours(best, recorded) : best
  end

  # Mean distance of the recorded points from a plausible line, else nil.
  def fit(snapped, recorded)
    return nil if snapped.blank? || recorded.size < 2

    row = Track.connection.select_one(Track.sanitize_sql_array([<<~SQL.squish, line_wkt(snapped), line_wkt(recorded)]))
      WITH snapped AS (SELECT ST_GeomFromText(?, 4326)::geography AS line),
           recorded AS (SELECT ST_GeomFromText(?, 4326) AS line),
           off_route AS (
             SELECT ST_Distance(snapped.line, dump.geom::geography) AS meters
             FROM snapped, recorded, ST_DumpPoints(recorded.line) AS dump
           )
      SELECT
        (SELECT percentile_cont(0.9) WITHIN GROUP (ORDER BY meters) FROM off_route) AS off_route_p90,
        (SELECT avg(meters) FROM off_route) AS off_route_mean,
        ST_Length(snapped.line) AS snapped_length,
        ST_Length(recorded.line::geography) AS recorded_length
      FROM snapped, recorded
    SQL

    plausible = row['off_route_p90'].to_f <= MAX_OFF_ROUTE_METERS &&
                row['snapped_length'].to_f <= [row['recorded_length'].to_f, 1.0].max * MAX_LENGTH_RATIO
    plausible ? row['off_route_mean'].to_f : nil
  end

  # Replaces each stretch where the walk left the matched line with the
  # smoothed recording, joined to the matched line where the walk is back on
  # it. When the matched line runs back and forth so the stretches cannot be
  # placed along it, the whole chunk keeps its smoothed recording.
  def keep_detours(snapped, recorded)
    offsets = line_offsets(snapped, recorded)
    stretches = detour_stretches(offsets.map(&:first))
    return snapped if stretches.empty?

    smoothed = smooth(recorded)
    line = []
    cursor = 0.0
    stretches.each do |first, last|
      from = first.zero? ? 0.0 : offsets[first - 1].last
      to = last == recorded.size - 1 ? 1.0 : offsets[last + 1].last
      return smoothed if from < cursor || to < from

      line.concat(line_part(snapped, cursor, from))
      line.concat(smoothed[first..last])
      cursor = to
    end
    line.concat(line_part(snapped, cursor, 1.0))
  end

  # [distance in metres, fraction along the line] for every recorded point.
  def line_offsets(snapped, recorded)
    sql = Track.sanitize_sql_array([<<~SQL.squish, line_wkt(snapped), line_wkt(recorded)])
      WITH snapped AS (SELECT ST_GeomFromText(?, 4326) AS line),
           recorded AS (SELECT ST_GeomFromText(?, 4326) AS line)
      SELECT ST_Distance(snapped.line::geography, dump.geom::geography), ST_LineLocatePoint(snapped.line, dump.geom)
      FROM snapped, recorded, ST_DumpPoints(recorded.line) AS dump
      ORDER BY dump.path
    SQL
    Track.connection.select_rows(sql).map { |meters, fraction| [meters.to_f, fraction.to_f] }
  end

  # [first, last] index pairs of runs of at least DETOUR_MIN_POINTS points off the line.
  def detour_stretches(distances)
    distances.each_with_index
             .chunk_while { |(a, _), (b, _)| (a > DETOUR_METERS) == (b > DETOUR_METERS) }
             .select { |run| run.first.first > DETOUR_METERS && run.size >= DETOUR_MIN_POINTS }
             .map { |run| [run.first.last, run.last.last] }
  end

  def line_part(snapped, from, to)
    return [] if to <= from

    geojson = Track.connection.select_value(Track.sanitize_sql_array(
                                              ['SELECT ST_AsGeoJSON(ST_LineSubstring(ST_GeomFromText(?, 4326), ?, ?))',
                                               line_wkt(snapped), from, to]
                                            ))
    part = JSON.parse(geojson)
    # A part of no length comes back as a point; it adds nothing to the line.
    part['type'] == 'LineString' ? part['coordinates'] : []
  end

  # Weights each inner point 2:1:1 with its neighbours, which takes the
  # zigzag out of a slow walk without moving its ends.
  def smooth(coordinates)
    coordinates.each_with_index.map do |(lon, lat), index|
      next [lon, lat] if index.zero? || index == coordinates.size - 1

      before = coordinates[index - 1]
      after = coordinates[index + 1]
      [(before[0] + (2 * lon) + after[0]) / 4.0, (before[1] + (2 * lat) + after[1]) / 4.0]
    end
  end

  def mode_for(point, index)
    segment = segments.find { |candidate| covers?(candidate, point, index) }
    (segment&.transportation_mode || track.dominant_mode).to_s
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

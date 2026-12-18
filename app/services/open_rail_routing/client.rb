# frozen_string_literal: true

# Talks to an OpenRailRouting server (OPENRAILROUTING_URL), a GraphHopper fork
# that routes on railway tracks, for map matching train rides.
class OpenRailRouting::Client
  # The server could not be reached or failed; nothing about the shape is known.
  class Unavailable < StandardError; end

  TIMEOUT_SECONDS = 30
  PROFILE = 'all_tracks'
  # GraphHopper's answer when a shape cannot be matched to the network.
  MATCH_FAILURE_STATUS = 400

  def initialize(base_url = OPENRAILROUTING_URL)
    @base_url = base_url.to_s.chomp('/')
  end

  # Snaps a recorded shape to the railway network. shape is [[lon, lat], ...],
  # times the matching Unix timestamps. Returns the snapped line as
  # [[lon, lat], ...], or nil when no railway fits the shape.
  def match(shape, times:, gps_accuracy:)
    response = post(gpx(shape, times), gps_accuracy)
    return nil if response.code == MATCH_FAILURE_STATUS
    raise Unavailable, "OpenRailRouting answered #{response.code}" unless response.success?

    line = response.parsed_response.dig('paths', 0, 'points', 'coordinates') || []
    line = line.map { |lon, lat| [lon, lat] }
    line.size >= 2 ? line : nil
  end

  private

  attr_reader :base_url

  def gpx(shape, times)
    points = shape.zip(times).map do |(lon, lat), time|
      %(<trkpt lat="#{lat}" lon="#{lon}"><time>#{Time.zone.at(time).utc.iso8601}</time></trkpt>)
    end
    '<?xml version="1.0"?><gpx version="1.1" creator="dawarich"><trk><trkseg>' \
      "#{points.join}</trkseg></trk></gpx>"
  end

  def post(body, gps_accuracy)
    HTTParty.post(
      "#{base_url}/match",
      query: { profile: PROFILE, gps_accuracy:, points_encoded: false, instructions: false },
      headers: { 'Content-Type' => 'application/gpx+xml' },
      body:,
      timeout: TIMEOUT_SECONDS
    )
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError => e
    raise Unavailable, "#{e.class}: #{e.message}"
  end
end

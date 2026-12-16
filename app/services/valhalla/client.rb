# frozen_string_literal: true

# Talks to a Valhalla routing server (VALHALLA_URL) for map matching.
class Valhalla::Client
  # The server could not be reached or failed; nothing about the shape is known.
  class Unavailable < StandardError; end

  TIMEOUT_SECONDS = 30
  # Valhalla's answers when a shape cannot be matched to the network: no
  # roads near the points, or no path through them.
  MATCH_FAILURE_STATUS = 400

  def initialize(base_url = VALHALLA_URL)
    @base_url = base_url.to_s.chomp('/')
  end

  # Snaps a recorded shape to the network for one costing model ('auto',
  # 'pedestrian', 'bicycle', 'bus', 'motorcycle'). shape is [[lon, lat], ...].
  # Returns the snapped line as [[lon, lat], ...], or nil when Valhalla finds
  # no match.
  def trace_route(shape, costing:, gps_accuracy:)
    response = post('/trace_route', trace_body(shape, costing, gps_accuracy))
    return nil if response.code == MATCH_FAILURE_STATUS
    raise Unavailable, "Valhalla answered #{response.code}" unless response.success?

    legs = response.parsed_response.dig('trip', 'legs') || []
    line = legs.flat_map { |leg| Valhalla::Polyline.decode(leg['shape'].to_s) }
    line.size >= 2 ? line : nil
  end

  private

  attr_reader :base_url

  def trace_body(shape, costing, gps_accuracy)
    {
      shape: shape.map { |lon, lat| { lat:, lon: } },
      costing:,
      shape_match: 'map_snap',
      directions_type: 'none',
      trace_options: {
        gps_accuracy:,
        search_radius: (gps_accuracy * 2).clamp(50, 200)
      }
    }
  end

  def post(path, body)
    HTTParty.post(
      "#{base_url}#{path}",
      headers: { 'Content-Type' => 'application/json' },
      body: body.to_json,
      timeout: TIMEOUT_SECONDS
    )
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError => e
    raise Unavailable, "#{e.class}: #{e.message}"
  end
end

# frozen_string_literal: true

# Decodes the encoded polylines Valhalla returns (precision 6).
module Valhalla::Polyline
  PRECISION = 1e6

  # Returns [[lon, lat], ...].
  def self.decode(encoded)
    coordinates = []
    index = 0
    lat = 0
    lon = 0

    while index < encoded.length
      delta_lat, index = next_value(encoded, index)
      delta_lon, index = next_value(encoded, index)
      lat += delta_lat
      lon += delta_lon
      coordinates << [lon / PRECISION, lat / PRECISION]
    end

    coordinates
  end

  def self.next_value(encoded, index)
    result = 0
    shift = 0
    loop do
      byte = encoded[index].ord - 63
      index += 1
      result |= (byte & 0x1f) << shift
      shift += 5
      break if byte < 0x20
    end
    [result.odd? ? ~(result >> 1) : result >> 1, index]
  end
  private_class_method :next_value
end

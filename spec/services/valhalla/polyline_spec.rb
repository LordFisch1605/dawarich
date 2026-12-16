# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Valhalla::Polyline do
  it 'decodes a precision-6 polyline into [lon, lat] pairs' do
    # The reference polyline from Google's format documentation, which encodes
    # (38.5, -120.2), (40.7, -120.95), (43.252, -126.453) at precision 5, so
    # at precision 6 every value is a tenth of that.
    decoded = described_class.decode('_p~iF~ps|U_ulLnnqC_mqNvxq`@')

    expected = [[-12.02, 3.85], [-12.095, 4.07], [-12.6453, 4.3252]]
    decoded.zip(expected).each do |(lon, lat), (expected_lon, expected_lat)|
      expect(lon).to be_within(1e-9).of(expected_lon)
      expect(lat).to be_within(1e-9).of(expected_lat)
    end
  end

  it 'returns no coordinates for an empty string' do
    expect(described_class.decode('')).to eq([])
  end
end

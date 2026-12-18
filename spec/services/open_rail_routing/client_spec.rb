# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OpenRailRouting::Client do
  subject(:client) { described_class.new('http://rail.test:8989/') }

  let(:shape) { [[8.0, 50.0], [8.001, 50.001]] }
  let(:times) { [1_765_000_000, 1_765_000_060] }
  let(:endpoint) { %r{\Ahttp://rail\.test:8989/match\?} }

  def match_body(coordinates)
    { paths: [{ points: { type: 'LineString', coordinates: } }] }.to_json
  end

  it 'posts the shape as GPX and returns the snapped line' do
    stub = stub_request(:post, endpoint)
           .with(query: hash_including('profile' => 'all_tracks', 'gps_accuracy' => '20'),
                 headers: { 'Content-Type' => 'application/gpx+xml' }) do |request|
             request.body.include?('<trkpt lat="50.001" lon="8.001"><time>2025-12-06T05:47:40Z</time>')
           end
           .to_return(status: 200, body: match_body([[8.0, 50.0], [8.0005, 50.0004], [8.001, 50.001]]),
                      headers: { 'Content-Type' => 'application/json' })

    line = client.match(shape, times:, gps_accuracy: 20)

    expect(stub).to have_been_requested
    expect(line).to eq([[8.0, 50.0], [8.0005, 50.0004], [8.001, 50.001]])
  end

  it 'returns nil when no railway fits the shape' do
    stub_request(:post, endpoint).to_return(status: 400, body: { message: 'Sequence is broken' }.to_json,
                                            headers: { 'Content-Type' => 'application/json' })

    expect(client.match(shape, times:, gps_accuracy: 20)).to be_nil
  end

  it 'raises Unavailable when the server fails' do
    stub_request(:post, endpoint).to_return(status: 503)

    expect { client.match(shape, times:, gps_accuracy: 20) }.to raise_error(described_class::Unavailable)
  end

  it 'raises Unavailable when the server cannot be reached' do
    stub_request(:post, endpoint).to_raise(Errno::ECONNREFUSED)

    expect { client.match(shape, times:, gps_accuracy: 20) }.to raise_error(described_class::Unavailable)
  end
end

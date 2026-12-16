# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Valhalla::Client do
  subject(:client) { described_class.new('http://valhalla.test:8002/') }

  let(:shape) { [[8.0, 50.0], [8.001, 50.001]] }
  let(:endpoint) { 'http://valhalla.test:8002/trace_route' }

  def trip_with_legs(*shapes)
    { trip: { legs: shapes.map { |encoded| { shape: encoded } } } }.to_json
  end

  it 'posts the shape with the costing and returns the snapped line' do
    stub = stub_request(:post, endpoint)
           .with { |request| JSON.parse(request.body).values_at('costing', 'shape_match') == %w[auto map_snap] }
           .to_return(status: 200, body: trip_with_legs('_p~iF~ps|U_ulLnnqC'),
                      headers: { 'Content-Type' => 'application/json' })

    line = client.trace_route(shape, costing: 'auto', gps_accuracy: 10)

    expect(stub).to have_been_requested
    expect(line.size).to eq(2)
    expect(line.first[0]).to be_within(1e-9).of(-12.02)
  end

  it 'joins the shapes of all legs' do
    stub_request(:post, endpoint)
      .to_return(status: 200, body: trip_with_legs('_p~iF~ps|U_ulLnnqC', '_p~iF~ps|U_ulLnnqC'),
                 headers: { 'Content-Type' => 'application/json' })

    expect(client.trace_route(shape, costing: 'auto', gps_accuracy: 10).size).to eq(4)
  end

  it 'returns nil when Valhalla cannot match the shape' do
    stub_request(:post, endpoint)
      .to_return(status: 400, body: { error_code: 443, error: 'Map Match algorithm failed' }.to_json,
                 headers: { 'Content-Type' => 'application/json' })

    expect(client.trace_route(shape, costing: 'auto', gps_accuracy: 10)).to be_nil
  end

  it 'raises Unavailable when Valhalla fails' do
    stub_request(:post, endpoint).to_return(status: 503)

    expect { client.trace_route(shape, costing: 'auto', gps_accuracy: 10) }
      .to raise_error(described_class::Unavailable)
  end

  it 'raises Unavailable when Valhalla cannot be reached' do
    stub_request(:post, endpoint).to_raise(Errno::ECONNREFUSED)

    expect { client.trace_route(shape, costing: 'auto', gps_accuracy: 10) }
      .to raise_error(described_class::Unavailable)
  end
end

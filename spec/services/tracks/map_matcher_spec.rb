# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatcher do
  # Stands in for Valhalla: returns the recorded shape moved north by
  # `offset_degrees` and remembers every request.
  let(:fake_valhalla) do
    Class.new do
      attr_reader :requests

      def initialize(offset_degrees: 0.0001, result: :shifted)
        @offset_degrees = offset_degrees
        @result = result
        @requests = []
      end

      def trace_route(shape, costing:, gps_accuracy:)
        @requests << { shape:, costing:, gps_accuracy: }
        raise Valhalla::Client::Unavailable, 'down' if @result == :unavailable
        return nil if @result == :no_match

        shape.map { |lon, lat| [lon, lat + @offset_degrees] }
      end
    end
  end

  let(:user) { create(:user) }
  let(:start_time) { Time.zone.parse('2026-12-01 10:00:00') }
  let(:track) do
    create(:track, user:, dominant_mode: :driving, start_at: start_time, end_at: start_time + 10.minutes,
                   original_path: 'LINESTRING(8.0 50.0, 8.009 50.0)')
  end

  # Ten points heading east, one a minute, about 70 m apart.
  def add_points(count: 10, from: 0, anomaly_at: nil)
    (from...(from + count)).map do |i|
      create(:point, user:, track:, longitude: 8.0 + (i * 0.001), latitude: 50.0,
                     timestamp: (start_time + i.minutes).to_i, accuracy: 12, anomaly: i == anomaly_at)
    end
  end

  def matched_coordinates(track)
    track.reload.matched_path.coordinates
  end

  it 'stores the snapped line and marks the track as matched' do
    add_points
    client = fake_valhalla.new

    described_class.new(track, client:).call

    track.reload
    expect(track.matched_path).to be_present
    expect(track.matched_lock_version).to eq(track.lock_version)
    expect(matched_coordinates(track).first[1]).to be_within(1e-6).of(50.0001)
    expect(client.requests.map { |r| r[:costing] }).to eq(['auto'])
    expect(client.requests.first[:gps_accuracy]).to eq(12)
  end

  it 'leaves original_path and distance as recorded' do
    add_points

    expect { described_class.new(track, client: fake_valhalla.new).call }
      .not_to(change { track.reload.slice(:original_path, :distance) })
  end

  it 'does not send anomalies to Valhalla' do
    add_points(anomaly_at: 4)
    client = fake_valhalla.new

    described_class.new(track, client:).call

    expect(client.requests.first[:shape].size).to eq(9)
  end

  it 'keeps the recorded line when the snapped line is far from the points' do
    add_points

    described_class.new(track, client: fake_valhalla.new(offset_degrees: 0.01)).call

    track.reload
    expect(track.matched_path).to be_nil
    expect(track.matched_lock_version).to eq(track.lock_version)
  end

  it 'keeps the recorded line when Valhalla finds no match' do
    add_points

    described_class.new(track, client: fake_valhalla.new(result: :no_match)).call

    expect(track.reload.matched_path).to be_nil
  end

  it 'does not ask Valhalla for modes without a road network' do
    track.update!(dominant_mode: :train)
    add_points
    client = fake_valhalla.new

    described_class.new(track, client:).call

    expect(client.requests).to be_empty
    expect(track.reload.matched_path).to be_nil
    expect(track.matched_lock_version).to eq(track.lock_version)
  end

  it 'matches each segment with its own costing and keeps the train part as recorded' do
    add_points
    create(:track_segment, track:, transportation_mode: :walking,
                           start_at: start_time, end_at: start_time + 4.minutes)
    create(:track_segment, track:, transportation_mode: :train,
                           start_at: start_time + 5.minutes, end_at: start_time + 9.minutes)
    client = fake_valhalla.new

    described_class.new(track, client:).call

    expect(client.requests.map { |r| r[:costing] }).to eq(['pedestrian'])
    expect(client.requests.first[:shape].size).to eq(5)
    latitudes = matched_coordinates(track).map { |_lon, lat| lat.round(6) }
    expect(latitudes.first(5)).to all(eq(50.0001))
    expect(latitudes.last(5)).to all(eq(50.0))
  end

  it 'leaves the track untouched when Valhalla is unavailable' do
    add_points

    expect { described_class.new(track, client: fake_valhalla.new(result: :unavailable)).call }
      .to raise_error(Valhalla::Client::Unavailable)
    expect(track.reload.matched_lock_version).to be_nil
  end
end

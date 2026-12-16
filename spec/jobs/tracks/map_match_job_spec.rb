# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatchJob do
  let(:user) { create(:user) }
  let!(:pending) { create(:track, user:, start_at: 3.hours.ago, end_at: 2.hours.ago) }

  before do
    allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(true)
    allow(Tracks::MapMatcher).to receive(:new).and_wrap_original do |_original, track|
      instance_double(Tracks::MapMatcher, call: matched << track.id)
    end
  end

  let(:matched) { [] }

  it 'matches tracks that were never matched' do
    described_class.perform_now

    expect(matched).to eq([pending.id])
  end

  it 'skips tracks matched at their current version' do
    pending.update_columns(matched_lock_version: pending.lock_version)

    described_class.perform_now

    expect(matched).to be_empty
  end

  it 'matches again a track that changed since it was matched' do
    pending.update_columns(matched_lock_version: pending.lock_version - 1)

    described_class.perform_now

    expect(matched).to eq([pending.id])
  end

  it 'waits until a track has not grown for a while' do
    pending.update_columns(end_at: 5.minutes.ago)

    described_class.perform_now

    expect(matched).to be_empty
  end

  it 'queues the next batch when this one was full' do
    stub_const("#{described_class}::BATCH_SIZE", 1)

    expect { described_class.perform_now }.to have_enqueued_job(described_class)
  end

  it 'does nothing without a Valhalla server' do
    allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)

    described_class.perform_now

    expect(matched).to be_empty
  end

  it 'stops the batch quietly when Valhalla is unavailable' do
    allow(Tracks::MapMatcher).to receive(:new).and_raise(Valhalla::Client::Unavailable, 'down')

    expect { described_class.perform_now }.not_to raise_error
  end
end

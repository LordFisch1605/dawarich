# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tracks::MapMatchingRun do
  let(:dir) { Pathname.new(Dir.mktmpdir) }
  let(:user) { create(:user) }
  let(:matched) { [] }
  let!(:clock) { [Time.current] }
  # Advances the clock instead of sleeping, so the idle wait ends at once.
  let(:sleeper) { ->(seconds) { clock[0] += seconds } }

  before do
    stub_const("#{described_class}::DIR", dir)
    allow(Time).to receive(:current) { clock[0] }
    allow(Tracks::MapMatcher).to receive(:new).and_wrap_original do |_original, track|
      track.update_columns(matched_lock_version: track.lock_version)
      instance_double(Tracks::MapMatcher, call: matched << track.id)
    end
  end

  after { FileUtils.rm_rf(dir) }

  def track(ended: 2.hours.ago)
    create(:track, user:, start_at: ended - 1.hour, end_at: ended)
  end

  describe '#call' do
    it 'matches pending Tracks once and reports the count' do
      tracks = [track, track(ended: 3.hours.ago)]

      expect(described_class.new(idle_minutes: 2, sleeper:).call).to eq(2)
      expect(matched).to match_array(tracks.map(&:id))
    end

    it 'skips Tracks matched at their current version and Tracks that may still grow' do
      done = track
      done.update_columns(matched_lock_version: done.lock_version)
      track(ended: 5.minutes.ago)

      described_class.new(idle_minutes: 1, sleeper:).call

      expect(matched).to be_empty
    end

    it 'matches a Track that settles during the idle wait and waits again after it' do
      late = track(ended: 25.minutes.ago)
      waits = []
      sleeper = lambda do |seconds|
        waits << clock[0]
        clock[0] += seconds
      end

      described_class.new(idle_minutes: 15, poll_seconds: 60, sleeper:).call

      expect(matched).to eq([late.id])
      # 6 waits until the Track has settled (more than 30 minutes ago), then
      # 15 idle minutes after its match.
      expect(waits.size).to eq(21)
    end

    it 'tries a Track whose match did not stick only once per version' do
      stuck = track
      allow(Tracks::MapMatcher).to receive(:new).and_wrap_original do |_original, t|
        instance_double(Tracks::MapMatcher, call: matched << t.id)
      end

      described_class.new(idle_minutes: 1, sleeper:).call

      expect(matched).to eq([stuck.id])
    end

    it 'writes its progress for the settings card' do
      track
      described_class.new(idle_minutes: 1, sleeper:).call

      progress = JSON.parse(dir.join('progress.json').read)
      expect(progress).to include('phase' => 'waiting', 'matched' => 1, 'pending' => 0)
    end

    it 'lets an unreachable engine end the run' do
      track
      allow(Tracks::MapMatcher).to receive(:new).and_raise(Valhalla::Client::Unavailable, 'down')

      expect { described_class.new(idle_minutes: 1, sleeper:).call }.to raise_error(Valhalla::Client::Unavailable)
    end
  end

  describe '.status' do
    def host(**data)
      dir.join('host.json').write(data.to_json)
    end

    it 'is never before the first run' do
      expect(described_class.status).to have_attributes(state: 'never', active?: false)
    end

    it 'is requested after an admin asked for a run' do
      described_class.request!(user_id: user.id)

      expect(described_class.status).to have_attributes(state: 'requested', active?: true)
      expect(JSON.parse(dir.join('request').read)).to include('user_id' => user.id)
    end

    it 'offers a new request when the host job did not pick the last one up' do
      described_class.request!(user_id: user.id)
      FileUtils.touch(dir.join('request'), mtime: 11.minutes.ago.to_time)

      expect(described_class.status.state).to eq('never')
    end

    it 'shows the phase of a running host job, and the matching progress while it matches' do
      host(state: 'running', phase: 'matching', started_at: 5.minutes.ago.iso8601)
      dir.join('progress.json').write({ phase: 'waiting', matched: 7 }.to_json)

      expect(described_class.status).to have_attributes(state: 'running', phase: 'waiting', matched: 7, active?: true)
    end

    it 'treats a run that never finished as failed' do
      host(state: 'running', phase: 'matching', started_at: 5.hours.ago.iso8601)

      expect(described_class.status).to have_attributes(state: 'failed', active?: false)
    end

    it 'reports a finished run with its time and the Tracks still pending' do
      host(state: 'done', phase: 'done', started_at: 1.hour.ago.iso8601, finished_at: 30.minutes.ago.iso8601)
      track

      expect(described_class.status).to have_attributes(state: 'done', pending: 1)
      expect(described_class.status.finished_at).to be_within(1.second).of(30.minutes.ago)
    end
  end
end

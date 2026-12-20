# frozen_string_literal: true

# One map matching run: matches every pending Track, then keeps matching
# Tracks that settle meanwhile until none has come for idle_minutes.
#
# The routing engines (Valhalla, OpenRailRouting) need not run all day. A host
# job (docker/map-matching/) starts them, runs this through
# `bin/rails map_matching:run`, and stops them again: every night, and when an
# admin asks for a run in Settings > Background jobs. The host job and this app
# share the folder DIR (the storage volume):
#
#   request        written here when an admin asks for a run; the host job's
#                  path unit starts the run and deletes it
#   host.json      written by the host job: state running/done/failed, phase
#                  starting/matching/stopping, times, error message
#   progress.json  written by this class while it runs: phase matching/waiting,
#                  Tracks matched so far, Tracks still pending
class Tracks::MapMatchingRun
  DIR = Pathname.new(ENV.fetch('MAP_MATCHING_RUN_DIR', Rails.root.join('storage/map_matching').to_s))
  BATCH_SIZE = 100
  # A Track that ended recently may still be extended by arriving points.
  SETTLE_TIME = 30.minutes
  DEFAULT_IDLE_MINUTES = 15
  POLL_SECONDS = 60
  # A run the host job has not finished after this long has died with it (a
  # reboot, a kill); the card stops showing it as running.
  STALE_AFTER = 4.hours
  # A request the host job has not picked up after this long may be asked again.
  REQUEST_STALE_AFTER = 10.minutes

  Status = Struct.new(:state, :phase, :matched, :pending, :started_at, :finished_at, :requested_at, :message,
                      keyword_init: true) do
    def active?
      %w[requested running].include?(state)
    end
  end

  def self.pending_tracks
    Track.where('matched_lock_version IS DISTINCT FROM lock_version')
         .where(end_at: ...SETTLE_TIME.ago)
  end

  def self.request!(user_id:)
    DIR.mkpath
    write_json(DIR.join('request'), requested_at: Time.current.iso8601, user_id:)
  end

  def self.status
    host = read_json(DIR.join('host.json'))
    progress = read_json(DIR.join('progress.json'))
    requested_at = request_time

    Status.new(
      state: state_of(host, requested_at),
      phase: host['phase'] == 'matching' ? progress['phase'] || 'matching' : host['phase'],
      matched: progress['matched'],
      pending: pending_tracks.count,
      started_at: parse_time(host['started_at']),
      finished_at: parse_time(host['finished_at']),
      requested_at:,
      message: host['message'].presence
    )
  end

  # The host's request waits until the next run; one older than
  # REQUEST_STALE_AFTER was not picked up, and the card offers a new one.
  def self.state_of(host, requested_at)
    running = host['state'] == 'running'
    return 'failed' if running && parse_time(host['started_at']).to_i < STALE_AFTER.ago.to_i
    return 'running' if running
    return 'requested' if requested_at && requested_at > REQUEST_STALE_AFTER.ago

    host['state'].presence || 'never'
  end

  def self.request_time
    path = DIR.join('request')
    path.exist? ? Time.zone.at(path.mtime) : nil
  end

  def self.read_json(path)
    path.exist? ? JSON.parse(path.read) : {}
  rescue JSON::ParserError
    {}
  end

  def self.write_json(path, data)
    tmp = path.sub_ext(".#{Process.pid}.tmp")
    tmp.write(data.to_json)
    tmp.rename(path)
  end

  def self.parse_time(value)
    value.present? ? Time.zone.parse(value) : nil
  end

  private_class_method :state_of, :request_time, :read_json, :parse_time

  def initialize(idle_minutes: DEFAULT_IDLE_MINUTES, poll_seconds: POLL_SECONDS, sleeper: ->(s) { sleep(s) })
    @idle_seconds = idle_minutes * 60
    @poll_seconds = poll_seconds
    @sleeper = sleeper
    @matched = 0
    # Track id => lock_version already tried in this run. A Track whose match
    # did not stick at that version (it changed meanwhile, see MapMatcher) is
    # tried again only once it has a new version, so the run always ends.
    @tried = {}
  end

  # Raises Valhalla::Client::Unavailable or OpenRailRouting::Client::Unavailable
  # when an engine cannot be reached. Returns the number of Tracks matched.
  def call
    idle_since = Time.current
    loop do
      idle_since = Time.current if match_pending.positive?
      write_progress('waiting')
      break if Time.current - idle_since >= idle_seconds

      sleeper.call(poll_seconds)
    end
    matched
  end

  private

  attr_reader :idle_seconds, :poll_seconds, :sleeper, :matched, :tried

  def match_pending
    count = 0
    while (tracks = next_batch).any?
      tracks.each do |track|
        tried[track.id] = track.lock_version
        Tracks::MapMatcher.new(track).call
      end
      count += tracks.size
      @matched += tracks.size
      write_progress('matching')
    end
    count
  end

  def next_batch
    scope = self.class.pending_tracks.order(end_at: :desc).limit(BATCH_SIZE)
    return scope.to_a if tried.empty?

    pairs = tried.map { |id, version| "(#{Integer(id)}, #{Integer(version)})" }.join(', ')
    scope.where("(tracks.id, tracks.lock_version) NOT IN (#{pairs})").to_a
  end

  def write_progress(phase)
    DIR.mkpath
    self.class.write_json(
      DIR.join('progress.json'),
      phase:, matched:, pending: self.class.pending_tracks.count, updated_at: Time.current.iso8601
    )
  end
end

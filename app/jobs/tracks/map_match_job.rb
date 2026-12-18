# frozen_string_literal: true

# Matches Tracks that were never matched, or changed since, in batches.
# Scheduled every 15 minutes; a full batch queues the next one at once, so a
# history that was just imported or recalculated is worked through without
# waiting for the schedule.
class Tracks::MapMatchJob < ApplicationJob
  queue_as :low_priority

  BATCH_SIZE = 100
  # A Track that ended recently may still be extended by arriving points.
  SETTLE_TIME = 30.minutes

  def perform
    return unless DawarichSettings.map_matching_enabled?

    tracks = pending_tracks.to_a
    tracks.each { |track| Tracks::MapMatcher.new(track).call }

    self.class.perform_later if tracks.size == BATCH_SIZE
  rescue Valhalla::Client::Unavailable, OpenRailRouting::Client::Unavailable => e
    Rails.logger.warn("Tracks::MapMatchJob: #{e.class.module_parent} unavailable, " \
                      "retrying on the next run: #{e.message}")
  end

  private

  def pending_tracks
    Track.where('matched_lock_version IS DISTINCT FROM lock_version')
         .where(end_at: ...SETTLE_TIME.ago)
         .order(end_at: :desc)
         .limit(BATCH_SIZE)
  end
end

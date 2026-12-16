# frozen_string_literal: true

class AddMapMatchingToTracks < ActiveRecord::Migration[8.1]
  def change
    # The Track's line snapped to the road and path network by
    # Tracks::MapMatcher. original_path stays as recorded.
    add_column :tracks, :matched_path, :line_string, srid: 4326, geographic: false
    # lock_version the Track had when it was last matched; a Track whose
    # lock_version moved on since (or that was never matched) is matched again.
    add_column :tracks, :matched_lock_version, :integer
  end
end

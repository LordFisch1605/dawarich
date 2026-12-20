# frozen_string_literal: true

namespace :map_matching do
  desc 'Match all pending Tracks, then keep matching new ones until none came for IDLE_MINUTES ' \
       '(default 15). Run by the host job in docker/map-matching/ while the routing engines are up.'
  task :run, [:idle_minutes] => :environment do |_task, args|
    abort 'map_matching: VALHALLA_URL is not set' unless DawarichSettings.map_matching_enabled?

    idle_minutes = Integer(args[:idle_minutes] || ENV.fetch('IDLE_MINUTES', Tracks::MapMatchingRun::DEFAULT_IDLE_MINUTES))
    matched = Tracks::MapMatchingRun.new(idle_minutes:).call
    puts "map_matching: #{matched} Tracks matched"
  rescue Valhalla::Client::Unavailable, OpenRailRouting::Client::Unavailable => e
    abort "map_matching: #{e.class.module_parent} unavailable: #{e.message}"
  end
end

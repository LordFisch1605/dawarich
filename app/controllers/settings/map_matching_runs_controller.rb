# frozen_string_literal: true

# The map matching card in Settings > Background jobs: shows the state of the
# last run and lets an admin ask the host job for a run now (Tracks::MapMatchingRun).
class Settings::MapMatchingRunsController < ApplicationController
  before_action :authenticate_user!
  before_action :authenticate_self_hosted!
  before_action :authenticate_admin!
  before_action :require_map_matching!

  def show
    render partial: 'settings/background_jobs/map_matching_run',
           locals: { status: Tracks::MapMatchingRun.status }
  end

  def create
    if Tracks::MapMatchingRun.status.active?
      redirect_to settings_background_jobs_path, alert: t('controllers.settings.map_matching_runs.already_running')
    else
      Tracks::MapMatchingRun.request!(user_id: current_user.id)
      redirect_to settings_background_jobs_path, notice: t('controllers.settings.map_matching_runs.requested')
    end
  end

  private

  def require_map_matching!
    head :not_found unless DawarichSettings.map_matching_enabled?
  end
end

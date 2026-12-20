# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/settings/map_matching_run', type: :request do
  let(:dir) { Pathname.new(Dir.mktmpdir) }
  let(:admin) { create(:user, admin: true) }

  before do
    stub_const('Tracks::MapMatchingRun::DIR', dir)
    allow(DawarichSettings).to receive(:self_hosted?).and_return(true)
    allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(true)
  end

  after { FileUtils.rm_rf(dir) }

  def card
    Nokogiri::HTML(response.body).at_css('[data-testid="map-matching-run-card"]')
  end

  context 'when signed in as an admin' do
    before { sign_in admin }

    it 'shows the card on the background jobs page, in English and German' do
      %w[en de].each do |locale|
        admin.update!(settings: { 'locale' => locale })
        get settings_background_jobs_url

        expect(response.body).not_to include('translation missing')
        expect(card.at_css('[role="status"]').text.strip).to eq(locale == 'en' ? 'Not run yet' : 'Noch nicht gelaufen')
        expect(card.at_css('button')['disabled']).to be_nil
        expect(card.at_css('[data-controller="frame-poll"]')).to be_nil
      end
    end

    it 'asks the host job for a run and then polls its state' do
      post settings_map_matching_run_url

      expect(response).to redirect_to(settings_background_jobs_url)
      expect(dir.join('request')).to exist

      get settings_map_matching_run_url

      expect(card.at_css('[role="status"]').text.strip).to eq('Requested, starting shortly')
      expect(card.at_css('button')['disabled']).to be_present
      expect(card.at_css('[data-controller="frame-poll"]')).to be_present
    end

    it 'does not ask again while a run is going' do
      dir.join('host.json').write({ state: 'running', phase: 'starting', started_at: Time.current.iso8601 }.to_json)

      post settings_map_matching_run_url

      expect(flash[:alert]).to eq('Map matching is already running.')
      expect(dir.join('request')).not_to exist
    end

    it 'shows a finished run' do
      dir.join('host.json').write({ state: 'done', phase: 'done', started_at: 1.hour.ago.iso8601,
                                    finished_at: 50.minutes.ago.iso8601 }.to_json)
      dir.join('progress.json').write({ phase: 'waiting', matched: 4 }.to_json)

      get settings_map_matching_run_url

      expect(card.at_css('[role="status"]').text).to include('Finished', '4 Tracks matched')
    end

    it 'is not there without a routing engine' do
      allow(DawarichSettings).to receive(:map_matching_enabled?).and_return(false)

      get settings_background_jobs_url
      expect(card).to be_nil

      post settings_map_matching_run_url
      expect(response).to have_http_status(:not_found)
    end
  end

  context 'when signed in as a user who is no admin' do
    before { sign_in create(:user, admin: false) }

    it 'neither shows the card nor accepts a request' do
      get settings_background_jobs_url
      expect(card).to be_nil

      post settings_map_matching_run_url
      expect(dir.join('request')).not_to exist
    end
  end
end

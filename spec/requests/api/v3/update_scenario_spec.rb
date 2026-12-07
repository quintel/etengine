# frozen_string_literal: true

require 'spec_helper'

describe 'Updating a scenario with API v3' do
  before do
    NastyCache.instance.expire!
    Etsource::Base.loader('spec/fixtures/etsource')
  end

  let(:scenario) do
    FactoryBot.create(:scenario)
  end

  def update_scenario(params: {}, headers: {})
    put("/api/v3/scenarios/#{scenario.id}", params:, headers:)
    scenario.reload
  end

  context 'with a keep-compatible scenario' do
    let(:user) { create(:user) }
    let(:headers) { access_token_header(user, :write) }

    before do
      scenario.update!(keep_compatible: true)
    end

    context 'when setting keep_compatible to false' do
      let(:params) { { scenario: { keep_compatible: false } } }

      it 'sets keep_compatible to false' do
        expect {
          patch api_v3_scenario_path(scenario.id), params: params, headers: headers
        }.to change { scenario.reload.keep_compatible? }
          .from(true).to(false)
      end
    end
  end

  context 'when setting the scenario keep_compatible to true' do
    let(:params) { { scenario: { keep_compatible: true } } }
    let(:user) { create(:user) }
    let(:headers) { access_token_header(user, :write) }

    it 'sets keep_compatible to true' do
      expect { update_scenario(params:, headers:) }
        .to change(scenario, :keep_compatible?).from(false).to(true)
    end
  end

  context 'when setting the scenario to be private as a guest' do
    let(:params) { { scenario: { private: true } } }

    it 'does not change the scenario privacy' do
      expect { update_scenario(params:) }
        .not_to change(scenario, :private?).from(false)
    end
  end

  context 'when setting an owned public scenario to be private' do
    before do
      scenario.update!(creator_id: user.id, private: false)
    end

    let(:user) { create(:user) }

    it 'sets private to true' do
      expect do
        update_scenario(
          params: { scenario: { private: true } },
          headers: access_token_header(user, :write)
        )
      end.to change(scenario, :private?).from(false).to(true)
    end
  end

  context 'when setting an owned private scenario to be public' do
    before do
      scenario.update(creator_id: user.id)
      scenario.reload.update(private: true)
    end

    let(:user) { create(:user) }

    it 'sets private to false' do
      expect do
        update_scenario(
          params: { scenario: { private: false } },
          headers: access_token_header(user, :write)
        )
      end.to change(scenario, :private?).from(true).to(false)
    end
  end

  context 'when a scenario has a version tag set by another user' do
    let(:params) { { scenario: { private: true } } }
    let(:user) { create(:user) }

    before do
      scenario.update(creator_id: user.id)

      second_user = create(:user)

      scenario.scenario_version_tag = create(
        :scenario_version_tag,
        user: second_user
      )

      scenario.reload
    end

    it 'changes the version tag user to the user that last updated the scenario' do
      update_scenario(params:, headers: access_token_header(user, :delete))
      scenario.scenario_version_tag.reload

      expect(scenario.scenario_version_tag.user.id).to eq(user.id)
    end
  end

  context 'with update webhooks configured' do
    ActiveJob::Base.queue_adapter = :test
    let(:user) { create(:user) }

    context 'when user values were updated' do
      let(:params) { { scenario: { user_values: { bool: 0.0 } } } }

      it 'collections session invalidation was triggered' do
        expect { update_scenario(params:, headers: access_token_header(user, :delete)) }.to(
          have_enqueued_job(InvalidateCollectionSessionJob)
        )
      end
    end

    context 'when user values were not updated' do
      let(:params) { { scenario: { private: true } } }

      it 'collections session invalidation was triggered' do
        expect { update_scenario(params:, headers: access_token_header(user, :delete)) }.not_to(
          have_enqueued_job(InvalidateCollectionSessionJob)
        )
      end
    end
  end

  context 'with a scenario owned by another user' do
    let(:owner) { create(:user) }
    let(:viewer) { create(:user) }
    let(:private_scenario) { false }

    let(:scenario) do
      create(
        :scenario,
        creator_id: owner.id,
        private: private_scenario,
        user_values: { 'foo_demand' => 10.0 },
        balanced_values: { 'grouped_input_two' => 60.0 }
      )
    end

    let(:read_params) { { gqueries: %w[bar_demand], autobalance: true, force: true } }

    before do
      create(:scenario_version_tag, scenario:, user: owner)
      scenario.update!(updated_at: 1.day.ago)
    end

    # Everything a request may change on the scenario.
    def stored_state
      scenario.reload

      [
        scenario.user_values,
        scenario.balanced_values,
        scenario.updated_at,
        scenario.scenario_version_tag.user_id
      ]
    end

    context 'when the scenario is public' do
      it 'refuses a reset from a guest' do
        expect { update_scenario(params: { reset: true }) }.not_to(change { stored_state })
        expect(response).to have_http_status(:forbidden)
      end

      it 'refuses a reset from a viewer' do
        expect do
          update_scenario(params: { reset: true }, headers: access_token_header(viewer, :read))
        end.not_to(change { stored_state })

        expect(response).to have_http_status(:forbidden)
      end

      it 'answers queries from a guest and changes nothing' do
        expect { update_scenario(params: read_params) }.not_to(change { stored_state })

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig('gqueries', 'bar_demand')).to include('present', 'future')
      end

      it 'answers queries from a viewer and changes nothing' do
        expect do
          update_scenario(params: read_params, headers: access_token_header(viewer, :write))
        end.not_to(change { stored_state })

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig('gqueries', 'bar_demand')).to include('present', 'future')
      end

      it 'resets for the owner' do
        update_scenario(params: { reset: true }, headers: access_token_header(owner, :write))

        expect(response).to have_http_status(:ok)
        expect(scenario.user_values).to eq({})
      end
    end

    context 'when the scenario is private' do
      let(:private_scenario) { true }
      let(:access) { { Settings.version_tag => { 'read' => [scenario.id] } } }

      it 'refuses a reset from a user without a grant' do
        expect do
          update_scenario(params: { reset: true }, headers: access_token_header(viewer, :write))
        end.not_to(change { stored_state })

        expect(response).to have_http_status(:not_found)
      end

      it 'refuses a reset from a viewer' do
        expect do
          update_scenario(
            params: { reset: true },
            headers: access_token_header(viewer, :write, scenario_access: access)
          )
        end.not_to(change { stored_state })

        expect(response).to have_http_status(:not_found)
      end

      it 'answers queries from a viewer and changes nothing' do
        expect do
          update_scenario(params: read_params, headers: access_token_header(viewer, :write, scenario_access: access))
        end.not_to(change { stored_state })

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig('gqueries', 'bar_demand')).to include('present', 'future')
      end
    end
  end

  # A reset copies the preset's values, so a new preset must be a scenario the caller may read.
  # The scenario itself is unowned and public, so anyone may update it.
  context 'when setting the preset' do
    let(:preset) { create(:scenario, bound: true, private: true) }
    let(:user) { create(:user) }

    def set_preset(id, headers: {})
      update_scenario(params: { scenario: { preset_scenario_id: id } }, headers:)
    end

    it 'refuses a private preset from a guest' do
      expect { set_preset(preset.id) }.not_to(change(scenario, :preset_scenario_id))

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['errors']).to eq('scenario_id' => ['does not exist'])
    end

    it 'refuses a private preset from a user without a grant' do
      expect { set_preset(preset.id, headers: access_token_header(user, :write)) }
        .not_to(change(scenario, :preset_scenario_id))

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'sets a private preset for a user with a read grant' do
      grant = scenario_grant(read: [preset.id])
      set_preset(preset.id, headers: access_token_header(user, :write, scenario_access: grant))

      expect(response).to have_http_status(:ok)
      expect(scenario.preset_scenario_id).to eq(preset.id)
    end

    it 'sets a public preset for a guest' do
      public_preset = create(:scenario)
      set_preset(public_preset.id)

      expect(response).to have_http_status(:ok)
      expect(scenario.preset_scenario_id).to eq(public_preset.id)
    end

    # The same error as for a private preset, so the answer does not tell them apart
    it 'refuses a preset that does not exist' do
      set_preset(99_999)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['errors']).to eq('scenario_id' => ['does not exist'])
    end

    # A JSON null, as pyETM sends to remove the preset
    it 'removes the preset' do
      scenario.update!(preset_scenario_id: create(:scenario).id)
      params = { scenario: { preset_scenario_id: nil } }

      put "/api/v3/scenarios/#{scenario.id}", params:, as: :json

      expect(response).to have_http_status(:ok)
      expect(scenario.reload.preset_scenario_id).to be_nil
    end

    it 'accepts the current preset when it is sent again' do
      scenario.update!(preset_scenario_id: preset.id)
      params = { scenario: { preset_scenario_id: preset.id, keep_compatible: true } }

      update_scenario(params:)

      expect(response).to have_http_status(:ok)
      expect(scenario).to have_attributes(preset_scenario_id: preset.id, keep_compatible?: true)
    end

    # scenario_id picks the preset of a new scenario only
    it 'ignores scenario_id' do
      expect { update_scenario(params: { scenario: { scenario_id: preset.id } }) }
        .not_to(change(scenario, :preset_scenario_id))

      expect(response).to have_http_status(:ok)
    end
  end
end

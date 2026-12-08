# frozen_string_literal: true

class Inspect::BaseController < ApplicationController
  layout 'data'

  authorize_resource :class => false
  before_action :initialize_gql

  rescue_from Inspect::LazyGql::DatasetNotFoundError, with: :handle_missing_dataset

  def redirect
    redirect_to inspect_root_path(:api_scenario_id => params[:api_scenario_id])
  end

  protected

  def initialize_gql
    @api_scenario = Scenario.find_for_calculation(params[:api_scenario_id])
    # Anyone who can read the scenario through the API can read it here
    Api::GrantAbility.new(identity_token, current_user).authorize!(:read, @api_scenario)
    @gql = Inspect::LazyGql.new(@api_scenario)
  end

  # Handles scenarios with missing/unsupported datasets by redirecting to a new scenario
  def handle_missing_dataset(exception)
    Rails.logger.info(
      "Scenario #{@api_scenario&.id} uses unsupported dataset '#{@api_scenario&.area_code}': #{exception.message}"
    )

    flash[:error] = "This scenario uses an unsupported dataset (#{@api_scenario&.area_code}). Please create a new scenario."
    redirect_to inspect_path
  end
end

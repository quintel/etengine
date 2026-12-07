# frozen_string_literal: true

module Api
  module V3
    class ScenariosController < BaseController
      load_resource except: %i[show create destroy dump]
      load_and_authorize_resource class: Scenario, only: %i[index show destroy dump]

      before_action only: %i[batch] do
        # Only check that the user can read. We restrict the search in the action.
        authorize!(:read, Scenario)
      end

      before_action only: %i[create] do
        # Authorize create here because we load the resource explicity in the action
        authorize!(:update, Scenario)
      end

      before_action only: %i[interpolate_collection] do
        # Authorize create here because we load the resources explicity in the action
        authorize!(:create, Scenario)

        load_batch_scenarios
      end

      before_action only: %i[dashboard merit] do
        authorize!(:read, @scenario)
      end

      before_action only: %i[interpolate] do
        authorize!(:clone, @scenario)

        load_start_scenario
      end

      before_action only: %i[couple uncouple] do
        authorize!(:update, @scenario)
      end

      around_action :wrap_with_sentry_context, only: :update

      after_action :trigger_update_webhooks, only: :update

      # GET /api/v3/scenarios
      #
      # Lists all scenarios belonging to the current user.
      #
      def index
        unless current_user
          render(
            json: { errors: ['You must be authenticated to access this resource'] },
            status: :forbidden
          )
          return
        end

        scenarios = Scenario
          .accessible_by(current_ability)
          .merge(listed_scenarios)
          .order(created_at: :desc)
          .page((params[:page].presence || 1).to_i)
          .per((params[:limit].presence || 25).to_i.clamp(1, 100))

        render json: PaginationSerializer.new(
          collection: scenarios,
          serializer: ->(item) { ScenarioSerializer.new(self, item) },
          url_for: ->(page, limit) { api_v3_scenarios_url(page:, limit:) }
        )
      end

      # GET /api/v3/scenarios/:id
      #
      # Returns the scenario details in JSON format. If the scenario is missing
      # the action returns an empty hash and a 404 status code
      #
      def show
        render json: ScenarioSerializer.new(self, @scenario)
      end

      # GET /api/v3/scenarios/:id/merit
      #
      # Returns data needed to set up and run an external merit order. Contains
      # information about each producer in the scenario, and the load profiles.
      #
      def merit
        render json: MeritConfigSerializer.new(
          @scenario.gql.future_graph, include_curves: include_curves_in_merit?
        )
      end

      # GET /api/v3/scenarios/:id1,:id2,:id3,...,:id20/batch
      #
      # Returns the scenarios' details in JSON format. If any of the scenarios
      # is missing, they're not returned.
      #
      def batch
        ids = params[:id].split(',')

        scenarios = Scenario.accessible_by(current_ability)
          .where(id: ids).includes(:scaler)

        @serializers = scenarios.map do |scenario|
          ScenarioSerializer.new(self, scenario)
        end

        render json: @serializers
      end

      def dashboard
        serializer = nil

        Scenario.transaction do
          serializer = ScenarioDashboardSerializer.new(self, @scenario, filtered_params)
        end

        if serializer.errors.any?
          render json: { errors: serializer.errors }, status: :unprocessable_content
        else
          render json: serializer
        end
      end

      # POST /api/v3/scenarios
      #
      # Creates a new scenario. This action is used when a user on the ETM
      # saves a scenario, too: in that case a copy of the scenario is saved.
      #
      def create
        # Weird ActiveResource bug: the user values attribute is nested inside
        # another user_values hash. Used when generating a scenario with the
        # average values of other scenarios.
        inputs = begin
          params[:scenario][:user_values]['user_values']
        rescue StandardError
          nil
        end
        params[:scenario][:user_values] = inputs if inputs

        attrs = Scenario.default_attributes.merge(scenario_params || {})
        parent = nil

        if attrs.key?(:scenario_id) || attrs.key?(:preset_scenario_id)
          parent = Scenario.find_by(id: attrs[:scenario_id] || attrs[:preset_scenario_id])

          unless parent && can?(:read, parent)
            render(
              json: { errors: { scenario_id: ['does not exist'] } },
              status: :unprocessable_content
            )
            return
          end

          # If user_values is assigned after the preset ID, we would wipe out
          # the preset user values.
          attrs.delete(:user_values)

          # Inherit the visibility if no explicit visibility is set.
          if attrs[:private].nil?
            attrs[:private] = parent.clone_should_be_private?(current_user, current_ability)
          end
        elsif current_user && attrs[:private].nil?
          attrs[:private] = current_user.private_scenarios?
        end

        if attrs.key?(:user_values)
          attrs[:user_values] = attrs[:user_values].transform_values(&:to_f)
        end

        # 1: Build the scenario with basic attributes ------------------------------------------------------------------
        @scenario = Scenario.new

        if scaler_attributes && !attrs[:descale]
          scaler = @scenario.build_scaler(scaler_attributes)

          if parent&.scaler
            scaler.base_value = parent.scaler.base_value
          elsif parent
            scaler.set_base_with(parent)
          end
        end

        # The scaler needs to be in place before assigning attributes when the
        # scenario inherits from a preset.
        @scenario.descale    = attrs[:descale]
        @scenario.attributes = attrs.except(:user_values)

        @scenario.creator_id = current_user.id if current_user.present?

        # 2: Save and apply user values with full validation -----------------------------------------------------------
        Scenario.transaction do
          @scenario.save!

          updater_scenario_params = attrs.slice(:user_values).compact_blank

          if updater_scenario_params.any?
            result = ::ScenarioUpdater.new(
              @scenario,
              { scenario: updater_scenario_params },
              current_user
            ).call

            if result.failure?
              render json: { errors: { base: result.failure } }, status: :unprocessable_content
              raise ActiveRecord::Rollback
            end
          end
        end

        render json: ScenarioSerializer.new(self, @scenario) if @scenario.persisted?
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: @scenario.errors.to_hash }, status: :unprocessable_content
      end

      # POST /api/v3/scenarios/:id/interpolate
      def interpolate
        result = Scenario::YearInterpolator.call(
          scenario: @scenario,
          year: interpolate_params.require(:end_year).to_i,
          start_scenario: @start_scenario,
          user: current_user,
          ability: current_ability,
          private: ActiveModel::Type::Boolean.new.cast(interpolate_params[:private])
        )

        result.either(
          lambda { |scenario|
            Scenario.transaction { scenario.save! }
            render json: ScenarioSerializer.new(self, scenario)
          },
          lambda { |errors|
            render json: { errors: errors.values.flatten }, status: :unprocessable_content
          }
        )
      rescue ActionController::ParameterMissing
        render json: { errors: ['Interpolated scenario must have an end year'] },
          status: :bad_request
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      # POST /api/v3/scenarios/interpolate
      #
      # Creates interpolated scenarios for each target end year between the given scenarios.
      # For example: Given a list of scenario_ids for scenarios with end_years [2030, 2040, 2050]
      # and given the target end_years [2025, 2035, 2045], this endpoint creates:
      #
      # - A 2025 scenario interpolated between the 2030 scenario's start_year and end_year
      # - A 2035 scenario interpolated between the 2030 and 2040 scenarios
      # - A 2045 scenario interpolated between the 2040 and 2050 scenarios
      #
      def interpolate_collection
        result = Scenario::BatchYearInterpolator.call(
          scenarios: @scenarios,
          end_years: params.require(:end_years).map(&:to_i),
          user: current_user,
          ability: current_ability
        )

        result.either(
          lambda { |scenarios|
            Scenario.transaction { scenarios.each(&:save!) }
            render json: scenarios.map { |s| ScenarioSerializer.new(self, s) }
          },
          lambda { |errors|
            render json: { errors: }, status: :unprocessable_content
          }
        )
      rescue ActionController::ParameterMissing => e
        render json: { errors: [e.message] }, status: :bad_request
      end

      # PUT-PATCH /api/v3/scenarios/:id
      #
      # This is the main scenario interaction method
      #
      # Parameters:
      #
      # - gqueries: array of gquery keys
      # - scenario: scenario attributes
      # - reset: boolean (default: false)
      #
      # A request with neither scenario attributes nor reset only runs the
      # gqueries: it needs read access and leaves the scenario untouched. Any
      # other request needs update access. A new preset_scenario_id also needs
      # read access to that scenario.
      #
      # Example request parameters:
      #
      # {
      #   scenario: {
      #     user_values: {
      #       123: 1.34
      #     }
      #   },
      #   gqueries: ['gquery_a', 'gquery_b']
      # }
      #
      # Response:
      # {
      #   scenario: { ... },
      #   gqueries: {
      #     gquery_key: {
      #       unit: 'foo',
      #       present: 123,
      #       future: 456
      #     },
      #     gquery_other: {
      #       errors: [ 'bad gquery!' ]
      #     }
      #   }
      # }
      #
      def update
        final_params = filtered_params.to_h
        query_only = final_params[:scenario].blank? && !final_params.key?(:reset)

        if query_only
          authorize!(:read, @scenario)
        else
          authorize!(:update, @scenario)

          if unreadable_preset?(final_params[:scenario])
            render(
              json: { errors: { scenario_id: ['does not exist'] } },
              status: :unprocessable_content
            )
            return
          end
        end

        result = nil
        serializer = nil

        Scenario.transaction do
          result =
            if query_only
              query_only_result
            else
              ::ScenarioUpdater.new(@scenario, final_params, current_user).call
            end

          if result.failure?
            serializer = ScenarioUpdateSerializer.new(self, result, @scenario, final_params)
            raise ActiveRecord::Rollback
          end

          serializer = ScenarioUpdateSerializer.new(self, result, @scenario, final_params)

          raise ActiveRecord::Rollback if serializer.errors.any?
        end

        if serializer.errors.any?
          render json: { errors: serializer.errors }, status: :unprocessable_content
        else
          render json: serializer
        end
      end

      # DELETE /api/v3/scenarios/:id
      #
      # Deletes a scenario.
      def destroy
        @scenario.destroy

        head :ok
      end

      # PUT /api/v3/scenarios/bind
      #
      # Sets or clears the bound flag on several scenarios at once. Only MyETM may call it.
      # Clearing it also clears keep_compatible, so cleanup can delete the released scenarios
      # Responds with the IDs that match no scenario. A user binds only unbound scenarios they may
      # update; otherwise nothing is bound and the response lists the refused IDs.
      def bind
        authorize!(:bind, Scenario)

        bound = bound_param
        ids = Array(params.require(:ids)).map(&:to_i)
        scenarios = Scenario.where(id: ids)

        refused = bound ? refused_binds(ids, scenarios) : []
        return render(json: { refused: }, status: :unprocessable_content) if refused.any?

        scenarios.update_all(bound ? { bound: } : { bound:, keep_compatible: false })
        render json: { missing: ids - scenarios.pluck(:id) }
      end

      # GET /api/v3/scenarios/merge
      #
      # Merges two or more scenarios.
      #
      def merge
        authorize!(:create, Scenario)

        merge_params = params.permit(scenarios: %i[scenario_id weight])

        merge_params[:scenarios].each do |scenario|
          authorize!(:read, Scenario.find(scenario[:scenario_id]))
        end

        if (merger = ScenarioMerger.from_params(merge_params)).valid?
          scenario = merger.merged_scenario
          scenario.creator_id = current_user&.id
          scenario.save

          # redirect_to api_v3_scenario_url(scenario)
          render json: ScenarioSerializer.new(self, scenario)
        else
          render json: { errors: merger.errors }, status: :unprocessable_content
        end
      rescue ScenarioMerger::Error => e
        render json: { errors: { base: [e.message] } }, status: :bad_request
      end

      # POST /api/v3/scenarios/:id/couple
      #
      # Uncouples the specified groups in the scenario. When the force parameter is passed,
      # removes all coupled inputs from any coupling from the scenario
      #
      def uncouple
        if coupling_parameters[:force]
          force_uncouple
        else
          coupling_parameters[:groups]&.each do |coupling|
            @scenario.deactivate_coupling(coupling.to_s)
          end
          if @scenario.save
            render json: ScenarioSerializer.new(self, @scenario)
          else
            render json: { errors: @scenario.errors.messages }, status: :unprocessable_content
          end
        end
      end

      # POST /api/v3/scenarios/:id/couple
      #
      # Couples the specified groups in the scenario.
      #
      def couple
        coupling_parameters[:groups].each { |coupling| @scenario.activate_coupling(coupling.to_s) }
        if @scenario.save
          render json: ScenarioSerializer.new(self, @scenario)
        else
          render json: { errors: @scenario.errors.messages }, status: :unprocessable_content
        end
      end

      # GET /api/v3/scenarios/:id/dump
      def dump
        render json: ScenarioPacker::Dump.new(@scenario)
      end

      # POST /api/v3/scenarios/:id/load_dump
      def load_dump
        unless current_user&.admin?
          render(
            json: { errors: ['You must be authenticated to load dumps'] },
            status: :forbidden
          )
          return
        end

        render json: ScenarioSerializer.new(
          self,
          ScenarioPacker::Load.new(params.permit!.to_h, user_id: current_user.id).call.value!
        )
      end

      # POST /api/v3/scenarios/export
      def export
        # Tell the client we're sending line-delimited JSON
        response.headers['Content-Type'] = 'application/x-ndjson'
        response.headers['Cache-Control'] = 'no-cache'

        result = ScenarioPacker::StreamNdjson.new(params, current_ability).call

        result.either(
          lambda { |ndjson|
            # Stream NDJSON
            self.response_body = Enumerator.new do |yielder|
              ndjson.each do |line|
                yielder << "#{line.to_json}\n"
              end
            end
          },
          lambda { |error|
            render json: { errors: [error] }, status: :unprocessable_content
          }
        )
      end

      private

      def bound_param
        bound = params.expect(:bound)
        return bound if bound.in?([true, false])

        raise ActionController::BadRequest, 'bound must be true or false'
      end

      # The IDs of these scenarios the caller may not bind
      def refused_binds(ids, scenarios)
        return [] if current_user&.admin?

        unbound = scenarios.where(bound: false).select(:id, :bound, :private, :creator_id)
        ids - updatable_ids(unbound)
      end

      def updatable_ids(scenarios)
        scenarios.select { |scenario| can?(:update, scenario) }.map(&:id)
      end

      # Internal: All the request parameters, filtered.
      #
      # Returns a ActionController::Parameters
      def filtered_params
        params.permit(
          :autobalance, :force, :reset, gqueries: []
        ).merge(scenario: scenario_params)
      end

      # Internal: The result a query-only update runs its gqueries against. An
      # invalid scenario fails with the same errors as an update does.
      #
      # Returns a Dry::Monads::Result.
      def query_only_result
        if @scenario.valid?
          Dry::Monads::Result::Success.new(@scenario)
        else
          Dry::Monads::Result::Failure.new(
            @scenario.errors.full_messages.map { |msg| "Scenario: #{msg}" }
          )
        end
      end

      # Internal: Whether the update gives the scenario a preset the caller may not
      # read. A reset copies the preset's values, so as in create, such a preset
      # gets the same error as one that does not exist. Removing the preset, or
      # sending the current one, needs no check.
      def unreadable_preset?(attrs)
        preset_id = attrs[:preset_scenario_id]
        return false if preset_id.blank? || preset_id.to_s == @scenario.preset_scenario_id.to_s

        preset = Scenario.find_by(id: preset_id)
        !(preset && can?(:read, preset))
      end

      # Internal: Cleaned up attributes for creating and updating scenarios.
      #
      # Returns a ActionController::Parameters.
      def scenario_params
        attrs = params.permit(scenario: [
          :area_code,
          :descale,
          :end_year,
          :keep_compatible,
          :preset_scenario_id,
          :private,
          :scenario_id,
          :source,
          { user_values: {} },
          { metadata: {} },
        ])

        attrs = attrs[:scenario] || {}

        if (user_vals = filtered_user_values(attrs[:scenario])).present?
          attrs[:user_values] = user_vals
        end

        attrs[:metadata] = filtered_metadata(attrs[:scenario]) if attrs[:scenario]&.key?(:metadata)

        attrs[:descale] = true if attrs[:descale] == 'true'

        attrs
      end

      # The scenarios the user lists as their own: by role, or by creator
      def listed_scenarios
        Scenario.where(creator_id: current_user.id)
      end

      # Internal: All the user values for a scenario, filtered.
      #
      # Returns a ActionController::Parameters
      def filtered_user_values(scenario)
        return {} unless scenario&.key?(:user_values)

        scenario[:user_values]
          .permit!
          .to_h
          .with_indifferent_access
      end

      # Internal: All metadata for the scenario, filtered.
      #
      # Returns a ActionController::Parameters.
      def filtered_metadata(scenario)
        return {} unless scenario&.key?(:metadata)

        scenario[:metadata]
          .permit!
          .to_h
      end

      # Internal: Attributes for creating a scaled scenario.
      #
      # Returns a hash.
      def scaler_attributes
        return unless params[:scenario] && params[:scenario][:scale]

        params[:scenario].require(:scale).permit(
          :area_attribute, :value,
          :has_agriculture, :has_energy, :has_industry
        )
      end

      # Internal: Parameters for coupling and uncoupling
      #
      # Returns a ActionController::Parameters.
      def coupling_parameters
        params.permit(:force, groups: [])
      end

      # Internal: Parameters for the merit config
      #
      # Returns a ActionController::Parameters.
      def merit_parameters
        params.permit(:include_curves)
      end

      # Internal: Checks if curves should be included in the merit config
      #
      # Returns a Bool
      def include_curves_in_merit?
        merit_parameters[:include_curves] != 'false'
      end

      def interpolate_params
        params.permit(:end_year, :start_scenario_id, :private)
      end

      # Internal: Load batch resources, render not found when not found or
      # inaccessible
      def load_batch_scenarios
        scenario_ids = params.require(:scenario_ids)
        @scenarios = Scenario.accessible_by(current_ability, :clone).where(id: scenario_ids)

        return unless @scenarios.length != scenario_ids.length

        render json: { errors: [
          "scenarios not found: #{scenario_ids - @scenarios.map(&:id)}"
        ] }, status: :not_found
      end

      # Internal: load start scenario needed for interpolation
      def load_start_scenario
        if (start_scenario_id = interpolate_params[:start_scenario_id])
          @start_scenario = Scenario.find(start_scenario_id)

          authorize!(:read, @start_scenario)
        else
          @start_scenario = nil
        end
      end

      def force_uncouple
        result = nil
        serializer = nil

        Scenario.transaction do
          result = ::ScenarioUpdater.new(
            @scenario,
            { uncouple: coupling_parameters[:force], scenario: {} },
            current_user
          ).call

          if result.failure?
            serializer = ScenarioUpdateSerializer.new(self, result, @scenario, {})
            raise ActiveRecord::Rollback
          end

          serializer = ScenarioUpdateSerializer.new(self, result, @scenario, {})

          raise ActiveRecord::Rollback if serializer.errors.any?
        end

        if serializer.errors.any?
          render json: { errors: serializer.errors }, status: :unprocessable_content
        else
          render json: serializer
        end
      end

      # Internal: Wraps an action with information about a scenario, so that if
      # an exception occurs, we can provide Sentry with information about the
      # scenario which caused the error.
      #
      # Returns the result of the block.
      def wrap_with_sentry_context(&)
        ScenarioSentryContext.with_context(@scenario, &)
      end

      # Internal: triggers a webhooks to invalidate cached session data in
      # the Collections interface, if any user values were updated
      def trigger_update_webhooks
        return if filtered_params[:scenario].blank?

        # Only trigger if user values were changed: @scenario.changed? is not working here
        if filtered_params[:scenario][:user_values].present?
          InvalidateCollectionSessionJob.perform_later(@scenario)
        end
      end
    end
  end
end

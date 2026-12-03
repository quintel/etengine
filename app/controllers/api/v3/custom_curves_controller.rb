# frozen_string_literal: true

module Api
  module V3
    # Provides the ability to upload or remove a custom curve from a scenario.
    #
    # This controller uses the UserCurve model, which stores curves in the database using
    # MessagePack-encoded Merit::Curve objects.
    class CustomCurvesController < BaseController
      include ActionController::MimeResponds
      include UsesScenario

      before_action :ensure_valid_curve_name, except: :index
      before_action :ensure_upload_is_file, only: :update
      before_action :ensure_reasonable_file_size, only: :update
      before_action :ensure_valid_metadata, only: :update
      before_action :ensure_curve_set, only: %i[show destroy]

      # Sends information about all custom curves attached to the scenario.
      #
      # GET /api/v3/scenarios/:scenario_id/custom_curves
      def index
        result = CurveHandler::Serializers::CurvesSerializer.new(scenario, params).call
        render json: result.series
      end

      # Sends the curve metadata or raw CSV data for a curve stored in the scenario.
      #
      # GET /api/v3/scenarios/:scenario_id/custom_curves/:name
      def show
        result = CurveHandler::Serializers::CurveSerializer.new(scenario, params).call

        if request.format.csv?
          send_data result.csv_data,
                    type: 'text/csv',
                    filename: result.filename
        else
          render json: result.json
        end
      end

      # Creates or updates a custom curve for a scenario.
      #
      # PUT /api/v3/scenarios/:scenario_id/custom_curves/:name
      def update
        serializer = CurveHandler::Serializers::BaseSerializer.new(scenario, params, metadata_parameters)
        cfg        = serializer.send(:find_config!)
        upload     = params.require(:file)
        handler    = CurveHandler::Services::AttachService.new(cfg, upload, scenario, metadata_parameters)

        return render(
          json: { errors: handler.errors, error_keys: handler.error_keys },
          status: :unprocessable_content
        ) unless handler.valid?

        uc            = handler.call
        scaled_series = serializer.send(:process, uc.curve.to_a, uc, cfg)
        json          = cfg.serializer.new(uc).as_json.merge(series: scaled_series)

        render json: json
      end

      # Removes an existing custom curve from a scenario.
      #
      # DELETE /api/v3/scenarios/:scenario_id/custom_curves/:id
      def destroy
        cfg = CurveHandler::Config.find(params[:id].to_s.chomp('_curve'))
        if (uc = scenario.attached_curve(cfg.db_key))
          CurveHandler::Services::DetachService.call(uc)
        end
        CurveHandler::Result.new
      end

      private

      # Extracts metadata from the params, if present.
      def metadata_parameters
        return {} unless params[:metadata]

        params.require(:metadata).permit(
          :source_scenario_id,
          :source_scenario_title,
          :source_saved_scenario_id,
          :source_dataset_key,
          :source_end_year
        )
      end

      # Asserts that the named curve exists in the configuration.
      def ensure_valid_curve_name
        return if CurveHandler::Config.key?(params[:id])

        render(
          json: { errors: ["No such custom curve: #{params[:id].inspect}"] },
          status: :unprocessable_content
        )
      end

      # Asserts that the metadata of a curve imported from another scenario holds whole numbers and
      # a known dataset. Checked on upload only: copying a scenario saves its curves again, and
      # must not fail on metadata that is already stored.
      def ensure_valid_metadata
        metadata = metadata_parameters
        numbers = %i[source_scenario_id source_saved_scenario_id source_end_year]

        errors = numbers.filter_map do |key|
          next if metadata[key].blank? || metadata[key].to_s.match?(/\A\d+\z/)

          "#{key.to_s.humanize} must be a whole number"
        end

        if metadata[:source_dataset_key].present? &&
            Etsource::Dataset.region_codes.exclude?(metadata[:source_dataset_key])
          errors << 'Source dataset key is unknown or not supported'
        end

        return if errors.empty?

        render json: { errors: }, status: :unprocessable_content
      end

      # Asserts that the requested curve exists and is loadable.
      def ensure_curve_set
        key    = params[:id].to_s.chomp('_curve')
        config = CurveHandler::Config.find(key)
        render_not_found unless scenario.attached_curve(config.db_key)&.loadable_curve?
      end

      # Asserts that the user uploaded a file, and not a string or other object.
      def ensure_upload_is_file
        return if params.require(:file).respond_to?(:tempfile)

        render(
          json: {
            errors: ['"file" was not a valid multipart/form-data file'],
            error_keys: [:not_multipart_form_data]
          },
          status: :unprocessable_content
        )
      end

      # Asserts that the uploaded file is not too large; there's no reason for 8760 numeric values
      # to exceed one megabyte. Short-circuiting prevents processing large files.
      def ensure_reasonable_file_size
        return unless params.require(:file).size > 1.megabyte

        render(
          json: {
            errors: ['Curve should not be larger than 1MB'],
            error_keys: [:file_too_large]
          },
          status: :unprocessable_content
        )
      end
    end
  end
end

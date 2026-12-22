class Input
  # Stores and retrieves input min, max, and start values.
  class Cache
    # Public: Retrieves the hash containing all of the input attributes.
    #
    # If no values for the area and year are already cached, the entire input
    # collection values will be calculated and cached.
    #
    # scenario - A scenario with an area code and end year.
    # input    - The input whose values are to be retrieved.
    #
    # Returns a hash of the input min, max, etc.
    def read(scenario, input)
      cache_key = input_cache_key(scenario, input)

      Rails.cache.read(cache_key) || warm_values_for(scenario)[cache_key]
    end

    # Public: Retrieves cached data for multiple inputs at once.
    #
    # Returns a hash of { input_key => cached_data }
    def read_many(scenario, inputs)
      # Build cache keys for all inputs
      cache_keys = inputs.map { |input| input_cache_key(scenario, input) }
      key_to_input = inputs.each_with_object({}) do |input, hash|
        key = input.kind_of?(Input) ? input.key : input.to_s
        hash[input_cache_key(scenario, input)] = key
      end

      # Batch read from cache
      cached_values = Rails.cache.read_multi(*cache_keys)

      # Missing inputs
      missing_keys = cache_keys - cached_values.keys

      if missing_keys.any?
        missing_input_keys = missing_keys.map { |cache_key| key_to_input[cache_key] }
        cached_values.merge!(warm_specific_inputs(scenario, missing_input_keys))
      end

      # Convert cache keys back to input keys
      cached_values.transform_keys { |cache_key| key_to_input[cache_key] }
    end

    private

    # Internal: Pre-calculates values for each input.
    #
    # scenario - A scenario with an area code and end year. All other attributes
    #            are ignored.
    #
    # Returns a hash of { cache_key => values }.
    def warm_values_for(scenario)
      write_values(scenario, Input.all)
    end

    # Internal: Pre-calculates values for specific inputs only.
    #
    # Avoids calculating all 1000+ inputs when only validating a few.
    #
    # Returns a hash of { cache_key => values }.
    def warm_specific_inputs(scenario, input_keys)
      write_values(scenario, input_keys.filter_map { |key| Input.get(key) })
    end

    # Internal: Calculates the values of the inputs and caches them in one
    # write. Values calculated before an error are still cached.
    #
    # The values are returned rather than read back, so a failed cache write
    # does not fail the request.
    #
    # scenario - A scenario with an area code and end year.
    # inputs   - The inputs whose values are to be calculated.
    #
    # Returns a hash of { cache_key => values }.
    def write_values(scenario, inputs)
      values = {}
      return values if inputs.empty?

      attributes = scenario.attributes.slice('area_code', 'end_year')
      gql        = Scenario.new(attributes).gql

      inputs.each do |input|
        values[input_cache_key(scenario, input)] = values_for(input, gql)
      end

      values
    ensure
      Rails.cache.write_multi(values) if values.present?
    end

    # Internal: The values which will be cached for an input.
    #
    # input - The input whose values are to be cached.
    # gql - GQL instance for calculating values.
    #
    # Returns a hash of the input values.
    def values_for(input, gql)
      values = {
        min:      input.min_value_for(gql),
        max:      input.max_value_for(gql),
        default:  input.start_value_for(gql),
        label:    input.label_value_for(gql),
        disabled: input.disabled_in_current_area?(gql),
        step:     input.step_value
      }

      # TODO: Remove once adding a proper "permited_values" attribute.
      values[:min] = values[:min].map(&:to_s) if input.unit == 'enum'

      values = Scaler.call(input, scaler_for(gql), values)

      required_numerics = input.required_numeric_attributes
      missing_numerics = values.filter_map.with_index do |(_, value), index|
        value.is_a?(Numeric) ? nil : required_numerics[index]
      end

      if missing_numerics.any?
        { disabled: true, error: "Non-numeric GQL value: #{missing_numerics.join(', ')}" }
      else
        values
      end
    end

    # Internal: The scaler for the given GQL, or nil if the scenario is not
    # scaled.
    def scaler_for(gql)
      if gql.scenario && Area.derived?(gql.scenario.area_code)
        ScenarioScaling.from_atlas_scaling(gql.scenario.area[:scaling])
      end
    end

    # Internal: Given a scenario, returns the key used to store cached minimum,
    # maximum, and start values.
    #
    # scenario - The scenario containing an area code and end year.
    # input    - The input whose key you want.
    #
    def input_cache_key(scenario, input)
      area = scenario.area_code || :unknown
      year = scenario.end_year  || :unknown
      key  = input.kind_of?(Input) ? input.key : input

      "#{ area }.#{ year }.inputs.#{ key }.values"
    end
  end # Cache
end

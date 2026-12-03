# frozen_string_literal: true

# Receives a scenario and creates a new scenario with a new end year. Input
# values will be adjusted to linearly interpolate new values based on the year.
class Scenario::YearInterpolator
  include Dry::Monads[:result]
  include Dry::Monads::Do.for(:call)

  # Validates input for year interpolation
  class Contract < Dry::Validation::Contract
    option :scenario
    option :start_scenario, optional: true

    params do
      required(:year).filled(:integer)
    end

    rule do
      base.failure('cannot interpolate scaled scenarios') if scenario.scaler
    end

    rule(:year) do
      if value >= scenario.end_year
        key.failure('must be prior to the original scenario end year')
      end
      if value <= scenario.start_year
        key.failure('must be posterior to the dataset analysis year')
      end
      if start_scenario && value <= start_scenario.end_year
        key.failure('must be posterior to the start scenario end year')
      end
    end

    rule do
      next unless start_scenario

      if start_scenario == scenario
        base.failure('start scenario must not be the same as the original scenario')
      end
      if start_scenario.end_year >= scenario.end_year
        base.failure('start scenario end year must be prior to original scenario end year')
      end
      if start_scenario.start_year != scenario.start_year
        base.failure('start scenario start year must match original scenario start year')
      end
      if start_scenario.area_code != scenario.area_code
        base.failure('start scenario area code must match original scenario area code')
      end
    end
  end

  def self.call(scenario:, year:, start_scenario: nil, user: nil, ability: nil, private: nil)
    new(scenario:, year:, start_scenario:, user:, ability:, private:).call
  end

  # private - Whether the new scenario is private. When nil, it follows the scenario's privacy.
  def initialize(scenario:, year:, start_scenario: nil, user: nil, ability: nil, private: nil)
    @scenario = scenario
    @year = year
    @start_scenario = start_scenario
    @user = user
    @ability = ability
    @private = private
  end

  def call
    yield validate
    interpolate_scenario
  end

  private

  def validate
    result = Contract.new(
      scenario: @scenario,
      start_scenario: @start_scenario
    ).call(year: @year)

    result.success? ? Success(nil) : Failure(result.errors.to_h)
  end

  def interpolate_scenario
    clone = Scenario.new
    clone.copy_scenario_state(@scenario)

    clone.end_year = @year
    clone.source   = @scenario.source

    clone.reload unless clone.new_record?

    clone.creator_id = @user&.id
    clone.private = @private.nil? ? @scenario.clone_should_be_private?(@user, @ability) : @private
    clone.user_values = interpolate_input_collection(:user_values)
    clone.balanced_values = interpolate_input_collection(:balanced_values)

    Success(clone)
  end

  # Internal: Receives a collection of inputs and interpolates the values to
  # fit the end year of the new scenario.
  #
  # For example, if the start year is 2020 and the source scenario is 2050, and
  # an input starts and 0 and the source value is 100, and the new scenario is
  # based in 2030, the input value will be 50.
  #
  # Returns the interpolated inputs.
  def interpolate_input_collection(collection_attribute)
    start_collection = @start_scenario&.public_send(collection_attribute)
    collection = @scenario.public_send(collection_attribute)
    start_year = @start_scenario&.end_year || @scenario.start_year
    total_years = @scenario.end_year - start_year
    elapsed_years = @year - start_year

    collection.each_with_object(collection.class.new) do |(key, value), interp|
      if (input = Input.get(key))
        start = start_collection&.[](key) || input.start_value_for(@scenario)
        interp[key] = interpolate_input(input, start, value, total_years, elapsed_years)
      end
    end
  end

  # Internal: Calculates the interpolated value of an input based on its current
  # value in the original scenario.
  #
  # Returns a Numeric or String value for the new user values.
  def interpolate_input(input, start, value, total_years, elapsed_years)
    return value if input.enum? || input.unit == 'bool'

    change_per_year = (value - start) / total_years

    start + (change_per_year * elapsed_years)
  end
end

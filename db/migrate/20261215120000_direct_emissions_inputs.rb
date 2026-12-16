require 'etengine/scenario_migration'

# Converts the old percentage emissions inputs into the new kT inputs:
#
#   new_input = old_input / 100 * start_value_of_new_input
#
# The old inputs are removed from every scenario, converted or not.
class DirectEmissionsInputs < ActiveRecord::Migration[7.1]
  include ETEngine::ScenarioMigration

  # Old input => new inputs. Each new input applies the old percentage to its own start value.
  CONVERSIONS = {
    'change_in_energetic_emissions_other_ghg_agriculture' => %w[
      emissions_agriculture_non_specified_energetic_other_ghg
    ],
    'change_in_energetic_emissions_other_ghg_buildings' => %w[
      emissions_buildings_non_specified_energetic_other_ghg
      emissions_other_non_specified_energetic_other_ghg
    ],
    'change_in_energetic_emissions_other_ghg_energy' => %w[
      emissions_energy_electricity_and_heat_production_energetic_other_ghg
      emissions_energy_fuels_production_energetic_other_ghg
      emissions_energy_fugitive_emissions_non_energetic_co2
      emissions_energy_fugitive_emissions_non_energetic_other_ghg
      emissions_industry_refineries_energetic_other_ghg
      emissions_industry_refineries_non_energetic_other_ghg
    ],
    'change_in_energetic_emissions_other_ghg_households' => %w[
      emissions_households_non_specified_energetic_other_ghg
    ],
    'change_in_energetic_emissions_other_ghg_industry' => %w[
      emissions_industry_non_specified_energetic_other_ghg
    ],
    'change_in_energetic_emissions_other_ghg_transport' => %w[
      emissions_transport_non_specified_energetic_other_ghg
      emissions_other_other_transportation_energetic_other_ghg
    ],
    'change_in_indirect_emissions_co2' => %w[
      emissions_other_indirect_emissions_non_energetic_co2
    ],
    'change_in_non_energetic_emissions_co2_chemical_industry' => %w[
      emissions_industry_chemicals_non_energetic_co2
    ],
    'change_in_non_energetic_emissions_co2_other_industry' => %w[
      emissions_industry_aluminium_non_energetic_co2
      emissions_industry_food_non_energetic_co2
      emissions_industry_other_metals_non_energetic_co2
      emissions_industry_other_non_energetic_co2
      emissions_industry_paper_non_energetic_co2
      emissions_industry_steel_non_energetic_co2
    ],
    'change_in_non_energetic_emissions_co2_waste_management' => %w[
      emissions_waste_non_specified_non_energetic_co2
    ],
    'change_in_non_energetic_emissions_other_ghg_chemical_industry' => %w[
      emissions_energy_hydrogen_production_non_energetic_other_ghg
      emissions_energy_methanol_production_non_energetic_other_ghg
      emissions_industry_chemicals_non_energetic_other_ghg
      emissions_industry_fertilizers_non_energetic_other_ghg
    ],
    'change_in_non_energetic_emissions_other_ghg_other_industry' => %w[
      emissions_industry_aluminium_non_energetic_other_ghg
      emissions_industry_food_non_energetic_other_ghg
      emissions_industry_other_metals_non_energetic_other_ghg
      emissions_industry_other_non_energetic_other_ghg
      emissions_industry_paper_non_energetic_other_ghg
      emissions_industry_steel_non_energetic_other_ghg
    ],
    'change_in_non_energetic_emissions_other_ghg_waste_management' => %w[
      emissions_waste_non_specified_non_energetic_other_ghg
    ]
  }.freeze

  # New agriculture input => old inputs, each with the area attribute that weights its percentage.
  COMBINED_CONVERSIONS = {
    'emissions_agriculture_non_specified_non_energetic_co2' => {
      'change_in_non_energetic_emissions_co2_agriculture_manure' =>
        'non_energetic_emissions_co2_agriculture_manure',
      'change_in_non_energetic_emissions_co2_agriculture_soil_cultivation' =>
        'non_energetic_emissions_co2_agriculture_soil_cultivation'
    },
    'emissions_agriculture_non_specified_non_energetic_other_ghg' => {
      'change_in_non_energetic_emissions_other_ghg_agriculture_fermentation' =>
        'non_energetic_emissions_other_ghg_agriculture_fermentation',
      'change_in_non_energetic_emissions_other_ghg_agriculture_manure' =>
        'non_energetic_emissions_other_ghg_agriculture_manure',
      'change_in_non_energetic_emissions_other_ghg_agriculture_other' =>
        'non_energetic_emissions_other_ghg_agriculture_other',
      'change_in_non_energetic_emissions_other_ghg_agriculture_soil_cultivation' =>
        'non_energetic_emissions_other_ghg_agriculture_soil_cultivation'
    }
  }.freeze

  OLD_KEYS = (CONVERSIONS.keys + COMBINED_CONVERSIONS.values.flat_map(&:keys)).freeze
  NEW_KEYS = (CONVERSIONS.values.flatten + COMBINED_CONVERSIONS.keys).freeze

  # New inputs without an old counterpart. For now they also block the conversion.
  UNMAPPED_NEW_KEYS = %w[
    emissions_bunkers_international_aviation_energetic_other_ghg
    emissions_bunkers_international_navigation_energetic_other_ghg
    emissions_energy_ccus_non_energetic_co2
    emissions_lulucf_non_energetic_co2
    emissions_lulucf_non_energetic_other_ghg
  ].freeze

  ALL_NEW_KEYS = (NEW_KEYS + UNMAPPED_NEW_KEYS).freeze

  # The value of an old input that is not set.
  DEFAULT_PERCENTAGE = 100.0

  # Max of a new input: the larger of the total direct emissions / 5 (in kT, rounded up to tens)
  # and 1.5 × its start value.
  TOTAL_EMISSIONS_KEY = 'direct_emissions_total_ghg_incl_indirect_emissions_lulucf_bunkers'.freeze
  TOTAL_EMISSIONS_DIVISOR = 5.0
  FACTOR_OF_START_VALUE = 1.5
  KT_PER_MT = 1000.0

  def up
    # One line per dataset:
    # - dataset_values.jsonl: start values of the new inputs (kT) and agriculture weights (Mt),
    #   from ETSource's `rake dataset_dump` with dataset_values.yml.
    # - total_emissions.jsonl: total direct emissions (MT), calculated once by ETEngine on
    #   ETSource 2c262485e3.
    folder = Rails.root.join("db/migrate/#{File.basename(__FILE__, '.rb')}")
    @dataset_values = read_jsonl(folder.join('dataset_values.jsonl'))
    @total_emissions = read_jsonl(folder.join('total_emissions.jsonl'))

    migrate_scenarios do |scenario|
      next unless OLD_KEYS.any? { |key| scenario.user_values.key?(key) }

      convert(scenario) if convertible?(scenario)

      OLD_KEYS.each { |key| scenario.user_values.delete(key) }
    end

    print_report('Not converted, already holding new emissions inputs:', holding_new_areas)
    print_report('Not converted, of areas ETSource no longer holds:', retired_areas)
    print_report('Not converted, of areas with no dumped emissions:', undumped_areas)
    print_report('Not converted, scaled without a finite multiplier:', unscalable_areas)
    print_report('Scenarios with an input capped at its maximum:', capped_areas)
  end

  private

  # Scenarios per area, for the report.
  def holding_new_areas = @holding_new_areas ||= Hash.new(0)
  def retired_areas = @retired_areas ||= Hash.new(0)
  def undumped_areas = @undumped_areas ||= Hash.new(0)
  def unscalable_areas = @unscalable_areas ||= Hash.new(0)
  def capped_areas = @capped_areas ||= Hash.new(0)

  # Not convertible when the scenario holds any new input (left as the user set it), its area is
  # missing from ETSource or the dumps, or its scaling gives NaN or infinity.
  def convertible?(scenario)
    if ALL_NEW_KEYS.any? { |key| scenario.user_values.key?(key) }
      holding_new_areas[scenario.area_code] += 1
    elsif !Atlas::Dataset.exists?(scenario.area_code)
      retired_areas[scenario.area_code] += 1
    elsif !@dataset_values.key?(scenario.area_code) || !@total_emissions.key?(scenario.area_code)
      undumped_areas[scenario.area_code] += 1
    elsif scenario.scaler && !finite_scaling?(scenario.scaler)
      unscalable_areas[scenario.area_code] += 1
    else
      return true
    end

    false
  end

  def convert(scenario)
    capped = false

    CONVERSIONS.each do |old_key, new_keys|
      next unless scenario.user_values.key?(old_key)

      factor = scenario.user_values[old_key].to_f / 100.0
      new_keys.each { |new_key| capped |= set_emissions(scenario, new_key, factor) }
    end

    COMBINED_CONVERSIONS.each do |new_key, attributes|
      next unless attributes.keys.any? { |old_key| scenario.user_values.key?(old_key) }

      factor = combined_factor(scenario, attributes)
      capped |= set_emissions(scenario, new_key, factor) if factor
    end

    capped_areas[scenario.area_code] += 1 if capped
  end

  # A missing base value makes reading the multiplier raise.
  def finite_scaling?(scaler)
    scaler.base_value.to_f.positive? && scaler.multiplier.finite?
  end

  # Writes start value × factor, capped at the max, and returns whether it was capped. Nothing is
  # written when the value equals the start value (old input at 100%, or no start emissions). Not
  # rounded to the 0.1 kT step: small regions have start values below it.
  def set_emissions(scenario, key, factor)
    start = start_value(scenario, key)
    emissions = start * factor

    return false if emissions == start

    max = max_value(scenario, start)
    capped = emissions > max

    scenario.user_values[key] = capped ? max : emissions

    capped
  end

  # Average of the old agriculture percentages, weighted by their area attributes. An unset old
  # input counts as 100% (no change). Nil when all weights are zero: the old inputs changed nothing.
  def combined_factor(scenario, attributes)
    area = @dataset_values[scenario.area_code]['area']
    weights = attributes.transform_values { |attribute| area[attribute].to_f }
    total_weight = weights.values.sum

    return unless total_weight.positive?

    weighted = weights.sum do |old_key, weight|
      scenario.user_values.fetch(old_key, DEFAULT_PERCENTAGE).to_f / 100.0 * weight
    end

    weighted / total_weight
  end

  # Demand of the molecule node the input sets (the input key without `emissions_`), scaled to the
  # scenario. The dump holds it as ETSource does, in kT: ETEngine's node demand / 10^6.
  def start_value(scenario, key)
    node = key.delete_prefix('emissions_')
    scaled(scenario, @dataset_values[scenario.area_code]['nodes'][node].to_f)
  end

  # As the input's max_value_gql. The total is scaled before rounding, as in a scaled graph.
  def max_value(scenario, start)
    total = @total_emissions[scenario.area_code][TOTAL_EMISSIONS_KEY].to_f
    dataset_derived = (scaled(scenario, total) * KT_PER_MT / TOTAL_EMISSIONS_DIVISOR).ceil(-1).to_f

    [dataset_derived, start * FACTOR_OF_START_VALUE].max
  end

  # Reads a JSONL dump into a hash keyed by area code.
  def read_jsonl(path)
    File.foreach(path).to_h do |line|
      record = JSON.parse(line)
      [record.delete('area_code'), record]
    end
  end

  def scaled(scenario, value)
    scenario.scaler ? scenario.scaler.scale(value) : value
  end
end

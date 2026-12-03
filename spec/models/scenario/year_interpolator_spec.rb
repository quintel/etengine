# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Scenario::YearInterpolator do
  context 'with a scenario' do
    let(:source) do
      create(:scenario, {
        id:              99999, # Avoid a collision with a preset ID
        end_year:        2050,
        user_values:     { 'grouped_input_one' => 75 },
        balanced_values: { 'grouped_input_two' => 50 }
      })
    end

    let(:interpolated) { described_class.call(scenario: source, year: 2030).value! }

    it 'returns a new scenario' do
      expect(interpolated).to be_a(Scenario)
    end

    it 'sets the end year' do
      expect(interpolated.end_year).to eq(2030)
    end

    it 'sets the dataset' do
      expect(interpolated.area_code).to eq('nl')
    end

    it 'interpolates user_values inputs' do
      # start = 100, min = 0, max = 100
      # 100 -> 75 in 39 years
      # = 87.820512821 in 19 years
      expect(interpolated.user_values['grouped_input_one'])
        .to be_within(1e-2).of(87.82)
    end

    it 'interpolates balanced_values inputs' do
      # start = 0, min = 0, max = 100
      # 0 -> 50 in 39 years
      # = 24.358974359 in 19 years
      expect(interpolated.balanced_values['grouped_input_two'])
        .to be_within(1e-2).of(24.35)
    end
  end

  context 'with a scenario containing a non-existant input' do
    let(:source) do
      create(:scenario, {
        id:          99999, # Avoid a collision with a preset ID
        end_year:    2050,
        user_values: {
          'grouped_input_one' => 75,
          'nope'              => 100
        }
      })
    end

    let(:interpolated) { described_class.call(scenario: source, year: 2030).value! }

    it 'keeps valid inputs' do
      expect(interpolated.user_values.keys).to include('grouped_input_one')
    end

    it 'removes the invalid input' do
      expect(interpolated.user_values.keys).not_to include('nope')
    end
  end

  context 'with a scenario containing an enum input' do
    let(:source) do
      create(:scenario, {
        id: 99999,
        end_year: 2050,
        user_values: {
          'grouped_input_one' => 75,
          'enum' => 'default'
        }
      })
    end

    let(:interpolated) { described_class.call(scenario: source, year: 2030).value! }

    it 'sets the inputs' do
      expect(interpolated.user_values.keys.sort)
        .to eq(%w[enum grouped_input_one])
    end

    it 'interpolates the numeric inputs' do
      expect(interpolated.user_values['grouped_input_one'])
        .to be_within(1e-2).of(87.82)
    end

    it 'retains the value of the enum input' do
      expect(interpolated.user_values['enum']).to eq('default')
    end
  end

  context 'with a scenario containing a boolean input' do
    let(:source) do
      create(:scenario, {
        id: 99999,
        end_year: 2050,
        user_values: {
          'grouped_input_one' => 75,
          'bool' => 1
        }
      })
    end

    let(:interpolated) { described_class.call(scenario: source, year: 2030).value! }

    it 'sets the inputs' do
      expect(interpolated.user_values.keys.sort)
        .to eq(%w[bool grouped_input_one])
    end

    it 'interpolates the numeric inputs' do
      expect(interpolated.user_values['grouped_input_one'])
        .to be_within(1e-2).of(87.82)
    end

    it 'retains the value of the boolean input' do
      expect(interpolated.user_values['bool']).to eq(1)
    end
  end

  context 'with a year older than the analysis year' do
    let(:source) do
      create(:scenario, {
        id:          99999, # Avoid a collision with a preset ID
        end_year:    2050,
        user_values: { 'grouped_input_one' => 75 }
      })
    end

    let(:result) { described_class.call(scenario: source, year: 2010) }

    it 'returns a failure' do
      expect(result).to be_failure
    end

    it 'includes an error about the analysis year' do
      expect(result.failure.values.flatten.first).to match(/must be posterior to the dataset analysis year/i)
    end
  end

  context 'with a year after the source scenario end year' do
    let(:source) do
      create(:scenario, {
        id:          99999, # Avoid a collision with a preset ID
        end_year:    2050,
        user_values: { 'grouped_input_one' => 75 }
      })
    end

    let(:result) { described_class.call(scenario: source, year: 2051) }

    it 'returns a failure' do
      expect(result).to be_failure
    end

    it 'includes an error about the original scenario' do
      expect(result.failure.values.flatten.first).to match(/must be prior to the original scenario end year/i)
    end
  end

  context 'with a year the same as the source scenario end year' do
    let(:source) do
      create(:scenario, {
        id:              99999, # Avoid a collision with a preset ID
        end_year:        2050,
        user_values:     { 'grouped_input_one' => 75 },
        balanced_values: { 'grouped_input_two' => 50 }
      })
    end

    let(:result) { described_class.call(scenario: source, year: 2050) }

    it 'returns a failure' do
      expect(result).to be_failure
    end

    it 'includes an error about the original scenario' do
      expect(result.failure.values.flatten.first).to match(/must be prior to the original scenario end year/i)
    end
  end

  context 'when the scenario has a heat network order' do
    let(:source) do
      create(:scenario, {
        id:          99999, # Avoid a collision with a preset ID
        end_year:    2050,
        user_values: { 'grouped_input_one' => 75 }
      })
    end

    let(:techs) do
      HeatNetworkOrder.default_order.reverse
    end

    let(:interpolated) { described_class.call(scenario: source, year: 2040).value! }

    before do
      HeatNetworkOrder.create!(scenario: source, order: techs)
    end

    it 'creates a heat network order for the interpolated scenario' do
      expect(interpolated.heat_network_orders.first).not_to be_nil
    end

    it 'does not reuse the original heat network order' do
      expect(interpolated.heat_network_orders.first.id)
        .not_to eq(source.heat_network_order.id)
    end

    it 'copies the heat network order attributes' do
      expect(interpolated.heat_network_orders.first.order).to eq(techs)
    end
  end

  context 'with a scaled scenario' do
    let(:scaled_source) do
      scenario = create(:scenario, {
        id: 99993,
        end_year: 2050,
        user_values: { 'grouped_input_one' => 100.0 },
        scaler: ScenarioScaling.new(
          area_attribute: 'present_number_of_residences',
          value:          1000
        )
      })
    end

    let(:result) { described_class.call(scenario: scaled_source, year: 2040) }

    it 'returns failure' do
      expect(result).to be_failure
    end

    it 'includes an error about scaled scenarios' do
      expect(result.failure.values.flatten.first).to match(/cannot interpolate scaled scenarios/)
    end
  end

  context 'when passing a start scenario' do
    let(:source) do
      create(:scenario, {
        id:          99999, # Avoid a collision with a preset ID
        end_year:    2050,
        user_values:      { 'grouped_input_one' => 75.0 },
        balanced_values:  { 'grouped_input_two' => 50 }
      })
    end

    let(:start_scenario) do
      create(:scenario, {
        id:          88888, # Avoid a collision with a preset ID
        end_year:    2030,
        user_values: { 'grouped_input_one' => 50.0 }
      })
    end

    let(:interpolated) do
      described_class.call(
        scenario: source, year: 2040, start_scenario:
      ).value!
    end

    it 'interpolates based on the start scenario values' do
      # 50 -> 75 in 20 years
      # = 62.5 in 10 years
      expect(interpolated.user_values['grouped_input_one'])
        .to be_within(1e-2).of(62.5)
    end

    it 'interpolates inputs even if not set in start scenario' do
      # 0 -> 50 in 20 years
      # = 25 in 10 years
      expect(interpolated.balanced_values['grouped_input_two'])
        .to be_within(1e-2).of(25)
    end
  end

  context 'when given a privacy' do
    let(:source) { create(:scenario, end_year: 2050, private: false) }

    it 'uses it in place of the scenario privacy' do
      expect(described_class.call(scenario: source, year: 2030, private: true).value!.private)
        .to be(true)
    end
  end
end

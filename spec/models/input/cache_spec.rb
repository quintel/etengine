# frozen_string_literal: true

require 'spec_helper'

describe Input::Cache do
  let(:cache)    { described_class.new }
  let(:scenario) { FactoryBot.build(:scenario, end_year: 2050) }
  let(:first)    { FactoryBot.build(:input, min_value: 2, max_value: 10, start_value: 5) }
  let(:second)   { FactoryBot.build(:input, min_value: 3, max_value: 9, start_value: 4) }

  before do
    allow(Input).to receive(:all).and_return([first, second])
    allow(Input).to receive(:get) { |key| [first, second].find { |input| input.key == key.to_s } }
    Rails.cache.clear
  end

  describe '#read' do
    it 'caches the values of all inputs in one write' do
      allow(Rails.cache).to receive(:write_multi).and_call_original

      cache.read(scenario, first)
      cache.read(scenario, second)

      expect(Rails.cache).to have_received(:write_multi).once
    end

    it 'returns the values when the cache write fails' do
      allow(Rails.cache).to receive(:write_multi).and_return(false)

      expect(cache.read(scenario, first)).to include(min: 2, max: 10, default: 5)
    end

    it 'caches the values calculated before an error' do
      second.min_value_gql = 'present:nil'
      cached_first = -> { Rails.cache.read("nl.2050.inputs.#{first.key}.values") }

      expect { cache.read(scenario, first) }
        .to raise_error(/returned nil/)
        .and(change(&cached_first).from(nil).to(include(min: 2)))
    end
  end

  describe '#read_many' do
    it 'caches the missing inputs in one write' do
      cache.read(scenario, first)
      Rails.cache.delete("nl.2050.inputs.#{second.key}.values")
      allow(Rails.cache).to receive(:write_multi).and_call_original

      cache.read_many(scenario, [first, second])
      cache.read_many(scenario, [first, second])

      expect(Rails.cache).to have_received(:write_multi).once
    end

    it 'returns the values when the cache write fails' do
      allow(Rails.cache).to receive(:write_multi).and_return(false)

      expect(cache.read_many(scenario, [first, second]))
        .to match(first.key => include(min: 2), second.key => include(min: 3))
    end
  end
end

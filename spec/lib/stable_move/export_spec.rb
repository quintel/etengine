# frozen_string_literal: true

require 'spec_helper'

describe StableMove::Export do
  let(:scenario) { FactoryBot.create(:scenario) }
  let(:missing_id) { Scenario.maximum(:id).to_i + 100 }

  let(:plan) do
    {
      'version' => '2027',
      'from_version' => 'latest',
      'planned_at' => '2027-01-12T09:00:00Z',
      'engine' => {
        'scenario_ids' => [scenario.id, missing_id],
        'protect' => [scenario.id],
        'area_codes' => { scenario.id.to_s => 'de', missing_id.to_s => 'nl' }
      }
    }
  end

  let(:io) { StringIO.new(''.b) }

  before { allow(Settings).to receive(:version_tag).and_return('latest') }

  def messages
    io.rewind
    MessagePack::Unpacker.new(Zlib::GzipReader.new(io)).each.to_a
  end

  it 'lists the scenarios this engine does not have' do
    expect(described_class.new(plan, io).call['missing_scenarios']).to eq([missing_id])
  end

  it 'lists the scenarios whose area code differs from MyETM' do
    expect(described_class.new(plan, io).call['area_mismatches'])
      .to eq([{ 'scenario_id' => scenario.id, 'myetm' => 'de', 'engine' => 'nl' }])
  end

  it 'summarises the report as lines of text' do
    summary = described_class.summary(described_class.new(plan, io).call)

    expect(summary).to include(
      "Scenarios written: 1 of the plan's 2",
      'Scenarios not in this engine: 1',
      "   - #{missing_id}",
      "   - scenario #{scenario.id}: de in MyETM, nl here",
      'Attachment files not found: 0'
    )
  end

  it "reports the plan's planned_at and when it was exported" do
    expect(described_class.new(plan, io).call).to include(
      'planned_at' => '2027-01-12T09:00:00Z', 'exported_at' => a_string_matching(/\A\d{4}-/)
    )
  end

  it 'writes a header, the rows and an end record with the counts' do
    described_class.new(plan, io).call

    expect(messages.pluck('type')).to eq(%w[header rows end])
  end

  it 'reports the rows it wrote so far' do
    progress = []
    described_class.new(plan, io, progress: ->(table, count) { progress << [table, count] }).call

    expect(progress).to include(['scenarios', 1])
  end

  it 'writes a blob that attachments share once' do
    stub_const('StableMove::Export::SLICE', 1)
    clone = FactoryBot.create(:scenario)
    attachment = ScenarioAttachment.create!(scenario:, key: 'esdl_file')
    attachment.file.attach(io: StringIO.new('<esdl/>'), filename: 'energy_system.esdl')
    ScenarioAttachment.create!(scenario: clone, key: 'esdl_file').file.attach(attachment.file.blob)
    plan['engine']['scenario_ids'] << clone.id

    expect(described_class.new(plan, io).call['rows']).to include('active_storage_blobs' => 1)
  end

  it 'counts the scenarios it found in the header' do
    described_class.new(plan, io).call
    expect(messages.first)
      .to include('scenario_ids' => [scenario.id, missing_id], 'scenarios_found' => 1)
  end

  it 'writes the scenarios MyETM protects as keep_compatible' do
    described_class.new(plan, io).call
    rows = messages.find { |message| message['table'] == 'scenarios' }

    expect(rows['rows'].first[rows['columns'].index('keep_compatible')]).to eq('1')
  end

  it 'refuses a plan that moves scenarios from another version' do
    allow(Settings).to receive(:version_tag).and_return('2025.01')

    expect { described_class.new(plan, io).call }.to raise_error(StableMove::Error, /from latest/)
  end
end

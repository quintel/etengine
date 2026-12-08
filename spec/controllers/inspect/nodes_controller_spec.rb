require 'spec_helper'

describe Inspect::NodesController do
  let(:admin) { FactoryBot.create(:admin) }
  let(:scenario) { FactoryBot.create(:scenario) }

  describe 'GET index' do
    before do
      sign_in admin
      get :index, params: { graph_name: 'energy', api_scenario_id: scenario.id }
    end

    it 'is successful' do
      expect(response).to render_template(:index)
    end
  end

  describe 'GET show' do
    context 'with a valid graph and node key' do
      it 'is successful' do
        get :show, params: { api_scenario_id: scenario.id, graph_name: 'energy', id: 'foo' }
        expect(response).to render_template(:show)
      end
    end

    context 'with a diagram' do
      let(:depths) { [] }

      def get_diagram(depth: nil)
        params = { api_scenario_id: scenario.id, graph_name: 'energy', id: 'foo', format: :svg }
        get(:show, params: depth ? params.merge(depth:) : params)
      end

      before do
        allow_any_instance_of(Qernel::Node).to receive(:to_image) do |_node, depth|
          depths << depth
          instance_double(GraphDiagram, to_svg: '<svg></svg>')
        end
      end

      it 'draws three levels by default' do
        get_diagram
        expect(depths).to eq([3])
      end

      it 'draws three levels for a guest asking for another depth' do
        get_diagram(depth: 4)
        expect(depths).to eq([3])
      end

      it 'draws three levels for a signed-in user asking for another depth' do
        sign_in FactoryBot.create(:user)
        get_diagram(depth: 1000)
        expect(depths).to eq([3])
      end

      it 'draws three levels for an admin by default' do
        sign_in admin
        get_diagram
        expect(depths).to eq([3])
      end

      it 'draws the depth an admin asks for' do
        sign_in admin
        get_diagram(depth: 1000)
        expect(depths).to eq([1000])
      end
    end

    context 'with a valid graph and invalid node key' do
      it 'renders Not Found' do
        get :show, params: { api_scenario_id: scenario.id, graph_name: 'energy', id: 'nope' }
        expect(response).to be_not_found
      end
    end

    context 'with a valid node key, but incorrect graph' do
      it 'renders Not Found' do
        get :show, params: { api_scenario_id: scenario.id, graph_name: 'molecules', id: 'foo' }
        expect(response).to be_not_found
      end
    end

    context 'with n valid node key, but illegal graph' do
      it 'renders Not Found' do
        get :show, params: { api_scenario_id: scenario.id, graph_name: 'nope', id: 'foo' }
        expect(response).to be_not_found
      end
    end
  end
end

require 'spec_helper'

module Qernel

describe Carrier do
  describe "#method_missing" do
    it "should create dynamic carrier key boolean methods" do
      expect(Carrier.new(:key => 'foo').foo?).to be_truthy
      expect(Carrier.new(:key => 'baz').foo?).to be_falsey
    end
  end
end

end

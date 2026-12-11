# frozen_string_literal: true

RSpec.describe Hanami::Router::GlobbedPath do
  let(:http_method) { "PUT" }
  let(:path) { Mustermann.new("/api/*any", type: :rails, version: "5.0") }
  let(:to) { double(:endpoint) }
  let(:scope) { double(:scope) }

  subject { described_class.new(http_method, path, to, scope, [http_method]) }

  describe "#match" do
    let(:env) { {} }

    it "returns nil if the method doesn't match" do
      env.merge!(
        Rack::PATH_INFO => "/api/orders",
        Rack::REQUEST_METHOD => "GET"
      )

      expect(subject.match(env)).to be_nil
    end

    it "returns nil if the pattern doesn't match" do
      env.merge!(
        Rack::PATH_INFO => "/orders",
        Rack::REQUEST_METHOD => "PUT"
      )

      expect(subject.match(env)).to be_nil
    end

    it "returns the endpoint, captures, scope and request methods if both method and pattern match" do
      env.merge!(
        Rack::PATH_INFO => "/api/orders",
        Rack::REQUEST_METHOD => "PUT"
      )

      expected = Hanami::Router::Match.new(to, {"any" => "orders"}, scope, ["PUT"])
      expect(subject.match(env)).to eq(expected)
    end
  end
end

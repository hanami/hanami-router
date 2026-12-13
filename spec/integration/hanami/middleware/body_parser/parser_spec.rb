# frozen_string_literal: true

require "hanami/middleware/body_parser"
require "rack/mock"

RSpec.describe Hanami::Middleware::BodyParser do
  describe "JSON parser" do
    subject(:env) do
      Rack::MockRequest.env_for("/", method: "POST", "CONTENT_TYPE" => content_type, input: body).tap do |env|
        middleware.call(env)
      end
    end

    let(:app) { ->(_env) { [200, {}, "app"] } }
    let(:middleware) { Hanami::Middleware::BodyParser.new(app, [:json]) }
    let(:body)         { "" }
    let(:content_type) { "" }

    describe "JSON request" do
      let(:body)         { %({"attribute":"ok"}) }
      let(:content_type) { "application/json" }

      it "stores parsed body" do
        expect(env["router.parsed_body"]).to eq("attribute" => "ok")
      end

      # The router reads the parsed body, and merges it into router.params with the other params.
      it "does not set router.params" do
        expect(env.keys).not_to include("router.params")
      end

      it "does not change router.params set before it" do
        earlier = {draft: "1"}.freeze
        env = Rack::MockRequest.env_for("/", method: "POST", "CONTENT_TYPE" => content_type, input: body)
        env["router.params"] = earlier
        middleware.call(env)

        expect(env["router.params"]).to equal(earlier)
      end

      describe "with non hash body" do
        let(:body) { %([{"foo":"bar"}]) }

        it "stores parsed body" do
          expect(env["router.parsed_body"]).to eq([{"foo" => "bar"}])
        end
      end

      describe "with malformed json" do
        let(:body) { %({"hanami":"ok" "attribute":"ok"}) }
        it "raises an exception" do
          expect { env }.to raise_error(Hanami::Middleware::BodyParser::BodyParsingError)
        end
      end
    end

    describe "JSON API request" do
      let(:body)         { %({"data": {"attribute":"ok"}}) }
      let(:content_type) { "application/vnd.api+json" }

      it "stores parsed body" do
        expect(env["router.parsed_body"]).to eq("data" => {"attribute" => "ok"})
      end

      # See https://github.com/hanami/router/issues/237
      context "when payload contains '%'" do
        let(:body) { %({"foo": "%"}) }

        it "parses the body" do
          expect(env["router.parsed_body"]).to eq("foo" => "%")
        end
      end

      describe "with malformed json" do
        let(:body) { %({"hanami":"ok" "attribute":"ok"}) }

        it "raises an exception" do
          expect { env }.to raise_error(Hanami::Middleware::BodyParser::BodyParsingError)
        end
      end
    end

    describe "request with unknown content type" do
      let(:body)         { %(<element>ok</element>) }
      let(:content_type) { "application/xml" }

      it "does not parse body params" do
        expect(env.keys).not_to include("router.parsed_body")
        expect(env.keys).not_to include("router.params")
      end
    end

    describe "request without content type" do
      let(:body) { "hanami=ok" }

      it "does not parse body params" do
        expect(env.keys).not_to include("router.parsed_body")
        expect(env.keys).not_to include("router.params")
      end
    end

    describe "already parsed request" do
      subject(:env) do
        Rack::MockRequest.env_for("/", method: "POST", "CONTENT_TYPE" => content_type, input: body, "router.parsed_body" => {"already" => "parsed"}).tap do |env|
          middleware.call(env)
        end
      end

      let(:body)         { %({"attribute":"ok"}) }
      let(:content_type) { "application/json" }

      it "does not parse the request body" do
        expect(env["router.parsed_body"]).to eq({"already" => "parsed"})
      end
    end
  end
end

# frozen_string_literal: true

RSpec.describe Hanami::Router::MountedPath do
  let(:prefix) { Mustermann.new("/api", type: :rails, version: "5.0") }
  let(:app) { double(:app) }
  let(:scope) { double(:scope) }

  subject { described_class.new(prefix, app, scope) }

  describe "#match" do
    let(:env) { {} }

    it "returns nil if the path doesn't match the prefix" do
      env.merge!(Rack::PATH_INFO => "/checkout")

      expect(subject.match(env)).to be_nil
    end

    it "returns nil if the prefix matches only part of a segment" do
      %w[/apix /api.json /api%2Forders].each do |path|
        match = subject.match(env.merge(Rack::PATH_INFO => path))
        expect(match).to be_nil, "expected no match for #{path}"
      end
    end

    it "returns the app, named captures and scope when the path matches, for any request method" do
      env.merge!(Rack::PATH_INFO => "/api/orders")

      match = subject.match(env)

      expect(match.endpoint).to be(app)
      expect(match.params).to eq({})
      expect(match.scope).to be(scope)
      expect(match.accepts_method?("DELETE")).to be(true)
    end

    it "does not change the env" do
      env.merge!(Rack::PATH_INFO => "/api/orders", Rack::SCRIPT_NAME => "")

      expect { subject.match(env) }.not_to(change { env.dup })
    end

    context "with a root prefix" do
      let(:prefix) { Mustermann.new("/", type: :rails, version: "5.0") }

      before :each do
        env.merge!(Rack::PATH_INFO => "/orders")
      end

      it "keeps the leading slash in the PATH_INFO" do
        expect(subject.match(env).path_info).to eq("/orders")
      end

      it "uses an empty string for the SCRIPT_NAME" do
        expect(subject.match(env).script_name).to eq("")
      end
    end

    context "with a non-root prefix" do
      before :each do
        env.merge!(Rack::PATH_INFO => "/api/orders")
      end

      it "adds the prefix to the SCRIPT_NAME" do
        expect(subject.match(env).script_name).to eq("/api")
      end

      it "adds the prefix to an existing SCRIPT_NAME" do
        env.merge!(Rack::SCRIPT_NAME => "/app")

        expect(subject.match(env).script_name).to eq("/app/api")
      end

      it "removes the prefix from the PATH_INFO" do
        expect(subject.match(env).path_info).to eq("/orders")
      end

      it "uses an empty string for the PATH_INFO when the request matches the mount point exactly" do
        env.merge!(Rack::PATH_INFO => "/api")

        expect(subject.match(env).path_info).to eq("")
      end
    end

    context "with a prefix containing dynamic segments" do
      let(:prefix) { Mustermann.new("/stations/:station_id", type: :rails, version: "5.0") }

      before :each do
        env.merge!(Rack::PATH_INFO => "/stations/42/trains")
      end

      it "adds the matched path to the SCRIPT_NAME" do
        expect(subject.match(env).script_name).to eq("/stations/42")
      end

      it "removes the matched portion from the PATH_INFO" do
        expect(subject.match(env).path_info).to eq("/trains")
      end

      it "returns the named captures" do
        expect(subject.match(env).params).to eq({"station_id" => "42"})
      end
    end
  end
end

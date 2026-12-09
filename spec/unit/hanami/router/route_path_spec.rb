# frozen_string_literal: true

require "rack/mock"

RSpec.describe Hanami::Router, "#route_path" do
  subject do
    ep = ->(*) { [200, {}, ["OK"]] }
    described_class.new do
      get "/", to: ep
      get "/books/:id", to: ep
      get "/files/*path", to: ep
      scope("admin") { mount ep, at: "/" }
    end
  end

  it "returns the matched route's path, as it was defined, or nil" do
    paths = %w[/ /books/1 /files/a/b /admin/x /missing].map { |path| subject.route_path(Rack::MockRequest.env_for(path)) }

    expect(paths).to eq ["/", "/books/:id", "/files/*path", "/admin", nil]
  end

  it "does not change the env, even for a mount" do
    env = Rack::MockRequest.env_for("/admin/x")

    expect { subject.route_path(env) }.not_to(change { env.dup })
  end
end

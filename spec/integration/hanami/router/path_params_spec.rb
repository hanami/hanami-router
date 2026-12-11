# frozen_string_literal: true

require "rack/mock"
require "hanami/middleware/body_parser"

RSpec.describe "Path params" do
  let(:endpoint) { ->(*) { [200, {}, ["OK"]] } }

  def call(router, path, **options)
    env = Rack::MockRequest.env_for(path, **options)
    router.call(env)
    env
  end

  it "is empty for a route without variables" do
    e = endpoint
    router = Hanami::Router.new { get "/books", to: e }

    expect(call(router, "/books")["router.path_params"]).to eq({})
  end

  it "has symbolized params from route variables" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:book_id/chapters/:id", to: e }

    expect(call(router, "/books/1/chapters/2")["router.path_params"]).to eq(book_id: "1", id: "2")
  end

  it "has nil for an optional variable that does not match" do
    e = endpoint
    router = Hanami::Router.new { get "/books(.:format)", to: e }

    expect(call(router, "/books")["router.path_params"]).to eq(format: nil)
    expect(call(router, "/books.json")["router.path_params"]).to eq(format: "json")
  end

  it "has params from a constrained variable" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:id", to: e, constraints: {id: /\d+/} }

    expect(call(router, "/books/23")["router.path_params"]).to eq(id: "23")
  end

  it "has params from a glob" do
    e = endpoint
    router = Hanami::Router.new { get "/files/*path", to: e }

    expect(call(router, "/files/a/b")["router.path_params"]).to eq(path: "a/b")
  end

  it "has params from a scope prefix" do
    e = endpoint
    router = Hanami::Router.new do
      scope "stations/:station_id" do
        get "/books/:id", to: e
      end
    end

    expect(call(router, "/stations/1/books/2")["router.path_params"]).to eq(station_id: "1", id: "2")
  end

  it "has params from the prefix of a mounted app" do
    e = endpoint
    router = Hanami::Router.new { mount e, at: "/stations/:station_id" }

    expect(call(router, "/stations/1/anything")["router.path_params"]).to eq(station_id: "1")
  end

  it "combines params from a mount prefix and a nested router" do
    e = endpoint
    inner = Hanami::Router.new { get "/books/:id", to: e }
    router = Hanami::Router.new { mount inner, at: "/stations/:station_id" }

    expect(call(router, "/stations/1/books/2")["router.path_params"]).to eq(station_id: "1", id: "2")
  end

  it "leaves out query string params, even with the same name as a path param" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:id", to: e }
    env = call(router, "/books/1?id=2&page=3")

    expect(env["router.path_params"]).to eq(id: "1")
    expect(env["router.params"]).to eq(id: "1", page: "3")
  end

  it "leaves out form body params" do
    e = endpoint
    router = Hanami::Router.new { patch "/books/:id", to: e }
    env = call(router, "/books/1", method: "PATCH", params: {id: "2", title: "Dune"})

    expect(env["router.path_params"]).to eq(id: "1")
  end

  it "leaves out a body parsed by the body parser middleware" do
    e = endpoint
    router = Hanami::Router.new { patch "/books/:id", to: e }
    app = Hanami::Middleware::BodyParser.new(router, :json)
    env = Rack::MockRequest.env_for(
      "/books/1",
      method: "PATCH",
      "CONTENT_TYPE" => "application/json",
      input: %({"id": "2", "title": "Dune"})
    )
    app.call(env)

    expect(env["router.path_params"]).to eq(id: "1")
  end

  it "gives each request its own path params" do
    seen = []
    e = lambda do |env|
      seen << env["router.path_params"].dup
      env["router.path_params"][:changed] = true
      [200, {}, ["OK"]]
    end
    router = Hanami::Router.new do
      get "/books", to: e
      get "/books/:id", to: e
    end

    2.times { call(router, "/books") }
    2.times { call(router, "/books/1") }

    expect(seen).to eq([{}, {}, {id: "1"}, {id: "1"}])
  end

  it "is available from a recognized route" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:id", to: e }
    route = router.recognize("/books/1?id=2")

    expect(route.path_params).to eq(id: "1")
  end
end

# frozen_string_literal: true

require "pathname"
require "rack/mock"
require "rack/multipart"
require "hanami/middleware/body_parser"

RSpec.describe Hanami::Router::Params do
  let(:router) do
    e = endpoint

    Hanami::Router.new do
      get "/books/:id", to: e
      patch "/books/:id", to: e
      post "/uploads", to: e
    end
  end

  # A plain Rack endpoint, giving the request params it used.
  let(:endpoint) do
    lambda do |env|
      env["test.request_params"] = Hanami::Router::Params.new(env)
      [200, {}, ["OK"]]
    end
  end

  def request_params(app, path, **options)
    env = Rack::MockRequest.env_for(path, **options)
    app.call(env)
    env.fetch("test.request_params")
  end

  it "separates path, query and body params" do
    params = request_params(router, "/books/1?id=2&page=3", method: "PATCH", params: {id: "4", title: "Dune"})

    expect(params.path).to eq(id: "1")
    expect(params.query).to eq(id: "2", page: "3")
    expect(params.body).to eq(id: "4", title: "Dune")
  end

  it "gives path params priority over body params, and body params priority over query params" do
    params = request_params(router, "/books/1?id=2&title=Query&page=3", method: "PATCH", params: {id: "4", title: "Dune"})

    expect(params.to_h).to eq(id: "1", title: "Dune", page: "3")
    expect(params[:id]).to eq("1")
    expect(params[:title]).to eq("Dune")
    expect(params[:missing]).to be(nil)
  end

  it "has empty params for a plain request without path params" do
    e = endpoint
    router = Hanami::Router.new { get "/books", to: e }
    params = request_params(router, "/books")

    expect(params.path).to eq({})
    expect(params.query).to eq({})
    expect(params.body).to eq({})
    expect(params.to_h).to eq({})
  end

  it "has the body parsed by the body parser middleware" do
    app = Hanami::Middleware::BodyParser.new(router, :json)
    params = request_params(app, "/books/1", method: "PATCH", "CONTENT_TYPE" => "application/json", input: %({"title": "Dune"}))

    expect(params.body).to eq(title: "Dune")
    expect(params.to_h).to eq(title: "Dune", id: "1")
  end

  it "has a parsed body that is not a Hash under the :_ key, with symbol keys in its hashes" do
    app = Hanami::Middleware::BodyParser.new(router, :json)
    params = request_params(app, "/books/1", method: "PATCH", "CONTENT_TYPE" => "application/json", input: %([{"title": "Dune"}, "Emma"]))

    expect(params.body).to eq(_: [{title: "Dune"}, "Emma"])
    expect(params.to_h).to eq(_: [{title: "Dune"}, "Emma"], id: "1")
    expect(params.env["router.params"]).to eq(params.to_h)
  end

  it "does not let a nil path param from an optional segment override a body param" do
    e = endpoint
    router = Hanami::Router.new { patch "/books/:id(.:format)", to: e }
    app = Hanami::Middleware::BodyParser.new(router, :json)
    params = request_params(app, "/books/1", method: "PATCH", "CONTENT_TYPE" => "application/json", input: %({"format": "pdf"}))

    expect(params.path).to eq(id: "1", format: nil)
    expect(params.to_h).to eq(format: "pdf", id: "1")
  end

  it "has multipart form fields and files" do
    path = Pathname.new(Dir.pwd).join("spec", "support", "fixtures", "foo.xml").realpath
    data = Rack::Multipart.build_multipart("title" => "Dune", "file" => Rack::Multipart::UploadedFile.new(path))

    params = request_params(
      router,
      "/uploads",
      method: "POST",
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{Rack::Multipart::MULTIPART_BOUNDARY}",
      "CONTENT_LENGTH" => data.length.to_s,
      input: StringIO.new(data)
    )

    expect(params[:title]).to eq("Dune")
    expect(params[:file]).to include(filename: "foo.xml")
    expect(params[:file][:tempfile].read).to eq(File.binread(path))
  end

  it "raises ParamsParsingError for a body that cannot be parsed" do
    params = request_params(
      router,
      "/uploads",
      method: "POST",
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{Rack::Multipart::MULTIPART_BOUNDARY}",
      input: "--#{Rack::Multipart::MULTIPART_BOUNDARY}\r\nnot a valid part"
    )

    expect { params.body }.to raise_error(Hanami::Router::ParamsParsingError)
    expect { params.to_h }.to raise_error(Hanami::Router::ParamsParsingError)
  end

  it "raises ParamsParsingError for a query string that cannot be parsed" do
    params = described_class.new(Rack::MockRequest.env_for("/books?a[]=1&a[b]=2"))

    expect { params.query }.to raise_error(Hanami::Router::ParamsParsingError)
  end

  it "raises ParamsParsingError for a query param key that is not valid UTF-8" do
    params = described_class.new(Rack::MockRequest.env_for("/books?%E9=1"))

    expect { params.query }.to raise_error(Hanami::Router::ParamsParsingError)
  end

  it "parses nothing until asked" do
    env = Rack::MockRequest.env_for("/books?a[]=1&a[b]=2")

    expect { described_class.new(env).path }.not_to raise_error
  end

  context "with a body that is not a form" do
    it "has empty body params for a body without a content type" do
      env = Rack::MockRequest.env_for("/books/1", method: "POST", input: %({"id": "9", "title": "Dune"}))
      env.delete("CONTENT_TYPE")
      params = described_class.new(env)

      expect(params.body).to eq({})
    end

    it "has empty body params for a JSON body without a body parser" do
      params = described_class.new(
        Rack::MockRequest.env_for("/books/1", method: "POST", "CONTENT_TYPE" => "application/json", input: %({"title": "Dune"}))
      )

      expect(params.body).to eq({})
    end

    it "has form params for a form content type with parameters" do
      params = described_class.new(
        Rack::MockRequest.env_for(
          "/books/1",
          method: "POST",
          "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8",
          input: "title=Dune"
        )
      )

      expect(params.body).to eq(title: "Dune")
    end
  end

  it "returns hashes that can be changed, even when empty" do
    params = described_class.new(Rack::MockRequest.env_for("/books"))

    expect { params.path[:a] = 1 }.not_to raise_error
    expect { params.query[:a] = 1 }.not_to raise_error
    expect { params.body[:a] = 1 }.not_to raise_error
    expect { params.to_h[:a] = 1 }.not_to raise_error
  end

  it "returns the path params from the env" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:id", to: e }
    env = Rack::MockRequest.env_for("/books/1")
    router.call(env)
    params = env.fetch("test.request_params")

    expect(params.path).to be(env["router.path_params"])
  end

  it "keeps router params and path params apart" do
    e = endpoint
    router = Hanami::Router.new { get "/books/:id", to: e }
    env = Rack::MockRequest.env_for("/books/1")
    router.call(env)

    env["router.params"][:id] = "changed"

    expect(env["router.path_params"]).to eq(id: "1")
  end
end

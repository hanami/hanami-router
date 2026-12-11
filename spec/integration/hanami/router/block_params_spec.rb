# frozen_string_literal: true

require "json"
require "pathname"
require "rack/mock"
require "rack/multipart"
require "hanami/middleware/body_parser"

RSpec.describe "Block params" do
  let(:router) do
    Hanami::Router.new do
      get "/books/:id" do
        JSON.generate(path: path_params, query: query_params, body: body_params, params: params)
      end

      patch "/books/:id" do
        JSON.generate(path: path_params, query: query_params, body: body_params, params: params)
      end

      post "/uploads" do
        file = params[:file]
        "#{params[:title]}: #{file[:filename]} (#{file[:tempfile].read.bytesize} bytes)"
      end

      get "/static" do
        "static"
      end
    end
  end

  def call(app, path, **options)
    env = Rack::MockRequest.env_for(path, **options)
    status, _, body = app.call(env)
    [status, body.join]
  end

  def call_json(app, path, **options)
    status, body = call(app, path, **options)
    expect(status).to eq(200)
    JSON.parse(body, symbolize_names: true)
  end

  it "separates path, query and body params" do
    result = call_json(router, "/books/1?id=2&page=3", method: "PATCH", params: {id: "4", title: "Dune"})

    expect(result[:path]).to eq(id: "1")
    expect(result[:query]).to eq(id: "2", page: "3")
    expect(result[:body]).to eq(id: "4", title: "Dune")
  end

  it "gives path params priority over body params, and body params priority over query params" do
    result = call_json(router, "/books/1?id=2&title=Query&page=3", method: "PATCH", params: {id: "4", title: "Dune"})

    expect(result[:params]).to eq(id: "1", title: "Dune", page: "3")
  end

  it "has empty query and body params for a plain request" do
    result = call_json(router, "/books/1")

    expect(result).to eq(path: {id: "1"}, query: {}, body: {}, params: {id: "1"})
  end

  it "has nested query params" do
    result = call_json(router, "/books/1?filter[author]=Herbert")

    expect(result[:query]).to eq(filter: {author: "Herbert"})
    expect(result[:params]).to eq(id: "1", filter: {author: "Herbert"})
  end

  context "with the body parser middleware" do
    let(:app) { Hanami::Middleware::BodyParser.new(router, :json) }

    def json_request(body)
      {method: "PATCH", "CONTENT_TYPE" => "application/json", input: body}
    end

    it "has the parsed body as body params" do
      result = call_json(app, "/books/1?title=Query", **json_request(%({"id": "4", "title": "Dune"})))

      expect(result[:body]).to eq(id: "4", title: "Dune")
      expect(result[:params]).to eq(id: "1", title: "Dune")
    end

    it "has a parsed body that is not a Hash under the :_ key" do
      result = call_json(app, "/books/1", **json_request(%(["a", "b"])))

      expect(result[:body]).to eq(_: ["a", "b"])
      expect(result[:params]).to eq(id: "1", _: ["a", "b"])
    end
  end

  context "without a body parser" do
    it "has empty body params for a JSON body" do
      result = call_json(router, "/books/1", method: "PATCH", "CONTENT_TYPE" => "application/json", input: %({"title": "Dune"}))

      expect(result[:body]).to eq({})
      expect(result[:params]).to eq(id: "1")
    end

    # See: https://github.com/hanami/hanami-router/issues/296
    it "has multipart form fields and files as params" do
      path = Pathname.new(Dir.pwd).join("spec", "support", "fixtures", "foo.xml").realpath
      data = Rack::Multipart.build_multipart("title" => "Dune", "file" => Rack::Multipart::UploadedFile.new(path))

      status, body = call(
        router,
        "/uploads",
        method: "POST",
        "CONTENT_TYPE" => "multipart/form-data; boundary=#{Rack::Multipart::MULTIPART_BOUNDARY}",
        "CONTENT_LENGTH" => data.length.to_s,
        input: StringIO.new(data)
      )

      expect(status).to eq(200)
      expect(body).to eq("Dune: foo.xml (#{File.size(path)} bytes)")
    end
  end

  it "keeps params set in router.params before routing" do
    env = Rack::MockRequest.env_for("/books/1")
    env["router.params"] = {from_middleware: "yes"}
    _, _, body = router.call(env)

    expect(JSON.parse(body.join, symbolize_names: true)[:params]).to eq(from_middleware: "yes", id: "1")
  end

  context "with params that cannot be parsed" do
    it "returns 400 Bad Request for a malformed body" do
      router = Hanami::Router.new { post("/submit") { body_params.inspect } }
      status, body = call(
        router,
        "/submit",
        method: "POST",
        "CONTENT_TYPE" => "multipart/form-data; boundary=#{Rack::Multipart::MULTIPART_BOUNDARY}",
        input: "--#{Rack::Multipart::MULTIPART_BOUNDARY}\r\nnot a valid part"
      )

      expect(status).to eq(400)
      expect(body).to eq("Bad Request")
    end

    def call_with_query(app, path, query_string, **options)
      env = Rack::MockRequest.env_for(path, **options)
      env["QUERY_STRING"] = query_string
      status, _, body = app.call(env)
      [status, body.join]
    end

    it "returns 400 Bad Request for a query string with conflicting param types" do
      expect(call_with_query(router, "/books/1", "a=1&a[b]=2")).to eq([400, "Bad Request"])
    end

    it "returns 400 Bad Request for a query param key that is not valid UTF-8" do
      expect(call_with_query(router, "/books/1", "%ff=1")).to eq([400, "Bad Request"])
    end

    it "returns 400 Bad Request for a form body that cannot be parsed" do
      status, body = call(
        router,
        "/books/1",
        method: "PATCH",
        "CONTENT_TYPE" => "application/x-www-form-urlencoded",
        input: "a=1&a[b]=2"
      )

      expect([status, body]).to eq([400, "Bad Request"])
    end
  end
end

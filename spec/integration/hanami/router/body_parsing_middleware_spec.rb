# frozen_string_literal: true

require "hanami/middleware/body_parser"

RSpec.describe "Body parsing" do
  before do
    endpoint = lambda { |env|
      [200, {}, [env["router.params"].inspect]]
    }
    not_parsed_endpoint = lambda { |_env|
      [200, {}, ["Hello"]]
    }

    @routes = Hanami::Router.new do
      patch "/books/:id",   to: endpoint
      patch "/authors/:id", to: endpoint
      get   "/books",       to: not_parsed_endpoint
    end

    middleware = Hanami::Middleware::BodyParser.new(@routes, [:json, XMLBodyParser])
    @app = Rack::MockRequest.new(middleware)
  end

  context "Not POST, PUT, PATCH request" do
    it "is successful" do
      response = @app.get("/books", "CONTENT_TYPE" => "text/plain", lint: true)

      expect(response.status).to eq(200)
      expect(response.body).to eq("Hello")
    end
  end

  context "JSON" do
    it "is successful (JSON)" do
      body     = StringIO.new(%({"published":"true"}).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/books/23", "CONTENT_TYPE" => "application/json", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:published=>"true", :id=>"23"}))
      else
        expect(response.body).to eq(%({published: "true", id: "23"}))
      end
    end

    # See https://github.com/hanami/router/issues/124
    it "does not overrides URI params" do
      body     = StringIO.new(%({"id":"1"}).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/books/23", "CONTENT_TYPE" => "application/json", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:id=>"23"}))
      else
        expect(response.body).to eq(%({id: "23"}))
      end
    end

    it "is successful (JSON as array)" do
      body     = StringIO.new(%(["alpha", "beta"]).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/books/23", "CONTENT_TYPE" => "application/json", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:_=>["alpha", "beta"], :id=>"23"}))
      else
        expect(response.body).to eq(%({_: ["alpha", "beta"], id: "23"}))
      end
    end

    # See https://github.com/hanami/utils/issues/169
    it "does not eval untrusted input" do
      body     = StringIO.new(%({"json_class": "Foo"}).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/books/23", "CONTENT_TYPE" => "application/json", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:json_class=>"Foo", :id=>"23"}))
      else
        expect(response.body).to eq(%({json_class: "Foo", id: "23"}))
      end
    end

    it "is idempotent" do
      2.times do
        body     = StringIO.new(%({"published":"true"}).encode(Encoding::ASCII_8BIT))
        response = @app.patch("/books/23", "CONTENT_TYPE" => "application/json", "rack.input" => body, lint: true)

        expect(response.status).to eq(200)

        if RUBY_VERSION < "3.4"
          expect(response.body).to eq(%({:published=>"true", :id=>"23"}))
        else
          expect(response.body).to eq(%({published: "true", id: "23"}))
        end
      end
    end
  end

  # The body parser only parses the body, into router.parsed_body. The router then merges it into
  # router.params with the other params. So router.params has the body params wherever the body
  # parser runs before the router builds them. The body's title beats the query string's, and the
  # path's id beats the body's.
  context "in each place the body parser can run before the router" do
    let(:seen) { [] }
    let(:endpoint) { ->(env) { seen << env["router.params"]; [200, {}, ["OK"]] } }
    let(:expected) { {title: "Body", page: "2", id: "1"} }

    def json_request(app, path)
      env = Rack::MockRequest.env_for(path, method: "PATCH", input: %({"title":"Body","id":"9"}), "CONTENT_TYPE" => "application/json")
      app.call(env)
      seen.last
    end

    it "works in front of the router" do
      router = Hanami::Router.new.tap { |r| r.patch "/books/:id", to: endpoint }
      app = Hanami::Middleware::BodyParser.new(router, :json)

      expect(json_request(app, "/books/1?title=Query&page=2")).to eq(expected)
    end

    it "works as router middleware" do
      e = endpoint
      router = Hanami::Router.new do
        use Hanami::Middleware::BodyParser, :json
        patch "/books/:id", to: e
      end

      expect(json_request(router, "/books/1?title=Query&page=2")).to eq(expected)
    end

    it "works as scope middleware" do
      e = endpoint
      router = Hanami::Router.new do
        scope "api" do
          use Hanami::Middleware::BodyParser, :json
          patch "/books/:id", to: e
        end
      end

      expect(json_request(router, "/api/books/1?title=Query&page=2")).to eq(expected)
    end

    it "works in front of a mounted router" do
      inner = Hanami::Router.new.tap { |r| r.patch "/:id", to: endpoint }
      app = Hanami::Middleware::BodyParser.new(inner, :json)
      router = Hanami::Router.new { mount app, at: "/books" }

      expect(json_request(router, "/books/1?title=Query&page=2")).to eq(expected)
    end
  end

  # Without a router after the body parser, nothing merges the body into router.params. The app
  # can read the body with Hanami::Router::Params, or from router.parsed_body.
  context "with no router after the body parser" do
    let(:seen) { [] }
    let(:endpoint) { ->(env) { seen << [env["router.params"], Hanami::Router::Params.new(env).body]; [200, {}, ["OK"]] } }

    def json_request(app, path)
      env = Rack::MockRequest.env_for(path, method: "PATCH", input: %({"title":"Body"}), "CONTENT_TYPE" => "application/json")
      app.call(env)
      seen.last
    end

    it "leaves the body out of router.params, in front of a mounted app" do
      app = Hanami::Middleware::BodyParser.new(endpoint, :json)
      router = Hanami::Router.new { mount app, at: "/books/:id" }

      expect(json_request(router, "/books/1?page=2")).to eq([{page: "2", id: "1"}, {title: "Body"}])
    end

    it "doesn't set router.params, without a router" do
      app = Hanami::Middleware::BodyParser.new(endpoint, :json)

      expect(json_request(app, "/books/1?page=2")).to eq([nil, {title: "Body"}])
    end
  end

  context "XML" do
    it "is successful (XML)" do
      body     = StringIO.new(%(<name>LG</name>).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/authors/23", "CONTENT_TYPE" => "application/xml", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:name=>"LG", :id=>"23"}))
      else
        expect(response.body).to eq(%({name: "LG", id: "23"}))
      end
    end

    it "is successful (XML aliased mime)" do
      body     = StringIO.new(%(<name>MGF</name>).encode(Encoding::ASCII_8BIT))
      response = @app.patch("/authors/15", "CONTENT_TYPE" => "text/xml", "rack.input" => body, lint: true)

      expect(response.status).to eq(200)

      if RUBY_VERSION < "3.4"
        expect(response.body).to eq(%({:name=>"MGF", :id=>"15"}))
      else
        expect(response.body).to eq(%({name: "MGF", id: "15"}))
      end
    end
  end
end

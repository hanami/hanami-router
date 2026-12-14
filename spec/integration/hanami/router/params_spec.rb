# frozen_string_literal: true

require "json"
require "pathname"
require "rack/builder"
require "rack/multipart"
require "hanami/middleware/body_parser"

RSpec.describe "Params" do
  subject { router }

  let(:router) do
    e = endpoint

    Hanami::Router.new do
      get "/search",  to: e
      post "/submit", to: e
      patch "/user/:id/update", to: e
    end
  end

  let(:endpoint) { ->(*) { [200, {}, ["OK"]] } }

  context "plain request" do
    it "has empty params on GET request" do
      env = Rack::MockRequest.env_for("/search")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "has empty params on POST request" do
      env = Rack::MockRequest.env_for("/submit", method: "POST")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "has empty params when the query string is missing" do
      env = Rack::MockRequest.env_for("/search")
      env.delete("QUERY_STRING")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "has symbolized path params" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
    end

    it "has symbolized params from a glob" do
      router = Hanami::Router.new { get "/files/*path", to: ->(*) { [200, {}, ["OK"]] } }
      env = Rack::MockRequest.env_for("/files/a/b")
      router.call(env)

      expect(env["router.params"]).to eq(path: "a/b")
    end

    it "gives each request its own params" do
      seen = []
      e = lambda do |env|
        seen << env["router.params"].dup
        env["router.params"][:changed] = true
        [200, {}, ["OK"]]
      end
      router = Hanami::Router.new do
        get "/search", to: e
        get "/user/:id", to: e
      end

      2.times { router.call(Rack::MockRequest.env_for("/search")) }
      2.times { router.call(Rack::MockRequest.env_for("/user/1")) }

      expect(seen).to eq([{}, {}, {id: "1"}, {id: "1"}])
    end

    it "keeps and symbolizes params set before routing" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["router.params"] = {"name" => "Hanami", nested: {"id" => "1"}}
      subject.call(env)

      expect(env["router.params"]).to eq(name: "Hanami", nested: {id: "1"}, id: "23")
    end
  end

  context "query string" do
    it "has params from GET query string" do
      env = Rack::MockRequest.env_for("/search?q=hanami")
      subject.call(env)

      expect(env["router.params"]).to eq(q: "hanami")
    end
  end

  context "form payload" do
    it "has params from POST form submission" do
      input = {"preferences" => {"language" => "Ruby", "framework" => "Hanami", "completion" => "100%"}}
      env = Rack::MockRequest.env_for("/submit", method: "POST", params: input)
      subject.call(env)

      expected = Hanami::Router::Params.deep_symbolize(input)
      expect(env["router.params"]).to eq(expected)
    end

    [
      "application/x-www-form-urlencoded",
      "application/x-www-form-urlencoded;charset=utf-8",
      "application/x-www-form-urlencoded ; charset=utf-8",
      "application/x-www-form-urlencoded, text/plain",
      "application/x-www-form-urlencoded  ",
      "application/x-www-form-urlencoded\0",
      "APPLICATION/X-WWW-FORM-URLENCODED; charset=utf-8"
    ].each do |content_type|
      it "has params from a form body with the content type #{content_type.inspect}" do
        env = Rack::MockRequest.env_for("/submit", method: "POST", input: "title=Dune", "CONTENT_TYPE" => content_type)
        subject.call(env)

        expect(env["router.params"]).to eq(title: "Dune")
        expect(Hanami::Router::Params.new(env).body).to eq(title: "Dune")
      end
    end

    [
      "application/x-www-form-urlencoded-extra",
      "application/x-www-form-urlencoded x",
      " application/x-www-form-urlencoded"
    ].each do |content_type|
      it "has no params from a body with the content type #{content_type.inspect}, which is not a form" do
        env = Rack::MockRequest.env_for("/submit", method: "POST", input: "title=Dune", "CONTENT_TYPE" => content_type)
        subject.call(env)

        expect(env["router.params"]).to eq({})
        expect(Hanami::Router::Params.new(env).body).to eq({})
      end
    end

    it "ignores missing 'rack.input'" do
      env = Rack::MockRequest.env_for("/submit", method: "POST")
      env.delete("rack.input")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "rewinds 'rack.input'" do
      input = {"foo" => 23}
      env = Rack::MockRequest.env_for("/submit", method: "POST", params: input)
      subject.call(env)

      expected = Rack::Utils.build_nested_query(input)
      expect(env["rack.input"].read).to eq(expected)
    end
  end

  context "file upload" do
    subject do
      r = router

      Rack::Builder.new do
        use Hanami::Middleware::BodyParser, :form
        run r
      end
    end

    it "handles file upload" do
      filename = "foo.xml"
      env, contents = multipart_fixture(filename)

      subject.call(env)

      uploaded_file = env["router.params"].fetch(:file)

      expect(uploaded_file.fetch(:filename)).to eq(filename)
      expect(uploaded_file.fetch(:tempfile).read).to eq(contents)
    end
  end

  context "JSON payload" do
    subject do
      r = router

      Rack::Builder.new do
        use Hanami::Middleware::BodyParser, :json
        run r
      end
    end

    # See: https://github.com/hanami/router/issues/237
    it "doesn't parse when body parser is mounted" do
      input = JSON.generate("foo" => "100% bar")
      env = Rack::MockRequest.env_for("/submit", method: "POST", params: input)
      env["CONTENT_TYPE"] = "application/json"
      subject.call(env)

      expect(env["router.params"]).to eq(foo: "100% bar")
    end

    it "keeps the path params of a mount, when the mounted router uses a body parser" do
      e = endpoint
      inner = Hanami::Router.new do
        use Hanami::Middleware::BodyParser, :json
        patch "/books/:id", to: e
      end
      outer = Hanami::Router.new { mount inner, at: "/stations/:station_id" }
      env = Rack::MockRequest.env_for("/stations/5/books/1?page=2", method: "PATCH", input: %({"title":"Body"}), "CONTENT_TYPE" => "application/json")
      outer.call(env)

      expect(env["router.params"]).to eq(station_id: "5", page: "2", title: "Body", id: "1")
      expect(env["router.params"]).to eq(Hanami::Router::Params.new(env).to_h)
    end
  end

  context "JSON payload without body parser" do
    # See: https://github.com/hanami/router/issues/237
    it "doesn't merge a JSON body into params" do
      env = Rack::MockRequest.env_for(
        "/submit?from=ui",
        method: "POST",
        input: JSON.generate("foo" => "bar"),
        "CONTENT_TYPE" => "application/json"
      )
      subject.call(env)

      expect(env["router.params"]).to eq(from: "ui")
    end

    it "has only the path params, in a new hash, for a JSON body without a query string" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH", input: %({"foo":"bar"}), "CONTENT_TYPE" => "application/json")
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
      expect(env["router.params"]).not_to equal(env["router.path_params"])
    end
  end

  # The router does not parse a multipart body while routing, on purpose. Parsing it reads the
  # whole body and writes any files to disk, and this is too much work to do for every request
  # before an endpoint even runs. An endpoint that needs the body can parse it itself, such as with
  # Hanami::Router::Params, or a body parser middleware can parse it first.
  context "multipart payload without body parser" do
    # See: https://github.com/hanami/router/issues/296
    it "doesn't merge a multipart body into params" do
      env, _contents = multipart_fixture("foo.xml")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "doesn't parse a multipart body, but leaves it for the endpoint to parse" do
      parsed_before_endpoint = nil
      body_params = nil
      router = Hanami::Router.new do
        patch "/user/:id/update", to: ->(env) {
          parsed_before_endpoint = env.key?("rack.request.form_hash") || env["rack.input"].pos != 0
          body_params = Hanami::Router::Params.new(env).body
          [200, {}, ["OK"]]
        }
      end
      data = Rack::Multipart.build_multipart("title" => "Body", "file" => Rack::Multipart::UploadedFile.new(fixture_path("foo.xml")))
      env = Rack::MockRequest.env_for(
        "/user/23/update?title=Query",
        method: "PATCH",
        input: data,
        "CONTENT_TYPE" => "multipart/form-data; boundary=#{Rack::Multipart::MULTIPART_BOUNDARY}",
        "CONTENT_LENGTH" => data.bytesize.to_s
      )
      router.call(env)

      expect(env["router.params"]).to eq(title: "Query", id: "23")
      expect(parsed_before_endpoint).to be(false)
      expect(body_params[:title]).to eq("Body")
      expect(body_params[:file][:filename]).to eq("foo.xml")
    end
  end

  # The router leaves out a part it cannot parse, rather than raise an error before the endpoint
  # runs. The endpoint can then parse that part itself and decide how to respond.
  context "unparseable query string" do
    it "leaves out a query string with conflicting param types" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["QUERY_STRING"] = "a=1&a[b]=2"
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
    end

    it "leaves out a query string with invalid percent-encoding" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["QUERY_STRING"] = "q=%zz"
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
    end

    it "leaves out a query string with params nested too deep" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["QUERY_STRING"] = "#{"a" + "[a]" * 200}=1"
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
    end

    it "leaves out a query string with a key that is not valid UTF-8" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["QUERY_STRING"] = "%ff=1"
      subject.call(env)

      expect(env["router.params"]).to eq(id: "23")
    end

    it "keeps the form body" do
      env = Rack::MockRequest.env_for("/submit", method: "POST", params: {name: "Hanami"})
      env["QUERY_STRING"] = "a=1&a[b]=2"
      subject.call(env)

      expect(env["router.params"]).to eq(name: "Hanami")
    end

    it "keeps the form body and path params when a query key is not valid UTF-8" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH", params: {name: "Hanami"})
      env["QUERY_STRING"] = "%ff=1"
      subject.call(env)

      expect(env["router.params"]).to eq(name: "Hanami", id: "23")
    end

    it "keeps params set before routing" do
      env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH")
      env["router.params"] = {"name" => "Hanami"}
      env["QUERY_STRING"] = "%ff=1"
      subject.call(env)

      expect(env["router.params"]).to eq(name: "Hanami", id: "23")
    end
  end

  context "unparseable form body" do
    def form_env(body, path: "/submit")
      Rack::MockRequest.env_for(
        path,
        method: "POST",
        input: body,
        "CONTENT_TYPE" => "application/x-www-form-urlencoded"
      )
    end

    it "leaves out a form body with conflicting param types" do
      env = form_env("a=1&a[b]=2")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "leaves out a form body with a key that is not valid UTF-8" do
      env = form_env("%ff=1")
      subject.call(env)

      expect(env["router.params"]).to eq({})
    end

    it "keeps the query string" do
      env = form_env("q=%zz", path: "/submit?from=ui")
      subject.call(env)

      expect(env["router.params"]).to eq(from: "ui")
    end

    it "leaves 'rack.input' readable" do
      env = form_env("q=%zz")
      subject.call(env)

      expect(env["rack.input"].read).to eq("q=%zz")
    end
  end

  context "priority" do
    it "gives first level priority to path variables" do
      expected = "23"
      env = Rack::MockRequest.env_for("/user/#{expected}/update?id=1", method: "PATCH", params: {id: 2})
      subject.call(env)

      expect(env["router.params"]).to eq(id: expected)
    end

    it "gives second level priority to form body params" do
      env = Rack::MockRequest.env_for("/submit?id=23&page=2", method: "POST", params: {id: "2"})
      subject.call(env)

      expect(env["router.params"]).to eq(id: "2", page: "2")
    end

    it "gives params set before routing the lowest priority" do
      env = Rack::MockRequest.env_for("/user/23/update?title=Query&page=2", method: "PATCH", params: {page: "3"})
      env["router.params"] = {"title" => "Earlier", "page" => "1", "id" => "2", "draft" => "true"}
      subject.call(env)

      expect(env["router.params"]).to eq(title: "Query", page: "3", id: "23", draft: "true")
    end

    it "gives the same params as Hanami::Router::Params#to_h" do
      results = []
      router = Hanami::Router.new do
        use Hanami::Middleware::BodyParser, :json
        patch "/user/:id/update", to: ->(env) {
          results << [env["router.params"], Hanami::Router::Params.new(env).to_h]
          [200, {}, ["OK"]]
        }
      end

      router.call(Rack::MockRequest.env_for("/user/23/update?title=Query&page=2&id=1", method: "PATCH", params: {title: "Form", id: "2"}))
      router.call(
        Rack::MockRequest.env_for(
          "/user/23/update?title=Query&page=2&id=1",
          method: "PATCH",
          input: %({"title":"JSON","id":"2"}),
          "CONTENT_TYPE" => "application/json"
        )
      )

      expect(results.length).to eq(2)
      results.each do |router_params, params_to_h|
        expect(router_params).to eq(params_to_h)
      end
      expect(results.map { |router_params, _| router_params[:title] }).to eq(%w[Form JSON])
    end

    it "gives the path params of a mount priority over query string and body params" do
      seen = []
      inner = Hanami::Router.new do
        patch "/books/:id", to: ->(env) {
          seen << [env["router.params"], Hanami::Router::Params.new(env).to_h]
          [200, {}, ["OK"]]
        }
      end
      outer = Hanami::Router.new { mount inner, at: "/stations/:station_id" }
      env = Rack::MockRequest.env_for("/stations/5/books/1?station_id=9&page=2", method: "PATCH", params: {station_id: "8", title: "Body"})
      outer.call(env)
      router_params, params_to_h = seen.last

      expect(router_params).to eq(station_id: "5", page: "2", title: "Body", id: "1")
      expect(router_params).to eq(params_to_h)
    end

    # For performance: with no query string or body, the router takes a faster path to build
    # router.params. It must give the same result as the full path and Params#to_h, including for
    # any path params already in router.path_params.
    it "includes path params set before routing, when there is no query string or body" do
      router = Hanami::Router.new { get "/books/:id", to: ->(*) { [200, {}, ["OK"]] } }
      env = Rack::MockRequest.env_for("/books/1")
      env["router.path_params"] = {station_id: "5"}
      router.call(env)

      expect(env["router.params"]).to eq(station_id: "5", id: "1")
      expect(env["router.params"]).to eq(Hanami::Router::Params.new(env).to_h)
      expect(env["router.params"]).not_to equal(env["router.path_params"])
    end

    it "includes path params set before routing, for a route without path params" do
      router = Hanami::Router.new { get "/books", to: ->(*) { [200, {}, ["OK"]] } }
      env = Rack::MockRequest.env_for("/books")
      env["router.path_params"] = {station_id: "5"}
      router.call(env)

      expect(env["router.params"]).to eq(station_id: "5")
      expect(env["router.params"]).not_to equal(env["router.path_params"])
    end

    it "gives a parsed body priority over query string params, without a body parser, and does not change it" do
      env = Rack::MockRequest.env_for("/user/23/update?title=Query&page=2", method: "PATCH", "CONTENT_TYPE" => "application/json")
      env["router.parsed_body"] = {"title" => "Body"}
      subject.call(env)

      expect(env["router.params"]).to eq(title: "Body", page: "2", id: "23")
      expect(env["router.parsed_body"]).to eq("title" => "Body")
    end

    it "gives a parsed body with symbol keys priority over query string params, without a body parser" do
      env = Rack::MockRequest.env_for("/user/23/update?title=Query&page=2", method: "PATCH", "CONTENT_TYPE" => "application/json")
      env["router.parsed_body"] = {title: "Body"}
      subject.call(env)

      expect(env["router.params"]).to eq(title: "Body", page: "2", id: "23")
      expect(env["router.params"]).to eq(Hanami::Router::Params.new(env).to_h)
    end

    it "gives a parsed body that is not a Hash priority over the _ query string param, without a body parser" do
      env = Rack::MockRequest.env_for("/user/23/update?_=Query&page=2", method: "PATCH", "CONTENT_TYPE" => "application/json")
      env["router.parsed_body"] = ["Body"]
      subject.call(env)

      expect(env["router.params"]).to eq(_: ["Body"], page: "2", id: "23")
      expect(env["router.params"]).to eq(Hanami::Router::Params.new(env).to_h)
    end

    # The body parser only parses the body, into router.parsed_body. The router merges it into
    # router.params, after any params set before the body parser and the query string.
    context "with a body parser in front of the router" do
      def call_with_body_parser(parser, path, input, content_type: "application/json", before: nil)
        app = Hanami::Middleware::BodyParser.new(router, [parser])
        env = Rack::MockRequest.env_for(path, method: "PATCH", input:, "CONTENT_TYPE" => content_type)
        env["router.params"] = before if before
        app.call(env)
        env["router.params"]
      end

      it "gives params set before the body parser the lowest priority" do
        params = call_with_body_parser(:json, "/user/23/update?title=Query&page=2", %({"title":"Body"}), before: {title: "Earlier", page: "1", draft: "1"})

        expect(params).to eq(title: "Body", page: "2", draft: "1", id: "23")
      end

      it "gives body params priority over query string params, for a body with nested params" do
        params = call_with_body_parser(:json, "/user/23/update?book[title]=Query&book[year]=1965", %({"book":{"title":"Body"}}))

        expect(params).to eq(book: {title: "Body"}, id: "23")
      end

      it "gives body params priority over query string params, for a parser that gives symbol keys" do
        parser = Class.new(Hanami::Middleware::BodyParser::Parser) do
          def self.media_types = ["application/x-symbols"]

          def parse(body, *) = {title: body}
        end
        params = call_with_body_parser(parser, "/user/23/update?title=Query&page=2", "Body", content_type: "application/x-symbols")

        expect(params).to eq(title: "Body", page: "2", id: "23")
      end

      it "gives a body that is not a Hash priority over only the _ query string param" do
        params = call_with_body_parser(:json, "/user/23/update?_=Query&page=2", %(["Body"]))

        expect(params).to eq(_: ["Body"], page: "2", id: "23")
      end

      it "leaves out a query string with a key that is not valid UTF-8, and keeps the body params" do
        params = call_with_body_parser(:json, "/user/23/update?%ff=1&title=Query", %({"title":"Body","page":"2"}))

        expect(params).to eq(title: "Body", page: "2", id: "23")
      end

      it "gives path params priority over body and query string params in a mounted router" do
        seen = []
        inner = Hanami::Router.new do
          patch "/books/:id", to: ->(env) {
            seen << [env["router.params"], Hanami::Router::Params.new(env).to_h]
            [200, {}, ["OK"]]
          }
        end
        outer = Hanami::Router.new { mount inner, at: "/stations/:station_id" }
        app = Hanami::Middleware::BodyParser.new(outer, :json)
        env = Rack::MockRequest.env_for(
          "/stations/5/books/1?title=Query&page=2&station_id=9",
          method: "PATCH",
          input: %({"title":"Body","station_id":"8"}),
          "CONTENT_TYPE" => "application/json"
        )
        app.call(env)
        router_params, params_to_h = seen.last

        expect(router_params).to eq(title: "Body", station_id: "5", page: "2", id: "1")
        expect(router_params).to eq(params_to_h)
      end
    end

    it "does not let a nil path param from an optional segment override a query string param" do
      router = Hanami::Router.new { get "/books/:id(.:format)", to: ->(*) { [200, {}, ["OK"]] } }
      env = Rack::MockRequest.env_for("/books/1?format=pdf")
      router.call(env)

      expect(env["router.params"]).to eq(format: "pdf", id: "1")
    end

    # When a key is not valid UTF-8, the router merges the params from each source on its own,
    # leaving out the source with the bad key. This must keep the same priority.
    context "when the params from one source are left out" do
      it "gives path params priority over the form body" do
        env = Rack::MockRequest.env_for("/user/23/update", method: "PATCH", params: {id: "2", title: "Dune"})
        env["QUERY_STRING"] = "%ff=1"
        subject.call(env)

        expect(env["router.params"]).to eq(id: "23", title: "Dune")
      end

      it "gives query string params priority over params set before routing" do
        env = Rack::MockRequest.env_for(
          "/user/23/update?title=Query",
          method: "PATCH",
          input: "%ff=1",
          "CONTENT_TYPE" => "application/x-www-form-urlencoded"
        )
        env["router.params"] = {"title" => "Earlier", "page" => "1", "id" => "2"}
        subject.call(env)

        expect(env["router.params"]).to eq(title: "Query", page: "1", id: "23")
      end

      it "gives form body params priority over query string params" do
        env = Rack::MockRequest.env_for("/user/23/update?title=Query&page=2", method: "PATCH", params: {title: "Body"})
        env["router.params"] = {"\xFF" => "1"}
        subject.call(env)

        expect(env["router.params"]).to eq(title: "Body", page: "2", id: "23")
      end
    end
  end

  private

  def multipart_fixture(filename, boundary = Rack::Multipart::MULTIPART_BOUNDARY)
    path = fixture_path(filename)
    file = Rack::Multipart::UploadedFile.new(path)
    data = Rack::Multipart.build_multipart("file" => file)

    env = Rack::MockRequest.env_for(
      "/submit",
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{boundary}",
      "CONTENT_LENGTH" => data.length.to_s,
      method: "POST",
      :input => StringIO.new(data)
    )

    [env, File.binread(path)]
  end

  def fixture_path(name)
    Pathname.new(Dir.pwd).join("spec", "support", "fixtures", name).realpath
  end
end

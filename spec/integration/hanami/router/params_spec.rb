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
  end

  context "multipart payload without body parser" do
    # See: https://github.com/hanami/router/issues/296
    it "doesn't merge a multipart body into params" do
      env, _contents = multipart_fixture("foo.xml")
      subject.call(env)

      expect(env["router.params"]).to eq({})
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

    it "gives second level priority to query string variables" do
      expected = "23"
      env = Rack::MockRequest.env_for("/submit?id=#{expected}", method: "POST", params: {id: 2})
      subject.call(env)

      expect(env["router.params"]).to eq(id: expected)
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

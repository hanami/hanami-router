# frozen_string_literal: true

# GHSA-3rqp-v47r-m76g
#
# Each example here is a request that once reached a route without the middleware of the route's
# scope. The examples check only what a client and the app can see: the status, and which
# middleware ran before the endpoint.

require "rack/files"

RSpec.describe "Scoped middleware security" do
  include RSpec::Support::MiddlewareChains

  describe "percent-encoded paths and mount boundaries" do
    # Each endpoint responds with the name of the scope it belongs to.
    let(:routes) do
      ep = method(:endpoint)
      files = Rack::Files.new(__dir__)
      file_server = ->(env) { files.call(env).tap { |res| res[2] = ["private chain=#{env["test.chain"].join(",")}"] if res[0] == 200 } }

      proc do
        scope "admin" do
          get "/dashboard", to: ep.("admin")
          get "/users/:id", to: ep.("admin")
          get "/files/*path", to: ep.("admin")
          mount ep.("admin/panel"), at: "/panel"
        end

        scope("stations/:id") { mount ep.("stations/:id"), at: "/panel" }
        scope("private") { mount file_server, at: "/" }
        scope("api") { scope("v1") { mount ep.("api/v1"), at: "/" } }
        scope("a b") { mount ep.("a b"), at: "/" }
        scope("café") { mount ep.("café"), at: "/" }

        mount ep.("sidekiq"), at: "/sidekiq"
      end
    end

    let(:scopes) { %w[/admin /admin/panel /stations/:id /private /api /api/v1 /a\ b /café /sidekiq] }

    # Each scope's middleware denies the request, and responds with the scope's name. The mapping is
    # not cumulative, so the deepest scope's middleware responds.
    let(:app) do
      Hanami::Middleware::App.new(Hanami::Router.new(&routes), scopes.to_h { |scope| [scope, deny(scope)] }.merge("/" => []))
    end

    # The name of the scope whose middleware denied the request, or nil if none did.
    def denied_by(path)
      status, body = call(app, path)
      body[/\ADENIED (.*) chain=/, 1] if status == 401
    end

    it "runs a scope's middleware for its mount, with encoded characters in the path" do
      expect(denied_by("/admin/panel/users")).to eq "/admin/panel"
      expect(denied_by("/%61dmin/panel/users")).to eq "/admin/panel"
      expect(denied_by("/%61dmin/p%61nel/users")).to eq "/admin/panel"
    end

    it "runs a scope's middleware for its globbed route, with encoded characters in the path" do
      expect(denied_by("/admin/files/backup.sql")).to eq "/admin"
      expect(denied_by("/%61dmin/files/backup.sql")).to eq "/admin"
    end

    it "runs a variable scope's middleware, with encoded characters in the path" do
      expect(denied_by("/stations/42/panel/x")).to eq "/stations/:id"
      expect(denied_by("/st%61tions/42/panel/x")).to eq "/stations/:id"
      expect(denied_by("/stations/a%2Fb/panel/x")).to eq "/stations/:id"
    end

    it "runs a nested scope's middleware, and scopes with spaces and non-ASCII characters, with encoded characters in the path" do
      expect(denied_by("/%61pi/v%31/x")).to eq "/api/v1"
      expect(denied_by("/a%20b/x")).to eq "/a b"
      expect(denied_by("/a+b/x")).to eq "/a b"
      expect(denied_by("/caf%C3%A9/x")).to eq "/café"
    end

    it "runs the middleware for a top-level mount, with encoded characters in the path" do
      expect(denied_by("/sidekiq/x")).to eq "/sidekiq"
      expect(denied_by("/s%69dekiq/x")).to eq "/sidekiq"
    end

    it "does not serve files from a scoped mount through an encoded slash" do
      file = File.basename(__FILE__)

      expect(denied_by("/private/#{file}")).to eq "/private"
      expect(call(app, "/private%2F#{file}").first).to eq 404
      expect(call(app, "/private%2f#{file}").first).to eq 404
    end

    it "runs the middleware of the endpoint's scope for every path variant that reaches a route" do
      tagged = build(scopes.to_h { |scope| [scope, tag(scope)] }.merge("/" => []), &routes)
      file = File.basename(__FILE__)

      reachable = [
        "/admin/dashboard", "/admin/users/%31", "/%61dmin/files/x", "/%61%64%6d%69%6e/files/x",
        "/admin/%66iles/x", "/admin/files/x%2Fx", "/admin/panel", "/admin/panel/",
        "/%61dmin/panel/x", "/admin/%70%61%6e%65%6c/x", "/admin/panel/x%2fx",
        "/stations/42/panel/x", "/%73tations/42/panel/x", "/stations/%34%32/panel/x", "/stations/42/%70anel/x",
        "/private/#{file}", "/priv%61te/#{file}",
        "/api/v1", "/%61pi/v1/x", "/api/%76%31/x",
        "/a b/x", "/%61 b/x", "/a+b/x", "/a%20b/x", "/caf%C3%A9/x",
        "/sidekiq", "/%73idekiq/x", "/%73%69%64%65%6b%69%71", "/sidekiq/x.json"
      ]
      unreachable = [
        "/admin/panelx", "/stations/42/panelx", "/api/v1x", "/sidekiqx", "/sidekiq%2Fx", "/private%2F#{file}"
      ]

      reachable.each do |path|
        status, body = call(tagged, path)
        owner, chain = body.match(/\A(.*) chain=(.*)\z/)&.captures

        expect(status).to eq(200), "expected #{path} to reach a route, got #{status}"
        expect(chain.split(",").last).to eq("/#{owner}"), "expected #{path} to run the #{owner.inspect} chain, got #{body}"
      end

      unreachable.each do |path|
        expect(call(tagged, path).first).to eq(404), "expected #{path} not to reach a route"
      end
    end
  end

  describe "scopes that compete for a request" do
    it "runs a variable scope's middleware for its route, when a fixed scope also matches the path" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/api" => tag("/api"), "/:locale" => deny("/:locale")}) do
        scope("api") { get "/x", to: ep.("API") }
        scope(":locale") { get "/admin", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "HEAD")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs a variable scope's middleware for its mount, when a fixed scope also matches the path" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/api" => tag("/api"), "/:locale" => deny("/:locale")}) do
        scope("api") { get "/x", to: ep.("API") }
        scope(":locale") { mount ep.("PRIVATE"), at: "/" }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "POST")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs a variable scope's middleware when a fixed scope's path is a dead end" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/api/x" => tag("/api/x"), "/:locale" => deny("/:locale")}) do
        scope("api/x") { get "/", to: ep.("API_X") }
        scope(":locale") { get "/y", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/y")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API_X chain=/,/api/x"]
    end

    describe "mounts and globs in sibling scopes" do
      let(:stacks) { {"/" => tag("/"), "/:locale" => deny("/:locale"), "/public" => tag("/public")} }

      it "runs the variable scope's middleware when its mount, defined first, serves the fixed scope's path" do
        ep = method(:endpoint)
        app = build(stacks) do
          scope(":locale") { mount ep.("PRIVATE"), at: "/" }
          scope("public") { mount ep.("PUBLIC"), at: "/" }
        end

        expect(call(app, "/public/x")).to eq [401, "DENIED /:locale chain=/"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end

      it "runs the variable scope's middleware when its glob, defined first, serves the fixed scope's path" do
        ep = method(:endpoint)
        app = build(stacks) do
          scope(":locale") { get "/*rest", to: ep.("PRIVATE") }
          scope("public") { get "/*rest", to: ep.("PUBLIC") }
        end

        expect(call(app, "/public/x")).to eq [401, "DENIED /:locale chain=/"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end
    end

    describe "sibling variable scopes" do
      # `use` inside `resources :books` is keyed at "/books/:book_id", and `use` inside its
      # `member` block at "/books/:id".
      let(:member) { {"/books/:id" => tag("/books/:id")} }
      let(:resources) { {"/books/:book_id" => deny("/books/:book_id")} }

      let(:routes) do
        ep = method(:endpoint)
        proc do
          scope("books") do
            get "/:id", to: ep.("SHOW")
            scope(":id") { post "/publish", to: ep.("PUBLISH") }
            scope(":book_id") { get "/reviews", to: ep.("REVIEWS") }
            get "/:id/files/*path", to: ep.("FILES")
          end
        end
      end

      {"member scope first" => %i[member resources], "resources scope first" => %i[resources member]}.each do |label, order|
        it "runs the middleware of the scope with the route's variable name (#{label})" do
          app = build({"/" => tag("/")}.merge(*order.map { |name| public_send(name) }), &routes)

          expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books/:book_id chain=/"]
          expect(call(app, "/books/1/publish", method: "POST")).to eq [200, "PUBLISH chain=/,/books/:id"]
          expect(call(app, "/books/1")).to eq [200, "SHOW chain=/,/books/:id"]
          expect(call(app, "/books/1/files/x")).to eq [200, "FILES chain=/,/books/:id"]
        end
      end

      {"locale scope first" => %w[/:locale /:org/settings], "org scope first" => %w[/:org/settings /:locale]}.each do |label, order|
        it "runs a deeper sibling scope's middleware for its route (#{label})" do
          ep = method(:endpoint)
          stacks = {"/:locale" => tag("/:locale"), "/:org/settings" => deny("/:org/settings")}
          app = build({"/" => tag("/")}.merge(stacks.slice(*order))) do
            scope(":locale") { get "/home", to: ep.("HOME") }
            scope(":org") { scope("settings") { get "/secret", to: ep.("SECRET") } }
          end

          expect(call(app, "/acme/settings/secret")).to eq [401, "DENIED /:org/settings chain=/"]
          expect(call(app, "/en/home")).to eq [200, "HOME chain=/,/:locale"]
        end

        it "runs a variable scope's middleware for its route, when a deeper sibling scope also matches the path (#{label})" do
          ep = method(:endpoint)
          stacks = {"/:locale" => deny("/:locale"), "/:org/settings" => tag("/:org/settings")}
          app = build({"/" => tag("/")}.merge(stacks.slice(*order))) do
            scope(":locale") do
              get "/settings", to: ep.("LOCALE_SETTINGS")
              get "/settings/billing", to: ep.("LOCALE_BILLING")
              mount ep.("LOCALE_MOUNT"), at: "/settings/app"
            end
            scope(":org") { scope("settings") { get "/members", to: ep.("MEMBERS") } }
          end

          expect(call(app, "/en/settings")).to eq [401, "DENIED /:locale chain=/"]
          expect(call(app, "/en/settings/billing")).to eq [401, "DENIED /:locale chain=/"]
          expect(call(app, "/en/settings/app/x")).to eq [401, "DENIED /:locale chain=/"]
          expect(call(app, "/acme/settings/members")).to eq [200, "MEMBERS chain=/,/:org/settings"]
        end
      end
    end

    it "runs an optional variable scope's middleware for its route, when a fixed scope also matches the path" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/api" => tag("/api"), "/(:locale)" => deny("/(:locale)")}) do
        scope("api") { get "/x", to: ep.("API") }
        scope("(:locale)") { get "/admin", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /(:locale) chain=/"]
      expect(call(app, "/en/admin")).to eq [401, "DENIED /(:locale) chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs a resources block's middleware for a member route, when a fixed scope matches its id" do
      # resources :books do use Deny end, with `use` also in a "/books/new" scope.
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/books/:book_id" => deny("/books/:book_id"), "/books/new" => tag("/books/new")}) do
        get "/books/new", to: ep.("NEW")
        get "/books/:id/edit", to: ep.("EDIT")
      end

      expect(call(app, "/books/new/edit")).to eq [401, "DENIED /books/:book_id chain=/"]
      expect(call(app, "/books/new")).to eq [200, "NEW chain=/,/books/new"]
    end

    it "runs the middleware of the endpoint's scope, or a scope inside it, for every path" do
      ep = method(:endpoint)
      stacks = {
        "/" => tag("/"), "/api" => tag("/api"), "/:locale" => tag("/:locale"), "/public" => tag("/public"),
        "/books/:id" => tag("/books/:id"), "/books/:book_id" => tag("/books/:book_id")
      }
      app = build(stacks) do
        scope("api") { get "/books", to: ep.("/api"); get "/books/:id", to: ep.("/api") }
        scope(":locale") do
          get "/about", to: ep.("/:locale")
          get "/posts/:id", to: ep.("/:locale")
          get "/files/*path", to: ep.("/:locale")
          mount ep.("/:locale"), at: "/admin"
        end
        scope("public") { mount ep.("/public"), at: "/" }
        scope("books") do
          scope(":id") { get "/publish", to: ep.("/books/:id") }
          scope(":book_id") { get "/reviews", to: ep.("/books/:book_id") }
        end
        get "/*rest", to: ep.("/")
      end

      prefixes = %w[api %61pi en public p%75blic admin books]
      suffixes = %w[books books/1 about posts/1 files/x admin admin/x x 1/publish 1/reviews]

      # Every path reaches a route, at least the root glob.
      prefixes.product(suffixes).each do |prefix, suffix|
        path = "/#{prefix}/#{suffix}"
        status, body = call(app, path)
        expect(status).to eq(200), "expected #{path} to reach a route, got #{status}"

        # The endpoint is named after its scope. The root glob can run a deeper scope's chain, which
        # includes the root scope's middleware.
        owner_scope, chain = body.match(/\A(.*) chain=(.*)\z/).captures
        deepest = chain.split(",").last
        expect(deepest == owner_scope || deepest.start_with?(owner_scope.end_with?("/") ? owner_scope : "#{owner_scope}/"))
          .to be(true), "#{path} called the #{owner_scope.inspect} endpoint after the #{chain.inspect} chain"
      end
    end
  end

  describe "method override" do
    it "runs the overridden route's middleware when a method override form moves the request into another scope" do
      ep = method(:endpoint)
      app = build({"/" => tag("/") + method_override, "/api" => tag("/api"), "/:locale" => deny("/:locale")}) do
        scope("api") { post "/admin", to: ep.("API_POST") }
        scope(":locale") do
          get "/admin", to: ep.("PRIVATE")
          delete "/admin", to: ep.("PRIVATE_DELETE")
        end
      end

      expect(override(app, "/api/admin", "GET")).to eq [401, "DENIED /:locale chain=/"]
      expect(override(app, "/api/admin", "DELETE")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "POST")).to eq [200, "API_POST chain=/,/api"]
    end
  end
end

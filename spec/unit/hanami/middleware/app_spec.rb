# frozen_string_literal: true

require "hanami/middleware/app"
require "rack/mock"

RSpec.describe Hanami::Middleware::App do
  include RSpec::Support::MiddlewareChains

  subject { described_class.new(app, mapping) }

  let(:app) { Hanami::Router.new { root { "OK" } } }
  let(:mapping) { {"/" => [], "/admin" => [[authentication, ["arg"], {kwarg: "kwarg"}, nil]]} }
  let(:authentication) do
    Class.new do
      def self.inspect
        "<Middleware::Auth>"
      end

      def initialize(app, arg, kwarg:)
        @app = app
        @arg = arg
        @kwarg = kwarg
      end

      def call(env)
        env["AUTH_USER_ID"] = user_id = "23 #{@arg} #{@kwarg}"
        status, headers, body = @app.call(env)
        headers["X-Auth-User-ID"] = user_id

        [status, headers, body]
      end
    end
  end

  describe "#initialize" do
    it "returns a #{described_class} instance" do
      expect(subject).to be_kind_of(described_class)
    end

    it "builds each scope's middleware once, when scopes compete" do
      counts = Hash.new(0)
      counted = lambda do |name|
        middleware = Class.new do
          define_method(:initialize) { |app| (@app = app) && counts[name] += 1 }
          define_method(:call) { |env| @app.call(env) }
        end
        [[middleware, [], {}, nil]]
      end
      ep = method(:endpoint)
      app = build({"/" => counted.("/"), "/api" => counted.("/api"), "/:locale" => counted.("/:locale")}) do
        scope("api") { get "/x", to: ep.("API") }
      end
      call(app, "/api/x")

      # The root middleware is in each scope's stack, as Hanami builds it.
      expect(counts).to eq("/" => 3, "/api" => 1, "/:locale" => 1)
    end

    it "builds the app for scope paths that are not valid route patterns" do
      expect { described_class.new(app, {"/" => [], "/foo(" => [], "/a*" => []}) }.not_to raise_error
    end
  end

  describe "#call" do
    it "bypasses middleware when not used by given path" do
      env = Rack::MockRequest.env_for("/")
      _, headers, _ = subject.call(env)

      expect(headers).to_not have_key("X-Auth-User-ID")
    end

    it "invokes middleware when used by given path" do
      env = Rack::MockRequest.env_for("/admin")
      _, headers, _ = subject.call(env)

      expect(headers["X-Auth-User-ID"]).to eq "23 arg kwarg"
    end

    context "with scopes that do not compete for a request" do
      it "runs a resources block's middleware for its routes, as Hanami builds it" do
        # resources :books do use Deny; resources :reviews end: Hanami adds the member routes at
        # /books/:id, and the middleware at /books/:book_id.
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/books/:book_id" => deny("/books/:book_id")}) do
          get "/books", to: ep.("INDEX")
          get "/books/new", to: ep.("NEW")
          get "/books/:id", to: ep.("SHOW")
          patch "/books/:id", to: ep.("UPDATE")
          delete "/books/:id", to: ep.("DESTROY")
          get "/books/:id/edit", to: ep.("EDIT")
          get "/books/:book_id/reviews", to: ep.("REVIEWS")
        end

        expect(call(app, "/books")).to eq [200, "INDEX chain=/"]
        expect(call(app, "/books/new")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1", method: "PATCH")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1", method: "DELETE")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1/edit")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books/:book_id chain=/"]
      end

      it "runs a member block's middleware for nested routes too, as Hanami builds it" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/books/:id" => deny("/books/:id")}) do
          get "/books/:id", to: ep.("SHOW")
          get "/books/:book_id/reviews", to: ep.("REVIEWS")
        end

        expect(call(app, "/books/1")).to eq [401, "DENIED /books/:id chain=/"]
        expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books/:id chain=/"]
      end

      it "keeps method override forms working with a variable scope" do
        ep = method(:endpoint)
        app = build({"/" => tag("/") + method_override, "/:locale" => tag("/:locale")}) do
          delete "/session", to: ep.("LOGOUT")
          patch "/books/:id", to: ep.("UPDATE")
          scope(":locale") { get "/about", to: ep.("ABOUT") }
        end

        expect(override(app, "/session", "DELETE")).to eq [200, "LOGOUT chain=/,/:locale"]
        expect(override(app, "/books/1", "PATCH")).to eq [200, "UPDATE chain=/,/:locale"]
      end

      it "runs an optional variable scope's middleware" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/(:locale)" => tag("/(:locale)"), "/(:locale)/admin" => deny("/(:locale)/admin")}) do
          scope("(:locale)") do
            get "/home", to: ep.("HOME")
            scope("admin") { get "/secret", to: ep.("SECRET") }
          end
        end

        expect(call(app, "/en/home")).to eq [200, "HOME chain=/,/(:locale)"]
        expect(call(app, "/en/admin/secret")).to eq [401, "DENIED /(:locale)/admin chain=/,/(:locale)"]
      end

      it "runs a variable scope's middleware for mounts and globs below it" do
        ep = method(:endpoint)
        stacks = {"/" => tag("/"), "/:locale" => tag("/:locale"), "/:locale/admin" => deny("/:locale/admin")}
        denied = [401, "DENIED /:locale/admin chain=/,/:locale"]

        expect(call(build(stacks) { mount ep.("ORG"), at: "/:org" }, "/en/admin/x")).to eq denied
        expect(call(build(stacks) { mount ep.("FOO"), at: "/foo" }, "/foo/admin/x")).to eq denied
        expect(call(build(stacks) { get "/:org/*rest", to: ep.("ORG_GLOB") }, "/en/admin/x")).to eq denied
        expect(call(build(stacks) { mount ep.("ROOT"), at: "/" }, "/en/admin/x")).to eq denied
      end

      it "runs the middleware for route segments with more than a variable" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/:locale" => deny("/:locale")}) do
          get "/:locale.:format/x", to: ep.("FORMAT")
          get "/:locale-x/y", to: ep.("DASH")
        end

        expect(call(app, "/en.json/x")).to eq [401, "DENIED /:locale chain=/"]
        expect(call(app, "/en-x/y")).to eq [401, "DENIED /:locale chain=/"]
      end

      it "runs the path's middleware for a route with an optional segment" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/admin" => tag("/admin"), "/admin/users" => deny("/admin/users")}) do
          scope("admin") { get "/users(.:format)", to: ep.("USERS") }
        end

        expect(call(app, "/admin/users")).to eq [401, "DENIED /admin/users chain=/,/admin"]
        expect(call(app, "/admin/users.json")).to eq [200, "USERS chain=/,/admin"]
      end

      it "runs a deeper scope's middleware for a mount below its path" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/admin" => tag("/admin"), "/admin/panel" => deny("/admin/panel")}) do
          scope("admin") { mount ep.("ADMIN"), at: "/" }
        end

        expect(call(app, "/admin/x")).to eq [200, "ADMIN chain=/,/admin"]
        expect(call(app, "/admin/panel/x")).to eq [401, "DENIED /admin/panel chain=/,/admin"]
        expect(call(app, "/admin/p%61nel/x")).to eq [401, "DENIED /admin/panel chain=/,/admin"]
      end

      it "runs the deepest scope that matches the request path" do
        ep = method(:endpoint)
        stacks = {
          "/" => tag("/"), "/admin" => tag("/admin"), "/admin/panel" => tag("/admin/panel"),
          "/books/:book_id" => tag("/books/:book_id")
        }
        app = build(stacks) do
          scope("admin") { get "/x", to: ep.("ADMIN"); mount ep.("PANEL"), at: "/panel" }
          get "/books/:id", to: ep.("SHOW")
          get "/books/:book_id/reviews", to: ep.("REVIEWS")
          get "/*rest", to: ep.("ALL")
        end

        {
          "/" => "ALL chain=/",
          "/x" => "ALL chain=/",
          "/admin" => "ALL chain=/,/admin",
          "/admin/x" => "ADMIN chain=/,/admin",
          "/%61dmin/x" => "ALL chain=/,/admin",
          "/admin/panel" => "PANEL chain=/,/admin,/admin/panel",
          "/admin/panel/y" => "PANEL chain=/,/admin,/admin/panel",
          "/books" => "ALL chain=/",
          "/books/1" => "SHOW chain=/,/books/:book_id",
          "/books/1/reviews" => "REVIEWS chain=/,/books/:book_id",
          "/en/x" => "ALL chain=/"
        }.each do |path, body|
          expect(call(app, path)).to eq([200, body]), "for #{path}"
        end
      end
    end

    context "with scopes that compete for a request" do
      it "runs the middleware of the route's scope for routes with other methods" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/:locale" => tag("/:locale"), "/api" => tag("/api")}) do
          scope("api") { get "/x", to: ep.("API") }
          scope(":locale") { post "/admin", to: ep.("PRIVATE") }
        end

        expect(call(app, "/api/admin", method: "POST")).to eq [200, "PRIVATE chain=/,/:locale"]
        expect(call(app, "/api/x", method: "POST").first).to eq 405
        expect(call(app, "/api/admin", method: "DELETE").first).to eq 405
      end

      describe "mounts and globs in sibling scopes, with the fixed scope defined first" do
        let(:stacks) { {"/" => tag("/"), "/:locale" => deny("/:locale"), "/public" => tag("/public")} }

        it "runs the fixed scope's middleware for its mount" do
          ep = method(:endpoint)
          app = build(stacks) do
            scope("public") { mount ep.("PUBLIC"), at: "/" }
            scope(":locale") { mount ep.("PRIVATE"), at: "/" }
          end

          expect(call(app, "/public/x")).to eq [200, "PUBLIC chain=/,/public"]
          expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
        end

        it "runs the fixed scope's middleware for its glob" do
          ep = method(:endpoint)
          app = build(stacks) do
            scope("public") { get "/*rest", to: ep.("PUBLIC") }
            scope(":locale") { get "/*rest", to: ep.("PRIVATE") }
          end

          expect(call(app, "/public/x")).to eq [200, "PUBLIC chain=/,/public"]
          expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
        end
      end

      it "runs a resources block's middleware for GET /books/new, as Hanami builds it" do
        # resources :books do use Auth end: Hanami keys the middleware at "/books/:book_id", and adds
        # "/books/new" as a fixed route.
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/books/:book_id" => deny("Auth"), "/:locale" => tag("/:locale")}) do
          get "/books", to: ep.("INDEX")
          get "/books/new", to: ep.("NEW")
          get "/books/:id", to: ep.("SHOW")
          scope(":locale") { get "/about", to: ep.("ABOUT") }
        end

        expect(call(app, "/books/new")).to eq [401, "DENIED Auth chain=/"]
        expect(call(app, "/books/1")).to eq [401, "DENIED Auth chain=/"]
        expect(call(app, "/en/about")).to eq [200, "ABOUT chain=/,/:locale"]
      end

      it "chooses again when the same env comes through the app with another path" do
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/api" => tag("/api"), "/:locale" => tag("/:locale")}) do
          scope("api") { get "/x", to: ep.("API") }
          scope(":locale") { get "/pub", to: ep.("PUB") }
        end

        env = env_for("/api/x")
        app.call(env)
        env.merge!(Rack::PATH_INFO => "/en/pub", "test.chain" => [])

        expect(response(app, env)).to eq [200, "PUB chain=/,/:locale"]
      end

      it "uses routes added after the app is built" do
        ep = method(:endpoint)
        router = Hanami::Router.new { scope("api") { get "/x", to: ep.("API") } }
        app = described_class.new(router, cumulative({"/" => tag("/"), "/:locale" => deny("/:locale"), "/api" => tag("/api")}))
        router.scope(":locale") { get "/admin", to: ep.("PRIVATE") }

        expect(call(app, "/api/admin")).to eq [401, "DENIED /:locale chain=/"]
      end

      describe "method override forms, with Rack::MethodOverride in the root stack, as Hanami adds it" do
        let(:stacks) { {"/" => tag("/") + method_override, "/:locale" => tag("/:locale"), "/admin" => tag("/admin")} }

        it "calls the overridden route when the POST matches a route, a mount or a catch-all mount in another scope" do
          ep = method(:endpoint)
          app = build(stacks) do
            scope(":locale") { post "/:page", to: ep.("CONTACT") }
            scope("admin") { delete "/:id", to: ep.("ADMIN_DELETE") }
          end
          with_mount = build(stacks) do
            scope("admin") { delete "/users/:id", to: ep.("USER_DELETE") }
            mount ep.("TENANT"), at: "/:tenant"
          end
          with_catch_all = build(stacks) do
            scope("admin") { delete "/users/:id", to: ep.("USER_DELETE") }
            mount ep.("ALL"), at: "/"
          end

          expect(override(app, "/admin/5", "DELETE")).to eq [200, "ADMIN_DELETE chain=/,/admin"]
          expect(call(app, "/en/contact", method: "POST")).to eq [200, "CONTACT chain=/,/:locale"]
          expect(override(with_mount, "/admin/users/5", "DELETE")).to eq [200, "USER_DELETE chain=/,/admin"]
          expect(override(with_catch_all, "/admin/users/5", "DELETE")).to eq [200, "USER_DELETE chain=/,/admin"]
        end

        it "runs the middleware of the overridden route's scope with sibling variable scopes" do
          ep = method(:endpoint)
          routes = proc do
            patch "/books/:id", to: ep.("UPDATE")
            scope("books/:book_id") { patch "/reviews/:id", to: ep.("REVIEW_UPDATE") }
          end
          member = {"/books/:id" => tag("/books/:id")}
          resources = {"/books/:book_id" => tag("/books/:book_id")}

          [member.merge(resources), resources.merge(member)].each do |siblings|
            app = build({"/" => tag("/") + method_override}.merge(siblings), &routes)

            expect(override(app, "/books/1", "PATCH")).to eq([200, "UPDATE chain=/,/books/:id"]), "with #{siblings.keys}"
            expect(override(app, "/books/1/reviews/2", "PATCH")).to eq([200, "REVIEW_UPDATE chain=/,/books/:book_id"]), "with #{siblings.keys}"
          end
        end

        it "overrides the method once, so Rack::MethodOverride in the chain does nothing more" do
          seen = nil
          app = build(stacks) do
            scope(":locale") { post "/:page", to: ->(*) { [200, {}, ["CONTACT"]] } }
            scope("admin") do
              delete "/:id", to: ->(env) {
                seen = env.slice(Rack::REQUEST_METHOD, Rack::RACK_METHODOVERRIDE_ORIGINAL_METHOD)
                [200, {}, ["OK"]]
              }
            end
          end

          expect(override(app, "/admin/5", "DELETE")).to eq [200, "OK"]
          expect(seen).to eq(Rack::REQUEST_METHOD => "DELETE", Rack::RACK_METHODOVERRIDE_ORIGINAL_METHOD => "POST")
        end

        it "uses a subclass of Rack::MethodOverride in the root stack" do
          ep = method(:endpoint)
          app = build(stacks.merge("/" => tag("/") + [[Class.new(Rack::MethodOverride), [], {}, nil]])) do
            scope(":locale") { post "/:page", to: ep.("CONTACT") }
            scope("admin") { delete "/:id", to: ep.("ADMIN_DELETE") }
          end

          expect(override(app, "/admin/5", "DELETE")).to eq [200, "ADMIN_DELETE chain=/,/admin"]
        end
      end

      it "runs a variable scope's middleware for its route when a fixed scope matches the same path" do
        # Changed with GHSA-3rqp-v47r-m76g. GET /stations/new/edit is routed to the edit route, with
        # id "new". It runs the "/stations/:id" middleware, not the "/stations/new" middleware, which
        # it ran before only because the path starts with "/stations/new".
        ep = method(:endpoint)
        app = build({"/" => tag("/"), "/stations/:id" => tag("/stations/:id"), "/stations/new" => deny("/stations/new")}) do
          scope("stations") do
            scope(":id") { get "/edit", to: ep.("EDIT") }
            scope("new") { get "/", to: ep.("NEW") }
          end
        end

        expect(call(app, "/stations/new/edit")).to eq [200, "EDIT chain=/,/stations/:id"]
        expect(call(app, "/stations/new")).to eq [401, "DENIED /stations/new chain=/"]
        expect(call(app, "/stations/1/edit")).to eq [200, "EDIT chain=/,/stations/:id"]
      end
    end

    describe "routers inside routers" do
      let(:stacks) { {"/" => tag("/"), "/admin" => tag("/admin"), "/:locale" => tag("/:locale")} }

      let(:inner) do
        ep = method(:endpoint)
        Hanami::Router.new do
          get "/admin", to: ep.("INNER_ADMIN")
          get "/admin/x", to: ep.("INNER_ADMIN_X")
        end
      end

      it "lets a mounted router call its own routes" do
        inner = self.inner
        app = build(stacks) { scope("admin") { mount inner, at: "/app" } }

        expect(call(app, "/admin/app/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,/admin"]
      end

      it "lets a mounted router with its own middleware call its own routes" do
        inner = described_class.new(self.inner, cumulative({"/" => tag("inner /"), "/admin" => tag("inner /admin"), "/:id" => tag("inner /:id")}))
        app = build(stacks) { mount inner, at: "/app" }

        expect(call(app, "/app/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,/:locale,inner /,inner /admin"]
      end

      it "lets a mounted router with root-only middleware call its own routes" do
        inner = described_class.new(self.inner, {"/" => tag("inner /")})
        app = build(stacks) { mount inner, at: "/admin" }

        expect(call(app, "/admin/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,/admin,inner /"]
      end

      it "lets a router used as a plain endpoint call its own routes" do
        inner = self.inner
        app = build(stacks) { get "/admin/*rest", to: Rack::URLMap.new("/admin" => inner) }

        expect(call(app, "/admin/admin")).to eq [200, "INNER_ADMIN chain=/,/admin"]
      end
    end

    it "chooses the chain by path for apps that are not routers" do
      # In this version, App reads the app's #inspector, so give the plain endpoint one.
      plain_app = endpoint("APP")
      plain_app.define_singleton_method(:inspector) { nil }
      app = described_class.new(plain_app, cumulative({"/" => tag("/"), "/admin" => tag("/admin"), "/:locale" => tag("/:locale")}))

      expect(call(app, "/admin/x")).to eq [200, "APP chain=/,/admin"]
      expect(call(app, "/x")).to eq [200, "APP chain=/,/:locale"]
    end

    it "does not change routing for a router without middleware" do
      ep = method(:endpoint)
      router = Hanami::Router.new do
        scope("api") { get "/x", to: ep.("API") }
        scope(":locale") { get "/admin", to: ep.("PRIVATE") }
      end

      expect(call(router, "/api/admin")).to eq [200, "PRIVATE chain="]
    end
  end

  # These examples describe how path-scoped middleware works today, including known gaps. They are
  # expected to change if Hanami moves to attaching middleware to routes.
  describe "behavior expected to change with route-owned middleware" do
    it "runs the middleware of the first-added variable scope when no scope has the route's variable name" do
      ep = method(:endpoint)
      routes = proc { get "/books/:isbn/cover", to: ep.("COVER") }
      member = {"/books/:id" => tag("/books/:id")}
      resources = {"/books/:book_id" => tag("/books/:book_id")}

      expect(call(build({"/" => tag("/")}.merge(member, resources), &routes), "/books/1/cover")).to eq [200, "COVER chain=/,/books/:id"]
      expect(call(build({"/" => tag("/")}.merge(resources, member), &routes), "/books/1/cover")).to eq [200, "COVER chain=/,/books/:book_id"]
    end

    it "runs a matching variable scope's middleware for a root route with a variable" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/:org" => tag("/:org"), "/:locale" => tag("/:locale")}) do
        get "/:page", to: ep.("PAGE")
        scope(":org") { get "/x", to: ep.("ORG") }
        scope(":locale") { get "/y", to: ep.("LOCALE") }
      end

      expect(call(app, "/admin")).to eq [200, "PAGE chain=/,/:org"]
      expect(call(app, "/acme/x")).to eq [200, "ORG chain=/,/:org"]
      expect(call(app, "/en/y")).to eq [200, "LOCALE chain=/,/:locale"]
    end

    it "runs scoped middleware for not found and not allowed responses" do
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/admin" => deny("/admin")}) do
        scope("admin") { get "/x", to: ep.("X") }
      end

      expect(call(app, "/admin/missing")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/admin/x", method: "POST")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/admin/x", method: "HEAD")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/missing").first).to eq 404
    end

    describe "known Hanami 3.1 issue: member blocks in resources" do
      # Hanami 3.1.0.rc1 keys `use` in a `resources` block at "/books/:book_id", and `use` in a
      # `member` block at "/books/:id". Its cumulative stacks use string prefixes, so the member
      # chain does not include the resources block's middleware. Before, the path alone happened to
      # choose "/books/:book_id" (the first variable key) for member routes. This is to be fixed in
      # Hanami before 3.1.0, not in the router.
      #
      #   resources :books do
      #     use Deny
      #     member { use Tag, "m" }
      #     collection { get "/search", to: "search" }
      #   end
      let(:app) do
        ep = method(:endpoint)
        build({"/" => tag("/"), "/books/:book_id" => deny("/books/:book_id"), "/books/:id" => tag("/books/:id")}) do
          get "/books", to: ep.("INDEX")
          get "/books/search", to: ep.("SEARCH")
          get "/books/:id", to: ep.("SHOW")
          get "/books/:id/edit", to: ep.("EDIT")
          post "/books/:id/publish", to: ep.("PUBLISH")
          get "/books/:book_id/reviews", to: ep.("REVIEWS")
        end
      end

      it "runs the member chain, without the resources block's middleware, for member routes" do
        expect(call(app, "/books/1")).to eq [200, "SHOW chain=/,/books/:id"]
        expect(call(app, "/books/1/edit")).to eq [200, "EDIT chain=/,/books/:id"]
        expect(call(app, "/books/1/publish", method: "POST")).to eq [200, "PUBLISH chain=/,/books/:id"]
      end

      it "runs the resources block's middleware for collection and nested routes" do
        expect(call(app, "/books/search")).to eq [401, "DENIED /books/:book_id chain=/"]
        expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books/:book_id chain=/"]
      end

      it "runs only the root chain for the index route" do
        expect(call(app, "/books")).to eq [200, "INDEX chain=/"]
      end
    end

    it "runs only the enclosing scope's chain for a mount in an optional scope, reached without the optional part" do
      # Known gap: the middleware trie does not treat an optional scope segment as possibly empty.
      # So a request that leaves the optional segment out runs only the enclosing scope's
      # middleware, though the mount in the optional scope serves it. Here GET / runs only the root
      # chain. The same applies at any depth, such as GET /admin/ for a mount in
      # `scope "admin" { scope "(:v)" { ... } }`.
      ep = method(:endpoint)
      app = build({"/" => tag("/"), "/(:locale)" => deny("/(:locale)")}) do
        scope("(:locale)") { mount ep.("APP"), at: "/" }
      end

      expect(call(app, "/")).to eq [200, "APP chain=/"]
      expect(call(app, "/en/x")).to eq [401, "DENIED /(:locale) chain=/"]
    end

    # Middleware that changes the request after the scope is chosen is trusted app code. The router
    # routes the changed request, even into a scope whose middleware did not run.
    describe "middleware that changes the request (trusted)" do
      let(:routes) do
        ep = method(:endpoint)
        proc do
          scope("api") do
            get "/x", to: ep.("API_X")
            get "/y", to: ep.("API_Y")
            post "/admin", to: ep.("API_POST")
          end
          scope(":locale") do
            get "/admin", to: ep.("PRIVATE")
            delete "/admin", to: ep.("PRIVATE_DELETE")
          end
        end
      end

      let(:stacks) { {"/" => tag("/"), "/api" => tag("/api"), "/:locale" => deny("/:locale")} }

      it "routes a request whose path a scope's middleware changes" do
        app = build(stacks.merge("/api" => tag("/api") + rewrite(PATH_INFO: ["/api/x", "/api/admin"])), &routes)

        expect(call(app, "/api/x")).to eq [200, "PRIVATE chain=/,/api"]
      end

      it "routes a request whose path the root middleware changes, without competing scopes" do
        ep = method(:endpoint)
        app = build({"/" => tag("/") + rewrite(PATH_INFO: ["/pub", "/admin"]), "/admin" => deny("/admin")}) do
          get "/pub", to: ep.("PUB")
          scope("admin") { get "/", to: ep.("ADMIN") }
        end

        expect(call(app, "/pub")).to eq [200, "ADMIN chain=/"]
      end

      it "routes a request whose method a scope's middleware changes" do
        app = build(stacks.merge("/api" => tag("/api") + rewrite(REQUEST_METHOD: ["POST", "DELETE"])), &routes)

        expect(call(app, "/api/admin", method: "POST")).to eq [200, "PRIVATE_DELETE chain=/,/api"]
      end

      it "routes a request whose path changes within the scope" do
        app = build(stacks.merge("/" => tag("/") + rewrite(PATH_INFO: ["/api/x", "/api/y"])), &routes)

        expect(call(app, "/api/x")).to eq [200, "API_Y chain=/,/api"]
      end

      it "applies Rack::MethodOverride outside the root stack only after the scope is chosen" do
        # Known gap: Rack::MethodOverride belongs in the root stack, where Hanami adds it.
        app = build(stacks.merge("/api" => tag("/api") + method_override), &routes)

        expect(override(app, "/api/admin", "DELETE")).to eq [200, "PRIVATE_DELETE chain=/,/api"]
      end
    end
  end

  describe "#to_inspect" do
    context "when app isn't configured for inspection" do
      it "returns empty string" do
        expect(subject.to_inspect).to eq("")
      end
    end

    context "when app is configured for inspection" do
      let(:app) { Hanami::Router.new(inspector: inspector) }
      let(:inspector) { -> { "routes!" } }

      it "returns empty string" do
        expect(subject.to_inspect).to eq("routes!")
      end
    end
  end
end

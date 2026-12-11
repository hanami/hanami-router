# frozen_string_literal: true

# GHSA-3rqp-v47r-m76g
#
# Each example here is a request that once reached a route without the middleware of the route's
# scope. The examples check only what a client and the app can see: the status, and which
# middleware ran before the endpoint.
#
# Middleware is given to `use` inside the scope it belongs to. `Chain::Tag` records its name, and
# `Chain::Deny` responds with 401 and its name, without calling the endpoint.

require "rack/files"
require "rack/method_override"

RSpec.describe "Scoped middleware security" do
  include RSpec::Support::MiddlewareChains

  describe "percent-encoded paths and mount boundaries" do
    # Each endpoint responds with the name of the scope it belongs to, and each scope uses the given
    # middleware with its own name.
    #
    # The "admin/panel" scope is beside the "admin" scope, not inside it, so that its own middleware
    # is the one that denies requests for it.
    def routes_with(middleware) # rubocop:disable Metrics/AbcSize
      ep = method(:endpoint)
      files = Rack::Files.new(__dir__)
      file_server = ->(env) { files.call(env).tap { |res| res[2] = ["private chain=#{env["test.chain"].join(",")}"] if res[0] == 200 } }

      proc do
        scope "admin" do
          use middleware, "/admin"
          get "/dashboard", to: ep.("admin")
          get "/users/:id", to: ep.("admin")
          get "/files/*path", to: ep.("admin")
        end

        scope("admin/panel") { use middleware, "/admin/panel"; mount ep.("admin/panel"), at: "/" }
        scope("stations/:id") do
          use middleware, "/stations/:id"
          mount ep.("stations/:id"), at: "/panel"
        end
        scope("private") { use middleware, "/private"; mount file_server, at: "/" }
        scope("api") { scope("v1") { use middleware, "/api/v1"; mount ep.("api/v1"), at: "/" } }
        scope("a b") { use middleware, "/a b"; mount ep.("a b"), at: "/" }
        scope("café") { use middleware, "/café"; mount ep.("café"), at: "/" }
        scope("sidekiq") { use middleware, "/sidekiq"; mount ep.("sidekiq"), at: "/" }
      end
    end

    let(:app) { build(&routes_with(Chain::Deny)) }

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
      tagged = build(&routes_with(Chain::Tag))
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
      app = build do
        use Chain::Tag, "/"
        scope("api") { use Chain::Tag, "/api"; get "/x", to: ep.("API") }
        scope(":locale") { use Chain::Deny, "/:locale"; get "/admin", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "HEAD")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs a variable scope's middleware for its mount, when a fixed scope also matches the path" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("api") { use Chain::Tag, "/api"; get "/x", to: ep.("API") }
        scope(":locale") { use Chain::Deny, "/:locale"; mount ep.("PRIVATE"), at: "/" }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "POST")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs a variable scope's middleware when a fixed scope's path is a dead end" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("api/x") { use Chain::Tag, "/api/x"; get "/", to: ep.("API_X") }
        scope(":locale") { use Chain::Deny, "/:locale"; get "/y", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/y")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API_X chain=/,/api/x"]
    end

    describe "mounts and globs in sibling scopes" do
      it "runs the variable scope's middleware when its mount, defined first, serves the fixed scope's path" do
        ep = method(:endpoint)
        app = build do
          use Chain::Tag, "/"
          scope(":locale") { use Chain::Deny, "/:locale"; mount ep.("PRIVATE"), at: "/" }
          scope("public") { use Chain::Tag, "/public"; mount ep.("PUBLIC"), at: "/" }
        end

        expect(call(app, "/public/x")).to eq [401, "DENIED /:locale chain=/"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end

      it "runs the variable scope's middleware when its glob, defined first, serves the fixed scope's path" do
        ep = method(:endpoint)
        app = build do
          use Chain::Tag, "/"
          scope(":locale") { use Chain::Deny, "/:locale"; get "/*rest", to: ep.("PRIVATE") }
          scope("public") { use Chain::Tag, "/public"; get "/*rest", to: ep.("PUBLIC") }
        end

        expect(call(app, "/public/x")).to eq [401, "DENIED /:locale chain=/"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end
    end

    describe "sibling variable scopes" do
      # As in Hanami: `use` inside a `member` block of `resources :books` applies to routes with an
      # `:id` param, and `use` inside the `resources` block itself applies to nested routes, with a
      # `:book_id` param.
      let(:member) do
        ep = method(:endpoint)
        proc do
          scope(":id") do
            use Chain::Tag, "/books/:id"
            get "/", to: ep.("SHOW")
            post "/publish", to: ep.("PUBLISH")
            get "/files/*path", to: ep.("FILES")
          end
        end
      end

      let(:resources) do
        ep = method(:endpoint)
        proc do
          scope(":book_id") do
            use Chain::Deny, "/books/:book_id"
            get "/reviews", to: ep.("REVIEWS")
          end
        end
      end

      {"member scope first" => %i[member resources], "resources scope first" => %i[resources member]}.each do |label, order|
        it "runs the middleware of the scope with the route's variable name (#{label})" do
          scopes = order.map { |name| public_send(name) }
          app = build do
            use Chain::Tag, "/"
            scope("books") { scopes.each { |blk| instance_eval(&blk) } }
          end

          expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books/:book_id chain=/"]
          expect(call(app, "/books/1/publish", method: "POST")).to eq [200, "PUBLISH chain=/,/books/:id"]
          expect(call(app, "/books/1")).to eq [200, "SHOW chain=/,/books/:id"]
          expect(call(app, "/books/1/files/x")).to eq [200, "FILES chain=/,/books/:id"]
        end
      end

      orders = {"locale scope first" => %i[locale org], "org scope first" => %i[org locale]}
      orders.each do |label, order|
        it "runs a deeper sibling scope's middleware for its route (#{label})" do
          ep = method(:endpoint)
          scopes = {
            locale: proc do
              scope(":locale") do
                use Chain::Tag, "/:locale"
                get "/home", to: ep.("HOME")
              end
            end,
            org: proc do
              scope(":org") do
                scope("settings") do
                  use Chain::Deny, "/:org/settings"
                  get "/secret", to: ep.("SECRET")
                end
              end
            end
          }.values_at(*order)
          app = build do
            use Chain::Tag, "/"
            scopes.each { |blk| instance_eval(&blk) }
          end

          expect(call(app, "/acme/settings/secret")).to eq [401, "DENIED /:org/settings chain=/"]
          expect(call(app, "/en/home")).to eq [200, "HOME chain=/,/:locale"]
        end

        it "runs a variable scope's middleware for its route, when a deeper sibling scope also matches the path (#{label})" do
          ep = method(:endpoint)
          scopes = {
            locale: proc do
              scope(":locale") do
                use Chain::Deny, "/:locale"
                get "/settings", to: ep.("LOCALE_SETTINGS")
                get "/settings/billing", to: ep.("LOCALE_BILLING")
                mount ep.("LOCALE_MOUNT"), at: "/settings/app"
              end
            end,
            org: proc do
              scope(":org") do
                scope("settings") do
                  use Chain::Tag, "/:org/settings"
                  get "/members", to: ep.("MEMBERS")
                end
              end
            end
          }.values_at(*order)
          app = build do
            use Chain::Tag, "/"
            scopes.each { |blk| instance_eval(&blk) }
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
      app = build do
        use Chain::Tag, "/"
        scope("api") { use Chain::Tag, "/api"; get "/x", to: ep.("API") }
        scope("(:locale)") { use Chain::Deny, "/(:locale)"; get "/admin", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/admin")).to eq [401, "DENIED /(:locale) chain=/"]
      expect(call(app, "/en/admin")).to eq [401, "DENIED /(:locale) chain=/"]
      expect(call(app, "/api/x")).to eq [200, "API chain=/,/api"]
    end

    it "runs an optional variable scope's middleware for its mount, reached without the optional part" do
      # Closed by route-owned middleware: the mount carries its scope's middleware, however the
      # request reaches it.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("(:locale)") { use Chain::Deny, "/(:locale)"; mount ep.("APP"), at: "/" }
      end

      expect(call(app, "/")).to eq [401, "DENIED /(:locale) chain=/"]
      expect(call(app, "/en/x")).to eq [401, "DENIED /(:locale) chain=/"]
    end

    it "runs a resources block's middleware for a member route, when a fixed scope matches its id" do
      # resources :books do use Deny end, with `use` also in a "/books/new" scope outside it.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("books/new") { use Chain::Tag, "/books/new"; get "/", to: ep.("NEW") }
        scope { use Chain::Deny, "/books/:book_id"; get "/books/:id/edit", to: ep.("EDIT") }
      end

      expect(call(app, "/books/new/edit")).to eq [401, "DENIED /books/:book_id chain=/"]
      expect(call(app, "/books/new")).to eq [200, "NEW chain=/,/books/new"]
    end

    it "runs the middleware of the endpoint's scope, or a scope inside it, for every path" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("api") do
          use Chain::Tag, "/api"
          get "/books", to: ep.("/api")
          get "/books/:id", to: ep.("/api")
        end
        scope(":locale") do
          use Chain::Tag, "/:locale"
          get "/about", to: ep.("/:locale")
          get "/posts/:id", to: ep.("/:locale")
          get "/files/*path", to: ep.("/:locale")
          mount ep.("/:locale"), at: "/admin"
        end
        scope("public") { use Chain::Tag, "/public"; mount ep.("/public"), at: "/" }
        scope("books") do
          scope(":id") { use Chain::Tag, "/books/:id"; get "/publish", to: ep.("/books/:id") }
          scope(":book_id") do
            use Chain::Tag, "/books/:book_id"
            get "/reviews", to: ep.("/books/:book_id")
          end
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

  # Routes in an "api" scope and a ":locale" scope, which both match "/api/admin". The ":locale"
  # scope's middleware denies requests. Any given middleware runs in the "api" scope, after its tag,
  # and any given root middleware after the root tag.
  def competing_routes(*api_middleware, root_middleware: [])
    ep = method(:endpoint)
    proc do
      use Chain::Tag, "/"
      root_middleware.each { |middleware| use middleware }
      scope("api") do
        use Chain::Tag, "/api"
        api_middleware.each { |middleware, kwargs = {}| use(middleware, **kwargs) }
        get "/x", to: ep.("API_X")
        post "/admin", to: ep.("API_POST")
      end
      scope(":locale") do
        use Chain::Deny, "/:locale"
        get "/admin", to: ep.("PRIVATE")
        delete "/admin", to: ep.("PRIVATE_DELETE")
      end
    end
  end

  describe "method override" do
    it "runs the overridden route's middleware when a method override form moves the request into another scope" do
      app = build(&competing_routes(root_middleware: [Rack::MethodOverride]))

      expect(override(app, "/api/admin", "GET")).to eq [401, "DENIED /:locale chain=/"]
      expect(override(app, "/api/admin", "DELETE")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "POST")).to eq [200, "API_POST chain=/,/api"]
    end

    it "does not let Rack::MethodOverride in a scope's middleware move the request into another scope" do
      # Closed by route-owned middleware. Rack::MethodOverride in a scope's middleware acts only
      # after the route is chosen, and the router does not call a route's endpoint with another
      # method.
      app = build(&competing_routes([Rack::MethodOverride]))

      expect(override(app, "/api/admin", "DELETE").first).to eq 405
      expect(override(app, "/api/admin", "GET").first).to eq 405
      expect(call(app, "/api/admin", method: "POST")).to eq [200, "API_POST chain=/,/api"]
    end

    it "lets Rack::MethodOverride in a scope's middleware do nothing more after the root middleware's" do
      method_override = Rack::MethodOverride
      app = build(&competing_routes([method_override], root_middleware: [method_override]))

      expect(override(app, "/api/admin", "DELETE")).to eq [401, "DENIED /:locale chain=/"]
      expect(call(app, "/api/admin", method: "POST")).to eq [200, "API_POST chain=/,/api"]
    end
  end

  describe "middleware that changes the request" do
    # Closed by route-owned middleware. The router chooses the route before any middleware given to
    # `use` runs, so middleware that changes the request cannot send it to another route.

    it "does not route a request whose path a scope's middleware changes into another scope" do
      app = build(&competing_routes([Chain::Rewrite, {PATH_INFO: ["/api/x", "/api/admin"]}]))

      expect(call(app, "/api/x")).to eq [200, "API_X chain=/,/api"]
    end

    it "runs the new route's middleware when the root middleware changes the path into another scope" do
      # Root middleware runs before routing, as Rack middleware in front of the router would, so the
      # router routes the changed request, and the route runs its own scope's middleware.
      ep = method(:endpoint)
      app = build do
        use Chain::Rewrite, PATH_INFO: ["/pub", "/admin"]
        get "/pub", to: ep.("PUB")
        scope("admin") { use Chain::Deny, "/admin"; get "/", to: ep.("ADMIN") }
      end

      expect(call(app, "/pub")).to eq [401, "DENIED /admin chain="]
    end

    it "does not route a request whose method middleware changes to another route" do
      app = build(&competing_routes([Chain::Rewrite, {REQUEST_METHOD: ["POST", "DELETE"]}]))

      expect(call(app, "/api/admin", method: "POST").first).to eq 405
    end

    it "does not route a request that middleware passes on in a new env" do
      app = build(&competing_routes([Chain::FreshEnv]))

      expect { call(app, "/api/x") }.to raise_error(
        Hanami::Router::Error,
        %r{new Rack env, so the router has lost the route it matched for GET /api/x\. .*`scope`}
      )
    end
  end

  describe "requests that match no route" do
    it "runs the middleware of the deepest scope whose path matches" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("admin") do
          use Chain::Deny, "/admin"
          get "/x", to: ep.("X")
        end
        scope(":locale") { use Chain::Tag, "/:locale"; get "/about", to: ep.("ABOUT") }
      end

      expect(call(app, "/admin/missing")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/%61dmin/missing")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/admin/x", method: "POST")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/admin")).to eq [401, "DENIED /admin chain=/"]
      expect(call(app, "/adminx").first).to eq 404
    end
  end
end

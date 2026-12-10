# frozen_string_literal: true

require "rack/method_override"
require "rack/urlmap"

# Middleware given to Hanami::Router#use, inside the router's scopes.
#
# Before 3.1, path-scoped middleware was run by Hanami::Middleware::App, which chose the middleware
# from the request path. These examples came from its spec. The ones whose results changed when
# routes began to carry their own middleware say so, and why.
RSpec.describe Hanami::Router, "#use" do
  include RSpec::Support::MiddlewareChains

  let(:authentication) do
    Class.new do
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

  describe "building" do
    it "builds each middleware once" do
      counts = Hash.new(0)
      counted = Class.new do
        define_method(:initialize) { |app, name| (@app = app) && counts[name] += 1 }
        define_method(:call) { |env| @app.call(env) }
      end
      ep = method(:endpoint)
      app = build do
        use counted, "/"
        scope("api") { use counted, "/api"; get "/x", to: ep.("API") }
        scope(":locale") { use counted, "/:locale"; get "/y", to: ep.("Y") }
      end
      call(app, "/api/x")

      # Before, the root middleware was built once for each scope with middleware (3 times here).
      expect(counts).to eq("/" => 1, "/api" => 1, "/:locale" => 1)
    end

    it "builds for scope paths that are not valid route patterns" do
      expect { build { scope("foo(") { use Chain::Tag, "x" } } }.not_to raise_error
    end

    it "raises when middleware is added to a frozen router" do
      expect { build.use(Chain::Tag, "x") }.to raise_error(FrozenError)
    end

    it "raises when middleware is added after an unfrozen router has built it, rather than ignore it" do
      ep = method(:endpoint)
      router = Hanami::Router.new { get "/x", to: ep.("X") }
      call(router, "/x")

      expect { router.use(Chain::Deny, "late") }
        .to raise_error(FrozenError, /after the router has started using that scope's middleware/)
      expect(call(router, "/x")).to eq [200, "X chain="]
    end

    it "allows middleware for a new scope after an unfrozen router has served requests" do
      ep = method(:endpoint)
      router = Hanami::Router.new { get "/x", to: ep.("X") }
      call(router, "/x")
      router.scope("admin") { use Chain::Deny, "/admin"; get "/y", to: ep.("Y") }

      expect(call(router, "/admin/y")).to eq [401, "DENIED /admin chain="]
    end
  end

  describe "running" do
    let(:app) do
      authentication = self.authentication
      build do
        root { "OK" }
        scope("admin") do
          use authentication, "arg", kwarg: "kwarg"
          get "/", to: ->(*) { [200, {}, ["ADMIN"]] }
        end
      end
    end

    it "bypasses middleware for routes outside its scope" do
      _, headers, _ = app.call(Rack::MockRequest.env_for("/"))

      expect(headers).to_not have_key("X-Auth-User-ID")
    end

    it "runs middleware for routes in its scope, with its arguments" do
      _, headers, _ = app.call(Rack::MockRequest.env_for("/admin"))

      expect(headers["X-Auth-User-ID"]).to eq "23 arg kwarg"
    end

    it "runs a scope's middleware for every route in its block, whatever their paths" do
      # As Hanami builds `resources :books do use Deny end`: the block's scope holds the resource's
      # own routes (with an `:id` param) and the nested routes (with a `:book_id` param).
      #
      # Changed: before, the middleware was keyed at "/books/:book_id", so the index route (at
      # "/books") did not run it.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope do
          use Chain::Deny, "books"
          get "/books", to: ep.("INDEX")
          get "/books/new", to: ep.("NEW")
          get "/books/:id", to: ep.("SHOW")
          patch "/books/:id", to: ep.("UPDATE")
          delete "/books/:id", to: ep.("DESTROY")
          get "/books/:id/edit", to: ep.("EDIT")
          scope("books/:book_id") { get "/reviews", to: ep.("REVIEWS") }
        end
        get "/about", to: ep.("ABOUT")
      end

      expect(call(app, "/books")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/new")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/1")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/1", method: "PATCH")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/1", method: "DELETE")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/1/edit")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/books/1/reviews")).to eq [401, "DENIED books chain=/"]
      expect(call(app, "/about")).to eq [200, "ABOUT chain=/"]
    end

    it "runs a scope's middleware for routes defined before the `use` call" do
      ep = method(:endpoint)
      app = build do
        scope("admin") do
          get "/x", to: ep.("X")
          use Chain::Deny, "/admin"
        end
      end

      expect(call(app, "/admin/x")).to eq [401, "DENIED /admin chain="]
    end

    it "runs a scope's middleware for routes in every block that opens it again, in order" do
      ep = method(:endpoint)
      app = build do
        scope("admin") { use Chain::Tag, "first block" }
        scope("admin") { get "/x", to: ep.("X") }
        scope("/admin") { use Chain::Tag, "third block" }
      end

      expect(call(app, "/admin/x")).to eq [200, "X chain=first block,third block"]
    end

    it "runs a scope's middleware for blocks that open it again inside the same enclosing scope only" do
      ep = method(:endpoint)
      app = build do
        scope("api") do
          scope("v1") { use Chain::Tag, "/api/v1" }
          scope("v1") { get "/x", to: ep.("NESTED") }
        end
        scope("api/v1") { get "/y", to: ep.("JOINED") }
        scope("x") { scope("api") { scope("v1") { get "/z", to: ep.("OTHER") } } }
      end

      expect(call(app, "/api/v1/x")).to eq [200, "NESTED chain=/api/v1"]
      expect(call(app, "/api/v1/y")).to eq [200, "JOINED chain="]
      expect(call(app, "/x/api/v1/z")).to eq [200, "OTHER chain="]
    end

    it "gives each block that does not change the path a scope of its own" do
      ep = method(:endpoint)
      app = build do
        scope { use Chain::Tag, "books"; get "/books", to: ep.("BOOKS") }
        scope { use Chain::Tag, "authors"; get "/authors", to: ep.("AUTHORS") }
        scope("/") { use Chain::Tag, "root path"; get "/about", to: ep.("ABOUT") }
      end

      expect(call(app, "/books")).to eq [200, "BOOKS chain=books"]
      expect(call(app, "/authors")).to eq [200, "AUTHORS chain=authors"]
      expect(call(app, "/about")).to eq [200, "ABOUT chain=root path"]
    end

    it "runs middleware for some of a scope's routes, with a scope without a path" do
      ep = method(:endpoint)
      app = build do
        scope "admin" do
          use Chain::Tag, "/admin"
          get "/login", to: ep.("LOGIN")

          scope do
            use Chain::Deny, "auth"
            get "/dashboard", to: ep.("DASHBOARD")
          end
        end
      end

      expect(call(app, "/admin/login")).to eq [200, "LOGIN chain=/admin"]
      expect(call(app, "/admin/dashboard")).to eq [401, "DENIED auth chain=/admin"]
    end

    it "keeps the path and name prefixes in a scope without a path, unless given a name" do
      ep = method(:endpoint)
      router = Hanami::Router.new do
        scope "admin" do
          scope { get "/users", to: ep.("USERS"), as: :users }
          scope(as: :reports) { get "/reports", to: ep.("REPORTS"), as: :index }
        end
      end

      expect(router.path(:admin_users)).to eq "/admin/users"
      expect(router.path(:admin_reports_index)).to eq "/admin/reports"
    end

    it "does not run a scope's middleware for routes outside its blocks, even under its path" do
      ep = method(:endpoint)
      app = build do
        scope("admin") { use Chain::Deny, "/admin"; get "/", to: ep.("ADMIN") }
        get "/admin/login", to: ep.("LOGIN")
      end

      expect(call(app, "/admin/login")).to eq [200, "LOGIN chain="]
      expect(call(app, "/admin")).to eq [401, "DENIED /admin chain="]
    end

    it "runs nested scopes' middleware, outermost first" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("(:locale)") do
          use Chain::Tag, "/(:locale)"
          get "/home", to: ep.("HOME")
          scope("admin") { use Chain::Deny, "/(:locale)/admin"; get "/secret", to: ep.("SECRET") }
        end
      end

      expect(call(app, "/en/home")).to eq [200, "HOME chain=/,/(:locale)"]
      expect(call(app, "/en/admin/secret"))
        .to eq [401, "DENIED /(:locale)/admin chain=/,/(:locale)"]
    end

    it "runs only a route's own scope's middleware, even when its path matches another scope's path" do
      # Changed: before, the middleware was chosen from the request path, so these routes, defined
      # outside the ":locale" scope, ran its middleware.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope(":locale") do
          use Chain::Tag, "/:locale"
          get "/about", to: ep.("ABOUT")
          scope("admin") { use Chain::Deny, "/:locale/admin" }
        end
        delete "/session", to: ep.("LOGOUT")
        get "/:locale.:format/x", to: ep.("FORMAT")
        get "/:org/*rest", to: ep.("ORG_GLOB")
        mount ep.("ROOT"), at: "/"
      end

      expect(call(app, "/session", method: "DELETE")).to eq [200, "LOGOUT chain=/"]
      expect(call(app, "/en.json/x")).to eq [200, "FORMAT chain=/"]
      expect(call(app, "/en/admin/x")).to eq [200, "ORG_GLOB chain=/"]
      expect(call(app, "/en/admin/x", method: "POST")).to eq [200, "ROOT chain=/"]
      expect(call(app, "/en/about")).to eq [200, "ABOUT chain=/,/:locale"]
    end

    it "runs the middleware of a route's scope for an optional segment, not of a scope matching the longer path" do
      # Changed: before, "/admin/users" ran the "/admin/users" middleware, but "/admin/users.json",
      # the same route, did not. Now the route runs its own scope's middleware for both.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("admin") do
          use Chain::Tag, "/admin"
          get "/users(.:format)", to: ep.("USERS")
          scope("users") { use Chain::Deny, "/admin/users" }
        end
      end

      expect(call(app, "/admin/users")).to eq [200, "USERS chain=/,/admin"]
      expect(call(app, "/admin/users.json")).to eq [200, "USERS chain=/,/admin"]
    end

    it "runs a mount's own scope's middleware, not that of a scope matching the rest of its path" do
      # Changed: before, "/admin/panel/x" ran the "/admin/panel" middleware, though no route there
      # served it. Now the mount, in the "admin" scope, runs that scope's middleware.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("admin") do
          use Chain::Tag, "/admin"
          mount ep.("ADMIN"), at: "/"
          scope("panel") { use Chain::Deny, "/admin/panel" }
        end
      end

      expect(call(app, "/admin/x")).to eq [200, "ADMIN chain=/,/admin"]
      expect(call(app, "/admin/panel/x")).to eq [200, "ADMIN chain=/,/admin"]
      expect(call(app, "/admin/p%61nel/x")).to eq [200, "ADMIN chain=/,/admin"]
    end

    it "runs the middleware of each route's own scope" do
      # Changed: before, the deepest scope matching the request path ran, including for routes
      # outside it, such as the root glob for "/admin" and the root route "/books/:id".
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("admin") do
          use Chain::Tag, "/admin"
          get "/x", to: ep.("ADMIN")
          scope("panel") { use Chain::Tag, "/admin/panel"; mount ep.("PANEL"), at: "/" }
        end
        get "/books/:id", to: ep.("SHOW")
        scope("books/:book_id") do
          use Chain::Tag, "/books/:book_id"
          get "/reviews", to: ep.("REVIEWS")
        end
        get "/*rest", to: ep.("ALL")
      end

      {
        "/" => "ALL chain=/",
        "/x" => "ALL chain=/",
        "/admin" => "ALL chain=/",
        "/admin/x" => "ADMIN chain=/,/admin",
        "/%61dmin/x" => "ALL chain=/",
        "/admin/panel" => "PANEL chain=/,/admin,/admin/panel",
        "/admin/panel/y" => "PANEL chain=/,/admin,/admin/panel",
        "/books" => "ALL chain=/",
        "/books/1" => "SHOW chain=/",
        "/books/1/reviews" => "REVIEWS chain=/,/books/:book_id",
        "/en/x" => "ALL chain=/"
      }.each do |path, body|
        expect(call(app, path)).to eq([200, body]), "for #{path}"
      end
    end

    it "runs the root scope's middleware for a root route with a variable, beside variable scopes" do
      # Changed: before, "/admin" ran the "/:org" middleware, the first variable scope that matched.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        get "/:page", to: ep.("PAGE")
        scope(":org") { use Chain::Tag, "/:org"; get "/x", to: ep.("ORG") }
        scope(":locale") { use Chain::Tag, "/:locale"; get "/y", to: ep.("LOCALE") }
      end

      expect(call(app, "/admin")).to eq [200, "PAGE chain=/"]
      expect(call(app, "/acme/x")).to eq [200, "ORG chain=/,/:org"]
      expect(call(app, "/en/y")).to eq [200, "LOCALE chain=/,/:locale"]
    end

    it "runs the root scope's middleware for a route whose variable name no scope has" do
      # Changed: before, the first-added variable scope at "/books/:id" or "/books/:book_id" ran.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        get "/books/:isbn/cover", to: ep.("COVER")
        scope("books/:id") { use Chain::Tag, "/books/:id" }
        scope("books/:book_id") { use Chain::Tag, "/books/:book_id" }
      end

      expect(call(app, "/books/1/cover")).to eq [200, "COVER chain=/"]
    end

    it "runs the middleware of the route's scope for routes with other methods" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("api") { use Chain::Tag, "/api"; get "/x", to: ep.("API") }
        scope(":locale") { use Chain::Tag, "/:locale"; post "/admin", to: ep.("PRIVATE") }
      end

      expect(call(app, "/api/admin", method: "POST")).to eq [200, "PRIVATE chain=/,/:locale"]
      expect(call(app, "/api/x", method: "POST").first).to eq 405
      expect(call(app, "/api/admin", method: "DELETE").first).to eq 405
    end

    describe "mounts and globs in sibling scopes, with the fixed scope defined first" do
      it "runs the fixed scope's middleware for its mount" do
        ep = method(:endpoint)
        app = build do
          use Chain::Tag, "/"
          scope("public") { use Chain::Tag, "/public"; mount ep.("PUBLIC"), at: "/" }
          scope(":locale") { use Chain::Deny, "/:locale"; mount ep.("PRIVATE"), at: "/" }
        end

        expect(call(app, "/public/x")).to eq [200, "PUBLIC chain=/,/public"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end

      it "runs the fixed scope's middleware for its glob" do
        ep = method(:endpoint)
        app = build do
          use Chain::Tag, "/"
          scope("public") { use Chain::Tag, "/public"; get "/*rest", to: ep.("PUBLIC") }
          scope(":locale") { use Chain::Deny, "/:locale"; get "/*rest", to: ep.("PRIVATE") }
        end

        expect(call(app, "/public/x")).to eq [200, "PUBLIC chain=/,/public"]
        expect(call(app, "/en/x")).to eq [401, "DENIED /:locale chain=/"]
      end
    end

    it "runs a variable scope's middleware for its route when a fixed scope matches the same path" do
      # GET /stations/new/edit is routed to the edit route, with id "new", so it runs the
      # "/stations/:id" middleware.
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("stations") do
          scope(":id") { use Chain::Tag, "/stations/:id"; get "/edit", to: ep.("EDIT") }
          scope("new") { use Chain::Deny, "/stations/new"; get "/", to: ep.("NEW") }
        end
      end

      expect(call(app, "/stations/new/edit")).to eq [200, "EDIT chain=/,/stations/:id"]
      expect(call(app, "/stations/new")).to eq [401, "DENIED /stations/new chain=/"]
      expect(call(app, "/stations/1/edit")).to eq [200, "EDIT chain=/,/stations/:id"]
    end

    describe "root middleware, which runs before routing" do
      let(:routes) do
        ep = method(:endpoint)
        proc do
          get "/pub", to: ep.("PUB")
          get "/errors/500", to: ep.("ERROR_PAGE")
          get "/x", to: ep.("X")
          scope("admin") { use Chain::Deny, "/admin"; get "/", to: ep.("ADMIN") }
        end
      end

      it "routes a request whose path it changes, through the new route's middleware" do
        routes = self.routes
        app = build do
          use Chain::Rewrite, PATH_INFO: ["/pub", "/admin"]
          instance_eval(&routes)
        end

        expect(call(app, "/pub")).to eq [401, "DENIED /admin chain="]
      end

      it "routes a request it passes on in a new env" do
        routes = self.routes
        app = build do
          use Chain::FreshEnv
          instance_eval(&routes)
        end

        expect(call(app, "/pub")).to eq [200, "PUB chain="]
      end

      it "can send the request on to another route, such as an error page" do
        exceptions_app = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) do |env|
            response = @app.call(env)

            if response[0] == 404
              @app.call(env.merge(Rack::PATH_INFO => "/errors/500"))
            else
              response
            end
          end
        end
        routes = self.routes
        app = build do
          use exceptions_app
          instance_eval(&routes)
        end

        expect(call(app, "/missing")).to eq [200, "ERROR_PAGE chain="]
      end

      it "routes a request whose method it changes" do
        head_to_get = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) { |env| @app.call(env.merge(Rack::REQUEST_METHOD => "GET")) }
        end
        routes = self.routes
        app = build do
          use head_to_get
          instance_eval(&routes)
        end

        expect(call(app, "/x", method: "HEAD")).to eq [200, "X chain="]
      end

      it "handles errors and odd paths from routing" do
        app = build do
          use Chain::Tag, "/"
          scope("café") { use Chain::Deny, "/café"; get "/x", to: ->(*) { [200, {}, ["X"]] } }
        end

        binary = ["/caf\xC3\xA9/x".b, "/\xFF".b, "/zz\xC3".b]
        invalid_utf8 = ["/zz\xFF%41", "/caf%C3%A9/\xFF"].map { |path|
          path.dup.force_encoding(Encoding::UTF_8)
        }

        (binary + invalid_utf8).each do |path|
          expect(call(app, path).first).to eq(404), "for #{path.inspect}"
        end
        expect(call(app, "/caf%C3%A9/missing")).to eq [401, "DENIED /café chain=/"]
      end
    end

    it "matches the route again for the same env, called with another path" do
      ep = method(:endpoint)
      app = build do
        use Chain::Tag, "/"
        scope("api") { use Chain::Tag, "/api"; get "/x", to: ep.("API") }
        scope(":locale") { use Chain::Tag, "/:locale"; get "/pub", to: ep.("PUB") }
      end

      env = env_for("/api/x")
      app.call(env)
      env.merge!(Rack::PATH_INFO => "/en/pub", "test.chain" => [])

      expect(response(app, env)).to eq [200, "PUB chain=/,/:locale"]
    end

    it "uses routes and scopes added before the router is frozen" do
      ep = method(:endpoint)
      router = Hanami::Router.new { scope("api") { get "/x", to: ep.("API") } }
      router.scope(":locale") { use Chain::Deny, "/:locale"; get "/admin", to: ep.("PRIVATE") }

      expect(call(router, "/api/admin")).to eq [401, "DENIED /:locale chain="]
    end

    it "sees the request as it came in, before the route is applied" do
      seen = nil
      watch = Class.new do
        define_method(:initialize) { |app| @app = app }
        define_method(:call) do |env|
          seen = env.slice(Rack::SCRIPT_NAME, Rack::PATH_INFO, Hanami::Router::PARAMS)
          @app.call(env)
        end
      end
      app = build do
        scope("admin") do
          use watch
          mount ->(env) { [200, {}, ["#{env["SCRIPT_NAME"]} #{env["PATH_INFO"]}"]] }, at: "/sidekiq"
        end
      end

      expect(call(app, "/admin/sidekiq/queues")).to eq [200, "/admin/sidekiq /queues"]
      expect(seen).to eq(Rack::SCRIPT_NAME => "", Rack::PATH_INFO => "/admin/sidekiq/queues")
    end

    describe "method override, with Rack::MethodOverride in the root middleware" do
      # Root middleware runs before routing, so the router matches the overridden method, as when
      # Rack::MethodOverride was in front of the router.
      let(:routes) do
        ep = method(:endpoint)
        proc do
          use Rack::MethodOverride
          use Chain::Tag, "/"
          scope(":locale") { use Chain::Tag, "/:locale"; post "/:page", to: ep.("CONTACT") }
          scope("admin") { use Chain::Tag, "/admin"; delete "/:id", to: ep.("ADMIN_DELETE") }
        end
      end

      it "routes the overridden method, through the overridden route's middleware" do
        app = build(&routes)

        expect(override(app, "/admin/5", "DELETE")).to eq [200, "ADMIN_DELETE chain=/,/admin"]
        expect(call(app, "/en/contact", method: "POST")).to eq [200, "CONTACT chain=/,/:locale"]
        expect(call(app, "/admin/5", method: "POST")).to eq [200, "CONTACT chain=/,/:locale"]
      end

      it "routes the overridden method when a mount or a catch-all mount in another scope also matches" do
        ep = method(:endpoint)
        with_mount = build do
          use Rack::MethodOverride
          use Chain::Tag, "/"
          scope("admin") { use Chain::Tag, "/admin"; delete "/users/:id", to: ep.("USER_DELETE") }
          mount ep.("TENANT"), at: "/:tenant"
        end
        with_catch_all = build do
          use Rack::MethodOverride
          use Chain::Tag, "/"
          scope("admin") { use Chain::Tag, "/admin"; delete "/users/:id", to: ep.("USER_DELETE") }
          mount ep.("ALL"), at: "/"
        end

        [with_mount, with_catch_all].each do |app|
          expect(override(app, "/admin/users/5", "DELETE"))
            .to eq [200, "USER_DELETE chain=/,/admin"]
        end
      end

      it "routes the method from the X-HTTP-Method-Override header" do
        app = build(&routes)
        env = env_for("/admin/5", method: "POST").merge("HTTP_X_HTTP_METHOD_OVERRIDE" => "delete")

        expect(response(app, env)).to eq [200, "ADMIN_DELETE chain=/,/admin"]
      end

      it "lets Rack::MethodOverride in a scope's middleware as well do nothing more" do
        seen = nil
        app = build do
          use Rack::MethodOverride
          scope("admin") do
            use Class.new(Rack::MethodOverride)
            delete "/:id", to: ->(env) {
              seen = env.slice(Rack::REQUEST_METHOD, Rack::RACK_METHODOVERRIDE_ORIGINAL_METHOD)
              [200, {}, ["OK"]]
            }
          end
        end

        expect(override(app, "/admin/5", "DELETE")).to eq [200, "OK"]
        expect(seen).to eq(
          Rack::REQUEST_METHOD => "DELETE",
          Rack::RACK_METHODOVERRIDE_ORIGINAL_METHOD => "POST"
        )
      end

      it "responds as not allowed when Rack::MethodOverride in a scope's middleware changes the method after routing" do
        # Changed: before, all middleware ran before routing. Middleware in a scope runs after the
        # route is chosen. Put Rack::MethodOverride in the root middleware.
        app = build do
          scope("admin") do
            use Rack::MethodOverride
            post "/x", to: ->(*) { [200, {}, ["POST"]] }
            delete "/x", to: ->(*) { [200, {}, ["DELETE"]] }
          end
        end

        expect(override(app, "/admin/x", "DELETE").first).to eq 405
      end

      it "lists the matched route's methods when middleware in a scope changes the method to another" do
        app = build do
          scope("admin") do
            use Chain::Rewrite, REQUEST_METHOD: ["GET", "PATCH"]
            get "/x", to: ->(*) { [200, {}, ["GET"]] }
            patch "/x", to: ->(*) { [200, {}, ["PATCH"]] }
          end
        end

        status, headers, = app.call(env_for("/admin/x"))

        expect(status).to eq 405
        expect(headers[Hanami::Router::HTTP_HEADER_ALLOW]).to eq "GET, HEAD"
      end

      it "lets middleware in a scope change the method to another the matched route takes" do
        app = build do
          scope("admin") do
            use Chain::Rewrite, REQUEST_METHOD: ["GET", "HEAD"]
            get "/x", to: ->(env) { [200, {}, [env[Rack::REQUEST_METHOD]]] }
          end
        end

        expect(call(app, "/admin/x")).to eq [200, "HEAD"]
      end
    end

    describe "requests that match no route" do
      it "runs the middleware of the deepest scope whose path matches, for not found and not allowed responses" do
        ep = method(:endpoint)
        app = build do
          use Chain::Tag, "/"
          scope("admin") do
            use Chain::Deny, "/admin"
            get "/x", to: ep.("X")
            scope("reports") { use Chain::Tag, "/admin/reports" }
          end
        end

        expect(call(app, "/admin/missing")).to eq [401, "DENIED /admin chain=/"]
        expect(call(app, "/admin/x", method: "POST")).to eq [401, "DENIED /admin chain=/"]
        expect(call(app, "/admin/x", method: "HEAD")).to eq [401, "DENIED /admin chain=/"]
        expect(call(app, "/admin/reports/1")).to eq [401, "DENIED /admin chain=/"]
        expect(call(app, "/missing").first).to eq 404
      end

      it "runs the root middleware, which may serve the request itself" do
        static = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) do |env|
            env["PATH_INFO"].start_with?("/assets/") ? [200, {}, ["ASSET"]] : @app.call(env)
          end
        end
        app = build do
          use static
          scope("admin") { use Chain::Deny, "/admin"; get "/", to: ->(*) { [200, {}, ["ADMIN"]] } }
        end

        expect(call(app, "/assets/app.css")).to eq [200, "ASSET"]
        expect(call(app, "/missing").first).to eq 404
      end

      it "runs only the root middleware for paths that match a scope's path within a segment" do
        app = build do
          use Chain::Tag, "/"
          scope("admin") { use Chain::Deny, "/admin"; get "/", to: ->(*) { [200, {}, ["ADMIN"]] } }
        end

        expect(call(app, "/adminx").first).to eq 404
        expect(call(app, "/admin%2Fx").first).to eq 404
      end

      it "runs an optional scope's middleware for a path without the optional part" do
        app = build do
          scope("(:locale)") do
            use Chain::Deny, "/(:locale)"
            get "/x", to: ->(*) { [200, {}, ["X"]] }
          end
        end

        expect(call(app, "/").first).to eq 401
      end
    end

    describe "a resources block with member and collection blocks, as Hanami builds it" do
      # Hanami 3.1.0.rc1 keyed `use` in a `resources` block at "/books/:book_id", and `use` in a
      # `member` block at "/books/:id", so member routes did not run the resources block's
      # middleware. Now each block is a scope, nested in the resources block's scope.
      #
      #   resources :books do
      #     use Deny
      #     member { use Tag, "m"; post "/publish", to: "publish" }
      #     collection { get "/search", to: "search" }
      #     resources :reviews
      #   end
      let(:app) do
        ep = method(:endpoint)
        build do
          use Chain::Tag, "/"
          scope do
            get "/books", to: ep.("INDEX")
            get "/books/:id", to: ep.("SHOW")
            get "/books/:id/edit", to: ep.("EDIT")
            use Chain::Deny, "/books"
            scope { use Chain::Tag, "m"; post "/books/:id/publish", to: ep.("PUBLISH") }
            scope { get "/books/search", to: ep.("SEARCH") }
            get "/books/:book_id/reviews", to: ep.("REVIEWS")
          end
        end
      end

      it "runs the resources block's middleware for member routes" do
        expect(call(app, "/books/1")).to eq [401, "DENIED /books chain=/"]
        expect(call(app, "/books/1/edit")).to eq [401, "DENIED /books chain=/"]
        expect(call(app, "/books/1/publish", method: "POST")).to eq [401, "DENIED /books chain=/"]
      end

      it "runs the resources block's middleware for collection and nested routes" do
        expect(call(app, "/books/search")).to eq [401, "DENIED /books chain=/"]
        expect(call(app, "/books/1/reviews")).to eq [401, "DENIED /books chain=/"]
      end

      it "runs the resources block's middleware for the index route" do
        expect(call(app, "/books")).to eq [401, "DENIED /books chain=/"]
      end
    end

    describe "routers inside routers" do
      let(:inner_routes) do
        ep = method(:endpoint)
        proc do
          get "/admin", to: ep.("INNER_ADMIN")
          get "/admin/x", to: ep.("INNER_ADMIN_X")
        end
      end

      let(:inner) { Hanami::Router.new(&inner_routes) }

      it "lets a mounted router call its own routes" do
        inner = self.inner
        app = build do
          use Chain::Tag, "/"
          scope("admin") { use Chain::Tag, "/admin"; mount inner, at: "/app" }
        end

        expect(call(app, "/admin/app/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,/admin"]
      end

      it "runs the outer route's middleware again when outer middleware calls the next app again, after a mounted router with its own middleware" do
        retry_once = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) do |env|
            @app.call(env)
          rescue RuntimeError
            @app.call(env)
          end
        end
        attempts = 0
        flaky = lambda do |env|
          raise "try again" if (attempts += 1) == 1

          [200, {}, ["OK chain=#{env["test.chain"].join(",")}"]]
        end
        inner = build do
          use Chain::Tag, "inner /"
          scope("s") { use Chain::Tag, "inner /s"; get "/x", to: flaky }
        end
        app = build do
          scope("admin") { use retry_once; use Chain::Tag, "/admin"; mount inner, at: "/app" }
        end

        expect(call(app, "/admin/app/s/x"))
          .to eq [200, "OK chain=/admin,inner /,inner /s,/admin,inner /,inner /s"]
      end

      it "lets a mounted router with its own middleware call its own routes" do
        ep = method(:endpoint)
        inner = build do
          use Chain::Tag, "inner /"
          scope("admin") { use Chain::Tag, "inner /admin"; get "/x", to: ep.("INNER_ADMIN_X") }
          scope(":id") { use Chain::Tag, "inner /:id" }
        end
        app = build { use Chain::Tag, "/"; mount inner, at: "/app" }

        expect(call(app, "/app/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,inner /,inner /admin"]
      end

      it "lets a mounted router with root-only middleware call its own routes" do
        inner = Hanami::Router.new(&inner_routes)
        inner.use(Chain::Tag, "inner /")
        inner.freeze
        app = build do
          use Chain::Tag, "/"
          scope("admin") { use Chain::Tag, "/admin"; mount inner, at: "/" }
        end

        expect(call(app, "/admin/admin/x")).to eq [200, "INNER_ADMIN_X chain=/,/admin,inner /"]
      end

      it "lets a router used as a plain endpoint call its own routes" do
        inner = self.inner
        app = build do
          use Chain::Tag, "/"
          scope("admin") do
            use Chain::Tag, "/admin"
            get "/*rest", to: Rack::URLMap.new("/admin" => inner)
          end
        end

        expect(call(app, "/admin/admin")).to eq [200, "INNER_ADMIN chain=/,/admin"]
      end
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
end

# frozen_string_literal: true

require "rack"
require "rack/utils"

# @see Hanami::Router
module Hanami
  # Rack compatible, lightweight and fast HTTP Router.
  #
  # @since 0.1.0
  class Router
    require "hanami/router/version"
    require "hanami/router/constants"
    require "hanami/router/errors"
    require "hanami/router/segment"
    require "hanami/router/redirect"
    require "hanami/router/prefix"
    require "hanami/router/params"
    require "hanami/router/trie"
    require "hanami/router/block"
    require "hanami/router/route"
    require "hanami/router/url_helpers"
    require "hanami/router/globbed_path"
    require "hanami/router/mounted_path"
    require "hanami/router/rack_utils"
    require "hanami/router/formatter"
    require "hanami/router/match"
    require "hanami/router/scope"

    # URL helpers for other Hanami integrations
    #
    # @api private
    # @since 2.0.0
    attr_reader :url_helpers

    # Returns the routes defined on this router, in the order they were defined.
    #
    # Each GET route is followed by the HEAD route the router generates for it. Routes defined
    # within a {#scope}, or under a router prefix, have their full prefixed path.
    #
    # The returned array is frozen. Once the router is frozen, every call returns the same array.
    #
    # To render the routes, pass them to a formatter, such as {Formatter::HumanFriendly} or
    # {Formatter::CSV}.
    #
    # @return [Array<Hanami::Router::Route>]
    #
    # @example
    #   router = Hanami::Router.new do
    #     get "/books/:id", to: "books.show", as: :book
    #   end
    #
    #   router.routes.map { |route| "#{route.http_method} #{route.path}" }
    #   # => ["GET /books/:id", "HEAD /books/:id"]
    #
    # @since 3.1.0
    # @api public
    def routes
      @routes.frozen? ? @routes : @routes.dup.freeze
    end

    # Returns the given block as it is.
    #
    # @param blk [Proc] a set of route definitions
    #
    # @return [Proc] the given block
    #
    # @since 0.5.0
    #
    # @example
    #   # apps/web/config/routes.rb
    #   Hanami::Router.define do
    #     get "/", to: ->(*) { ... }
    #   end
    def self.define(&blk)
      blk
    end

    # Initialize the router
    #
    # @param base_url [String] the base URL where the HTTP application is
    #   deployed
    # @param prefix [String] the relative URL prefix where the HTTP application
    #   is deployed
    # @param resolver [#call(path, to)] a resolver for route endpoints
    # @param block_context [Hanami::Router::Block::Context)
    # @param not_found [#call(env)] default handler when route is not matched
    # @param blk [Proc] the route definitions
    #
    # @since 0.1.0
    #
    # @return [Hanami::Router]
    #
    # @example Base usage
    #   require "hanami/router"
    #
    #   Hanami::Router.new do
    #     get "/", to: ->(*) { [200, {}, ["OK"]] }
    #   end
    def initialize(base_url: DEFAULT_BASE_URL, prefix: DEFAULT_PREFIX, resolver: DEFAULT_RESOLVER, not_allowed: NOT_ALLOWED, not_found: NOT_FOUND, block_context: nil, &blk) # rubocop:disable Layout/LineLength
      # TODO: verify if Prefix can handle both name and path prefix
      @path_prefix = Prefix.new(prefix)
      @name_prefix = Prefix.new("")
      @url_helpers = UrlHelpers.new(base_url)
      @base_url = base_url
      @resolver = resolver
      @not_allowed = not_allowed
      @not_found = not_found
      @block_context = block_context
      @fixed = {}
      @variable = {}
      @globs_and_mounts = []
      @routes = []
      @http_method_lists = {}
      @scope = @root_scope = Scope.new(method(:dispatch))
      # The match for a request that no route matches, and no scope's path covers: it runs only the
      # root middleware (see #unrouted).
      @unrouted_root_match = Match.new(nil, nil, @root_scope).freeze
      # The Rack app that routes a request, for the root middleware to call (see #call).
      @routing_app = method(:route)
      @blk = blk
      instance_eval(&blk) if blk
    end

    # Freezes the router, along with its {#routes}.
    #
    # Also builds the middleware given to {#use}, so that it is not built while serving requests.
    #
    # @return [self]
    #
    # @since 2.0.0
    # @api public
    def freeze
      return self if frozen?

      @routes.freeze
      @root_app = @root_scope.build_around(@routing_app)
      @root_scope.each_scope(&:freeze)
      unrouted_matches
      super
    end

    # Resolve the given Rack env to a registered endpoint and invokes it.
    #
    # 1. The middleware given to {#use} outside any {#scope} runs first, for every request, as Rack
    #    middleware in front of the router would. It may change the request, and the router routes
    #    the changed request. For example, `Rack::MethodOverride` here lets HTML forms send PUT,
    #    PATCH and DELETE requests.
    # 2. The router matches the request to a route, once.
    # 3. It runs the middleware of the route's scope and every enclosing scope, outermost first,
    #    and then the route's endpoint.
    #
    # A request that matches no route runs the middleware of the deepest scope whose path matches
    # the request's path, if any, and then responds as not allowed (405) or not found (404).
    #
    # Middleware in a scope runs after the route is chosen, so it cannot change the route. The
    # endpoint is always the one that matched, and gets the params from the path as it matched.
    # Middleware in a scope that changes the request's method gets a not allowed response instead
    # of the endpoint.
    #
    # @param env [Hash] a Rack env
    #
    # @return [Array] a finalized Rack env response
    #
    # @since 0.1.0
    def call(env)
      # For performance: a frozen router keeps its root middleware from #freeze, which saves a
      # method call on every request.
      app = frozen? ? @root_app : @root_scope.build_around(@routing_app)
      app ? app.call(env) : route(env)
    end

    # Adds a middleware for the routes in the current scope, or, outside any scope, for the router.
    #
    # Outside any {#scope}, the middleware runs for every request, before the router chooses a
    # route, as Rack middleware in front of the router would. It can change the request (its path or
    # method, for example), and the router routes the changed request.
    #
    # Inside a scope, the middleware runs for every route, mount and globbed route defined in the
    # current {#scope} block, or in blocks nested in it, whether they are defined before or after
    # this call. It runs after the route is chosen, after the middleware of enclosing scopes, and
    # before the route's endpoint.
    #
    # Opening a scope again, with the same path inside the same enclosing scope, adds to the same
    # scope: its middleware runs for the routes in all its blocks. The middleware does not run for
    # routes defined outside the scope's blocks, even if their paths start with the scope's path.
    #
    # The arguments are the same as for `Rack::Builder#use`. Each middleware is built once, when the
    # router is frozen or serves its first request for a route in the scope. Add all middleware
    # before then.
    #
    # @raise [FrozenError] if the router is frozen, or if the scope's middleware is already built
    #
    # @param middleware [Class] the middleware class
    # @param args [Array] arguments for the middleware's `.new`
    # @param kwargs [Hash] keyword arguments for the middleware's `.new`
    # @param blk [Proc] a block for the middleware's `.new`
    #
    # @return [self]
    #
    # @since 3.1.0
    # @api public
    #
    # @example
    #   Hanami::Router.new do
    #     use Rack::Head
    #
    #     scope "admin" do
    #       use AdminAuthentication
    #       get "/", to: ->(*) { [200, {}, ["Dashboard"]] }
    #     end
    #   end
    def use(middleware, *args, **kwargs, &blk)
      raise_if_frozen

      @scope.use(middleware, *args, **kwargs, &blk)
      self
    end

    # Returns the scope for routes defined now: the scope of the innermost {#scope} block, or the
    # root scope.
    #
    # @return [Hanami::Router::Scope]
    #
    # @api private
    def current_scope
      @scope
    end

    # Returns the root scope, whose middleware runs for every request before routing.
    #
    # @return [Hanami::Router::Scope]
    #
    # @api private
    attr_reader :root_scope

    # Defines a named root route (a GET route for "/")
    #
    # @param to [#call] the Rack endpoint
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.7.0
    #
    # @see #get
    # @see #path
    # @see #url
    #
    # @example Proc endpoint
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new do
    #     root to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
    #   end
    #
    # @example Block endpoint
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new do
    #     root do
    #       "Hello from Hanami!"
    #     end
    #   end
    #
    # @example URL helpers
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new(base_url: "https://hanamirb.org") do
    #     root do
    #       "Hello from Hanami!"
    #     end
    #   end
    #
    #   router.path(:root) # => "/"
    #   router.url(:root)  # => #<URI::HTTPS https://hanamirb.org>
    def root(to: nil, &blk)
      get(ROOT_PATH, to: to, as: :root, &blk)
    end

    # Defines a route that accepts GET requests for the given path.
    # It also defines a route to accept HEAD requests.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #initialize
    # @see #path
    # @see #url
    #
    # @example Proc endpoint
    #   require "hanami/router"
    #
    #   Hanami::Router.new do
    #     get "/", to: ->(*) { [200, {}, ["OK"]] }
    #   end
    #
    # @example Block endpoint
    #   require "hanami/router"
    #
    #   Hanami::Router.new do
    #     get "/" do
    #       "OK"
    #     end
    #   end
    #
    # @example Named route
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new do
    #     get "/", to: ->(*) { [200, {}, ["OK"]] }, as: :welcome
    #   end
    #
    #   router.path(:welcome) # => "/"
    #   router.url(:welcome)  # => #<URI::HTTP http://localhost/>
    #
    # @example Named route with prefix inside scope
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new do
    #     scope "backend" do
    #       scope "admin", as: :secret do
    #         get "/cats/new", to: ->(*) { [200, {}, ["OK"]] }, as: [:new, :cat]
    #       end
    #     end
    #   end
    #
    #   router.path(:new_backend_secret_cat) # => "/backend/admin/cats/new
    #
    # @example Constraints
    #   require "hanami/router"
    #
    #   Hanami::Router.new do
    #     get "/users/:id", to: ->(*) { [200, {}, ["OK"]] }, id: /\d+/
    #   end
    def get(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::GET, path, to, as, constraints, also_head: true, &blk)
    end

    if defined?(::Rack::QUERY)
      # Defines a route that accepts QUERY requests for the given path.
      #
      # @param path [String] the relative URL to be matched
      # @param to [#call] the Rack endpoint
      # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
      #   to add a prefix to the name when nested within scopes.
      # @param constraints [Hash] a set of constraints for path variables
      # @param blk [Proc] the anonymous proc to be used as endpoint for the route
      #
      # @since 3.1.0
      def query(path, to: nil, as: nil, **constraints, &blk)
        add_route(::Rack::QUERY, path, to, as, constraints, &blk)
      end
    end

    # Defines a route that accepts POST requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def post(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::POST, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts PATCH requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def patch(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::PATCH, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts PUT requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def put(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::PUT, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts DELETE requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def delete(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::DELETE, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts TRACE requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def trace(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::TRACE, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts OPTIONS requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def options(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::OPTIONS, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts LINK requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def link(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::LINK, path, to, as, constraints, &blk)
    end

    # Defines a route that accepts UNLINK requests for the given path.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param constraints [Hash] a set of constraints for path variables
    # @param blk [Proc] the anonymous proc to be used as endpoint for the route
    #
    # @since 0.1.0
    #
    # @see #get
    # @see #initialize
    # @see #path
    # @see #url
    def unlink(path, to: nil, as: nil, **constraints, &blk)
      add_route(::Rack::UNLINK, path, to, as, constraints, &blk)
    end

    # Defines a route that redirects the incoming request to another path.
    #
    # `code:` is required. For the common cases, prefer {#permanent_redirect} (301)
    # or {#temporary_redirect} (302). Use this method when you need a less common
    # redirect code such as 303 See Other, 307 Temporary Redirect, or 308 Permanent Redirect.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    # @param code [Integer] the HTTP status code to use for the redirect (e.g. 303, 307, 308)
    #
    # @raise [Hanami::Router::UnknownHTTPStatusCodeError] when an unknown redirect code is given
    #
    # @since 0.1.0
    #
    # @see #redirect_permanent
    # @see #redirect_temporary
    def redirect(path, code:, to: nil, as: nil)
      get(path, to: _redirect(to, code), as: as)
    end

    # Defines a route that permanently redirects the incoming request to another path.
    #
    # Issues a 301 Moved Permanently response, indicating that the resource has moved to
    # a new location and all future requests should use the new URL.
    #
    # NOTE: Browsers cache permanent redirects aggressively. Once a client has followed
    # a 301, it may not re-request the original URL, making the redirect hard to undo
    # without clearing the browser cache. Prefer {#redirect_temporary} when in doubt.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    #
    # @raise [Hanami::Router::UnknownHTTPStatusCodeError] when an unknown redirect code is given
    #
    # @since 3.0.0
    #
    # @see #redirect
    # @see #redirect_temporary
    def redirect_permanent(path, to: nil, as: nil)
      get(path, to: _redirect(to, PERMANENT_REDIRECT_CODE), as: as)
    end

    # Defines a route that temporarily redirects the incoming request to another path.
    #
    # Issues a 302 Found response, indicating that the resource is temporarily available
    # at a different URL and future requests should continue to use the original URL.
    #
    # @param path [String] the relative URL to be matched
    # @param to [#call] the Rack endpoint
    # @param as [Symbol, Array<Symbol>] a unique name for the route, or a ["prefix", "name"] array,
    #   to add a prefix to the name when nested within scopes.
    #
    # @raise [Hanami::Router::UnknownHTTPStatusCodeError] when an unknown redirect code is given
    #
    # @since 3.0.0
    #
    # @see #redirect
    # @see #redirect_permanent
    def redirect_temporary(path, to: nil, as: nil)
      get(path, to: _redirect(to, TEMPORARY_REDIRECT_CODE), as: as)
    end

    # Defines a routing scope. Routes defined in the context of a scope,
    # inherit the given path as path prefix and as a named routes prefix.
    #
    # Middleware given to {#use} inside the block runs only for the routes defined in this scope's
    # blocks (see {#use}). Opening a scope again, with the same path inside the same scope, adds to
    # it, so its middleware runs for the routes in all its blocks.
    #
    # Without a path, the block groups routes without changing their paths, and has middleware of
    # its own: a scope without a path is never shared with another block.
    #
    # @param path [String, nil] the scope path to be used as a path prefix, or nil for none
    # @param as: [String, Symbol] the name prefix to use for nested routes
    # @param blk [Proc] the routes definitions withing the scope
    #
    # @since 2.0.0
    #
    # @see #path
    # @see #use
    #
    # @example
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new do
    #     scope "v1" do
    #       get "/users", to: ->(*) { ... }, as: :users
    #     end
    #   end
    #
    #   router.path(:v1_users) # => "/v1/users"
    #
    # @example Middleware for some of a scope's routes
    #   Hanami::Router.new do
    #     scope "admin" do
    #       get "/login", to: ->(*) { ... }
    #
    #       scope do
    #         use AdminAuthentication
    #         get "/dashboard", to: ->(*) { ... }
    #       end
    #     end
    #   end
    def scope(path = nil, as: nil, &blk)
      path_prefix = @path_prefix
      name_prefix = @name_prefix
      scope = @scope

      begin
        @path_prefix = @path_prefix.join(path.to_s) if path
        @name_prefix = @name_prefix.join((as || path).to_s) if as || path
        @scope = new_scope(scope, path_prefix)
        instance_eval(&blk)
      ensure
        @path_prefix = path_prefix
        @name_prefix = name_prefix
        @scope = scope
      end
    end

    # Mount a Rack application at the specified path.
    # All the requests starting with the specified path, will be forwarded to
    # the given application.
    #
    # All the other methods (eg `#get`) support callable objects, but they
    # restrict the range of the acceptable HTTP verb. Mounting an application
    # with #mount doesn't apply this kind of restriction at the router level,
    # but let the application to decide.
    #
    # @param app [#call] a class or an object that responds to #call
    # @param at [String] the relative path where to mount the app
    # @param constraints [Hash] a set of constraints for path variables
    #
    # @since 0.1.1
    #
    # @example
    #   require "hanami/router"
    #
    #   Hanami::Router.new do
    #     mount MyRackApp.new, at: "/foo"
    #   end
    def mount(app, at:, **constraints)
      raise_if_frozen

      path = prefixed_path(at)
      prefix = Segment.fabricate(path, **constraints)

      @globs_and_mounts << MountedPath.new(prefix, @resolver.call(path, app), @scope)
      @routes << Route.new(http_method: "*", path:, to: app, constraints:)
    end

    # Generate an relative URL for a specified named route.
    # The additional arguments will be used to compose the relative URL - in
    #   case it has tokens to match - and for compose the query string.
    #
    # @param name [Symbol] the route name
    #
    # @return [String]
    #
    # @raise [Hanami::Router::MissingRouteError] when the router fails to
    #   recognize a route, because of the given arguments.
    #
    # @since 0.1.0
    #
    # @see #url
    #
    # @example
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new(base_url: "https://hanamirb.org") do
    #     get "/login", to: ->(*) { ... }, as: :login
    #     get "/:name", to: ->(*) { ... }, as: :framework
    #   end
    #
    #   router.path(:login)                          # => "/login"
    #   router.path(:login, return_to: "/dashboard") # => "/login?return_to=%2Fdashboard"
    #   router.path(:framework, name: "router")      # => "/router"
    def path(name, variables = {})
      url_helpers.path(name, variables)
    end

    # Generate an absolute URL for a specified named route.
    # The additional arguments will be used to compose the relative URL - in
    #   case it has tokens to match - and for compose the query string.
    #
    # @param name [Symbol] the route name
    #
    # @return [URI::HTTP, URI::HTTPS]
    #
    # @raise [Hanami::Router::MissingRouteError] when the router fails to
    #   recognize a route, because of the given arguments.
    #
    # @since 0.1.0
    #
    # @see #path
    #
    # @example
    #   require "hanami/router"
    #
    #   router = Hanami::Router.new(base_url: "https://hanamirb.org") do
    #     get "/login", to: ->(*) { ... }, as: :login
    #     get "/:name", to: ->(*) { ... }, as: :framework
    #   end
    #
    #   router.url(:login)                          # => #<URI::HTTPS https://hanamirb.org/login>
    #   router.url(:login, return_to: "/dashboard") # => #<URI::HTTPS https://hanamirb.org/login?return_to=%2Fdashboard>
    #   router.url(:framework, name: "router")      # => #<URI::HTTPS https://hanamirb.org/router>
    def url(name, variables = {})
      url_helpers.url(name, variables)
    end

    # Recognize the given env, path, or name and return a route for testing
    # inspection.
    #
    # If the route cannot be recognized, it still returns an object for testing
    # inspection.
    #
    # @overload recognize(path, options = {})
    #   Recognizes a request for the given path.
    #
    #   @param path [String] the request path
    #   @param options [Hash] options for the Rack env, such as `method:`
    #
    #   @return [Hanami::Routing::RecognizedRoute] the recognized route
    #
    #   @example Successful Path Recognition
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize("/books/23")
    #     route.verb      # => "GET" (default)
    #     route.routable? # => true
    #     route.params    # => {:id=>"23"}
    #
    #   @example Failing Recognition For Unknown Path
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize("/books")
    #     route.verb      # => "GET" (default)
    #     route.routable? # => false
    #
    #   @example Failing Recognition For Path With Wrong HTTP Verb
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize("/books/23", method: :post)
    #     route.verb      # => "POST"
    #     route.routable? # => false
    #
    # @overload recognize(name, variables = {}, options = {})
    #   Recognizes a request for the path of the given named route.
    #
    #   @param name [Symbol] the route name
    #   @param variables [Hash] the variables for the route's path
    #   @param options [Hash] options for the Rack env, such as `method:`
    #
    #   @return [Hanami::Routing::RecognizedRoute] the recognized route
    #
    #   @example Successful Named Route Recognition
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize(:book, id: 23)
    #     route.verb      # => "GET" (default)
    #     route.routable? # => true
    #     route.params    # => {:id=>"23"}
    #
    #   @example Failing Recognition Named Route With Wrong Params
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize(:book)
    #     route.verb      # => "GET" (default)
    #     route.routable? # => false
    #
    #   @example Failing Recognition Named Route With Wrong HTTP Verb
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize(:book, {id: 1}, method: :post)
    #     route.verb      # => "POST"
    #     route.routable? # => false
    #     route.params    # => {:id=>"1"}
    #
    # @overload recognize(env)
    #   Recognizes a request for the given Rack env.
    #
    #   @param env [Hash] the Rack env
    #
    #   @return [Hanami::Routing::RecognizedRoute] the recognized route
    #
    #   @example Successful Rack Env Recognition
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize(Rack::MockRequest.env_for("/books/23"))
    #     route.verb      # => "GET" (default)
    #     route.routable? # => true
    #     route.params    # => {:id=>"23"}
    #
    #   @example Failing Recognition For Rack Env With Wrong HTTP Verb
    #     require "hanami/router"
    #
    #     router = Hanami::Router.new do
    #       get "/books/:id", to: ->(*) { ... }, as: :book
    #     end
    #
    #     route = router.recognize(Rack::MockRequest.env_for("/books/23", method: :post))
    #     route.verb      # => "POST"
    #     route.routable? # => false
    #
    # @since 0.5.0
    #
    # @see Hanami::Router#env_for
    # @see Hanami::Routing::RecognizedRoute
    def recognize(env, params = {}, options = {})
      require "hanami/router/recognized_route"

      # Route variables only apply to named routes, so for a path, treat a lone
      # hash as Rack env options: `recognize("/books", method: :post)`
      options, params = params, {} if env.is_a?(::String) && options.empty?

      env = env_for(env, params, options)
      match = lookup(env)
      match&.enter(env)

      RecognizedRoute.new(match&.endpoint, _env_with_params(env, match&.params))
    end

    # @since 2.0.0
    # @api private
    def fixed(env)
      path_info = env[::Rack::PATH_INFO]
      # Treat empty PATH_INFO as "/" for route matching. This allows root routes (defined as "/") to
      # match the empty PATH_INFO that is set for requests to a mount without a trailing slash.
      path_info = DEFAULT_PREFIX if path_info == EMPTY_STRING

      @fixed.dig(env[::Rack::REQUEST_METHOD], path_info)
    end

    # @since 2.0.0
    # @api private
    def variable(env)
      @variable[env[::Rack::REQUEST_METHOD]]&.find(env[::Rack::PATH_INFO])
    end

    # @since 2.1.0
    # @api private
    def globbed_or_mounted(env)
      @globs_and_mounts.each do |path|
        match = path.match(env)
        return match if match
      end

      nil
    end

    # @since 2.0.0
    # @api private
    def not_allowed(env)
      allowed_http_methods = _not_allowed_fixed(env) || _not_allowed_variable(env)
      return if allowed_http_methods.nil?

      @not_allowed.call(env, allowed_http_methods)
    end

    # @since 2.0.0
    # @api private
    def not_found(env)
      @not_found.call(env)
    end

    protected

    # Fabricate Rack env for the given Rack env, path or named route
    #
    # @param env [Hash, String, Symbol] Rack env, path or route name
    # @param options [Hash] a set of options for Rack env or route params
    # @param params [Hash] a set of params
    #
    # @return [Hash] Rack env
    #
    # @since 0.5.0
    # @api private
    #
    # @see Hanami::Router#recognize
    # @see http://www.rubydoc.info/github/rack/rack/Rack%2FMockRequest.env_for
    def env_for(env, params = {}, options = {})
      require "rack/mock"

      case env
      when ::String
        ::Rack::MockRequest.env_for(env, options)
      when ::Symbol
        begin
          url = path(env, params)
          return env_for(url, params, options) # rubocop:disable Style/RedundantReturn
        rescue Hanami::Router::MissingRouteError
          {} # Empty Rack env
        end
      else
        env
      end
    end

    private

    # @since 2.0.0
    # @api private
    DEFAULT_BASE_URL = "http://localhost"

    # @since 2.0.0
    # @api private
    DEFAULT_PREFIX = "/"

    # @since 2.0.0
    # @api private
    PREFIXED_NAME_SEPARATOR = "_"

    # @api private
    UNDERSCORED_NAME_REGEXP = /[-+~.]/

    # @since 2.0.0
    # @api private
    ROOT_PATH = "/"

    # @since 2.0.0
    # @api private
    EMPTY_STRING = ""

    # @api private
    EMPTY_HASH = {}.freeze

    # @since 2.0.0
    # @api private
    DEFAULT_RESOLVER = ->(_, to) { to }

    # @since 3.0.0
    # @api private
    PERMANENT_REDIRECT_CODE = 301

    # @since 3.0.0
    # @api private
    TEMPORARY_REDIRECT_CODE = 302

    # @since 2.0.0
    # @api private
    HTTP_STATUS_OK = 200

    # @since 2.0.0
    # @api private
    HTTP_STATUS_NOT_FOUND = 404

    # @since 2.0.0
    # @api private
    HTTP_BODY_NOT_FOUND = ::Rack::Utils::HTTP_STATUS_CODES.fetch(HTTP_STATUS_NOT_FOUND)

    # @since 2.0.0
    # @api private
    HTTP_BODY_NOT_FOUND_LENGTH = HTTP_BODY_NOT_FOUND.bytesize.to_s

    # @since 2.0.0
    # @api private
    HTTP_STATUS_NOT_ALLOWED = 405

    # @since 2.0.0
    # @api private
    HTTP_BODY_NOT_ALLOWED = ::Rack::Utils::HTTP_STATUS_CODES.fetch(HTTP_STATUS_NOT_ALLOWED)

    # @since 2.0.0
    # @api private
    HTTP_BODY_NOT_ALLOWED_LENGTH = HTTP_BODY_NOT_ALLOWED.bytesize.to_s

    # @since 2.0.0
    # @api private
    HTTP_HEADER_LOCATION = Hanami::Router.rack_3? ? "location" : "Location"

    # @since 2.2.0
    # @api private
    HTTP_HEADER_ALLOW = Hanami::Router.rack_3? ? "allow" : "Allow"

    # @api private
    CONTENT_TYPE = "CONTENT_TYPE"

    # @api private
    FORM_URLENCODED_MEDIA_TYPE = "application/x-www-form-urlencoded"

    # Matches a content type with the form-urlencoded media type, in the same way as
    # `Rack::MediaType.type`: in any case, followed by optional whitespace or NUL characters (which
    # Rack strips with `rstrip!`), then `;`, `,`, or nothing.
    #
    # @api private
    FORM_URLENCODED_CONTENT_TYPE = %r{\Aapplication/x-www-form-urlencoded[\s\0]*(?:[;,]|\z)}i

    # @api private
    SEMICOLON_BYTE = ";".ord

    # @since 2.0.0
    # @api private
    ROUTE_VARIABLE_MATCHER = /:/

    # @since 2.0.0
    # @api private
    ROUTE_GLOBBED_MATCHER = /\*/

    # Default response when the route method was not allowed
    #
    # @api private
    # @since 2.1.0
    NOT_ALLOWED = -> (_, allowed_http_methods) {
      [
        HTTP_STATUS_NOT_ALLOWED,
        {
          ::Rack::CONTENT_LENGTH => HTTP_BODY_NOT_ALLOWED_LENGTH,
          HTTP_HEADER_ALLOW => allowed_http_methods.join(", ")
        },
        [HTTP_BODY_NOT_ALLOWED]
      ]
    }

    # Default response when no route was matched
    #
    # @api private
    # @since 2.0.0
    NOT_FOUND = ->(*) {
      [HTTP_STATUS_NOT_FOUND, {::Rack::CONTENT_LENGTH => HTTP_BODY_NOT_FOUND_LENGTH}, [HTTP_BODY_NOT_FOUND]]
    }

    # Routes the request: matches the route, and then runs the middleware of the route's scopes and
    # its endpoint, at the end of the root middleware chain (see {#call}).
    #
    # @api private
    def route(env)
      match = lookup(env) || unrouted(env)

      # For performance: a route without scope middleware (all routes, in many apps) skips the env
      # changes that middleware needs (see #call_middleware), so it costs no more than in a router
      # without middleware.
      return call_endpoint(env, match) unless (app = match.scope.app)

      call_middleware(app, env, match)
    end

    # Returns the {Match} for the request, or nil. Does not change the env.
    #
    # @since 2.0.0
    # @api private
    def lookup(env)
      fixed(env) || variable(env) || globbed_or_mounted(env)
    end

    # Returns the {Match} for a request that matches no route. It runs the middleware of the
    # deepest scope whose path matches the request's path on whole segments, as a mount matches, or
    # else of the root scope.
    #
    # This keeps middleware that guards a scope, such as an authentication redirect, working for
    # every path in the scope, so that responses for unknown paths look the same as for known ones.
    # Middleware of the root scope, such as error pages and static files, runs for every request.
    #
    # @api private
    def unrouted(env)
      matches = unrouted_matches
      return @unrouted_root_match if matches.empty?

      path_info = env[::Rack::PATH_INFO]
      encoded = path_info.include?("%") || path_info.include?("+")

      # For performance in apps with many scopes: check only the scopes that could match, rather
      # than every scope in turn, for each request that matches no route (every 404 and 405). A
      # scope with a fixed path can only match a path that starts with the same first segment, so
      # check just those scopes (and the scopes with patterns). An encoded path's first segment may
      # be written differently, so check it against every scope.
      unless encoded
        matches = @unrouted_by_segment.fetch(first_segment(path_info), @unrouted_patterns)
      end

      found = matches.find { |match| match.scope.contains_path?(path_info, encoded) }
      found || @unrouted_root_match
    end

    # Returns a match for each scope that {#unrouted} may choose: those with their own middleware
    # and a path, deepest first. For performance, the matches are built once, so that requests that
    # match no route do not each allocate one.
    #
    # Of two scopes with paths of the same depth, the one nested inside more scopes comes first. So
    # a scope inside another at the same path (as Hanami opens for a resource's collection routes)
    # wins over the outer one, as it would for a deeper path.
    #
    # @api private
    def unrouted_matches
      return @unrouted_matches if frozen?

      @unrouted_matches = @root_scope.each_scope.select(&:serves_unrouted_requests?)
        .sort_by.with_index { |scope, index| [-scope.depth, -scope.nesting, index] }
        .map { |scope| Match.new(nil, nil, scope).freeze }
        .freeze

      index_unrouted_matches
      @unrouted_matches
    end

    # Groups the matches from {#unrouted_matches} by first path segment, so that {#unrouted} checks
    # only the scopes that could match a request's path. This is for performance in apps with many
    # scopes.
    #
    # For each first segment of a fixed scope path, stores the matches to check for a request path
    # with that first segment: the fixed scopes with that segment, and every scope with a pattern,
    # in the same order as {#unrouted_matches}. Other request paths check only the scopes with
    # patterns.
    #
    # @api private
    def index_unrouted_matches
      fixed, @unrouted_patterns = @unrouted_matches.partition { |match| match.scope.fixed_path? }
      @unrouted_patterns.freeze

      segments = fixed.map { |match| first_segment(match.scope.path) }.uniq
      @unrouted_by_segment = segments.to_h { |segment|
        matches = @unrouted_matches.select { |match|
          !match.scope.fixed_path? || first_segment(match.scope.path) == segment
        }
        [segment, matches.freeze]
      }.freeze
    end

    # Returns the first segment of a path, without slashes: "admin" for "/admin/users".
    #
    # @api private
    def first_segment(path)
      path[1, (path.index("/", 1) || path.length) - 1]
    end

    # Calls the outermost middleware chain for the match, with the match in the env for the chains
    # to read (see {ROUTE_MATCH} for why it goes in the env).
    #
    # A router mounted inside this one, or called by its middleware, puts its own match in the same
    # env. Restore this router's match when the call returns, so that middleware calling the next
    # app again (such as one that retries) still reaches this router's route, through all its
    # middleware.
    #
    # @api private
    def call_middleware(app, env, match)
      previous_match = env[ROUTE_MATCH]
      env[ROUTE_MATCH] = match

      app.call(env)
    ensure
      env[ROUTE_MATCH] = previous_match
    end

    # Calls the endpoint of the route that matched, at the end of the middleware chain.
    #
    # Only scopes call this, through the method object that #initialize gives the root scope
    # (`method(:dispatch)`), and that each scope passes on to the scopes inside it. The scopes
    # build their middleware chains themselves, and each chain ends by calling this. Giving the
    # scopes just this method, rather than the whole router, means a scope needs to know nothing
    # about the router except how to reach the endpoint.
    #
    # Middleware cannot change the route, so it cannot change the request's method to one the route
    # does not take either. Most often this is Rack::MethodOverride in a scope's middleware, which
    # acts after routing. The router responds as not allowed, rather than call an endpoint with a
    # method it was not matched for. A mount takes any method, so a mounted app routes the changed
    # request itself.
    #
    # @api private
    def dispatch(env, match)
      if match.endpoint && !match.accepts_method?(env[::Rack::REQUEST_METHOD])
        return @not_allowed.call(env, match.http_methods)
      end

      call_endpoint(env, match)
    end

    # Calls the matched route's endpoint, or, for a request that matched no route, responds as not
    # allowed or not found.
    #
    # @api private
    def call_endpoint(env, match)
      endpoint = match.endpoint
      return not_allowed(env) || not_found(env) unless endpoint

      match.enter(env)

      # Rack 3 no longer requires "rack.input" to be rewindable. Force input to be rewindable to
      # maintain Rack 2 behavior while we're still supporting both.
      if (input = env[::Rack::RACK_INPUT]) && !input.respond_to?(:rewind)
        env[::Rack::RACK_INPUT] = Rack::RewindableInput.new(input)
      end

      endpoint.call(_env_with_params(env, match.params)).to_a
    end

    # Returns the scope for a {#scope} block inside the given one: the scope opened before with the
    # same path, or a new one. A block that does not change the path gets a new scope.
    #
    # @api private
    def new_scope(parent, outer_prefix)
      path = @path_prefix.to_s
      parent.child(path == outer_prefix.to_s ? nil : path)
    end

    # Adds a route, and with `also_head: true`, the matching HEAD route, which shares its endpoint.
    #
    # @since 2.0.0
    # @api private
    def add_route(http_method, path, to, as, constraints, also_head: false, &blk)
      raise_if_frozen

      path = prefixed_path(path)
      endpoint = resolve_endpoint(path, to, blk)
      http_methods = http_methods_for(http_method, also_head)

      add_route_to_tables(http_methods, path, endpoint, constraints)

      as = prefixed_name(as) if as
      add_named_route(path, as) if as

      http_methods.each do |m|
        @routes << Route.new(http_method: m, path:, to: to || endpoint, as:, constraints:)
      end
    end

    # Returns the frozen list of HTTP methods for a route, such as `["GET", "HEAD"]` for a GET route.
    # The route keeps this list, to tell which methods it accepts.
    #
    # For performance, routes with the same methods get the same list. An app has thousands of
    # routes at most, but only a few different lists, so this saves keeping an array for each route.
    #
    # @api private
    def http_methods_for(http_method, also_head)
      http_methods = also_head ? [http_method, ::Rack::HEAD] : [http_method]
      @http_method_lists[http_methods] ||= http_methods.freeze
    end

    # Adds a route to the routing tables (fixed, variable, or globbed), for each of the given
    # methods.
    #
    # @api private
    def add_route_to_tables(http_methods, path, endpoint, constraints)
      if globbed?(path)
        http_methods.each { |m| add_globbed_route(m, http_methods, path, endpoint, constraints) }
      elsif variable?(path)
        # The match for the route, without params. Each request gets a copy with its own params.
        route = Match.new(endpoint, nil, @scope, http_methods).freeze
        # For performance, the tries for each of the route's methods share one leaf, so the route's
        # pattern is compiled and kept in memory only once.
        leaf = Leaf.new(path, route, constraints)
        http_methods.each { |m| add_variable_route(m, path, leaf) }
      else
        # Each request that matches a fixed route gets this same match. This is for performance:
        # matching a fixed route, the commonest kind, allocates nothing.
        match = Match.new(endpoint, EMPTY_HASH, @scope, http_methods).freeze
        http_methods.each { |m| add_fixed_route(m, path, match) }
      end
    end

    # @since 2.0.0
    # @api private
    def resolve_endpoint(path, to, blk)
      (to || blk) or raise MissingEndpointError.new(path)
      to = Block.new(@block_context, blk) if to.nil?

      @resolver.call(path, to)
    end

    # @since 2.0.0
    # @api private
    def add_globbed_route(http_method, http_methods, path, to, constraints)
      @globs_and_mounts << GlobbedPath.new(
        http_method, Segment.fabricate(path, **constraints), to, @scope, http_methods
      )
    end

    # @since 2.0.0
    # @api private
    def add_variable_route(http_method, path, leaf)
      @variable[http_method] ||= Trie.new
      @variable[http_method].add(path, leaf)
    end

    # @since 2.0.0
    # @api private
    def add_fixed_route(http_method, path, match)
      @fixed[http_method] ||= {}
      @fixed[http_method][path] = match
    end

    # @since 2.0.0
    # @api private
    def add_named_route(path, name)
      @url_helpers.add(name, path)
    end

    # @since 2.0.0
    # @api private
    def variable?(path)
      ROUTE_VARIABLE_MATCHER.match?(path)
    end

    # @since 2.0.0
    # @api private
    def globbed?(path)
      ROUTE_GLOBBED_MATCHER.match?(path)
    end

    # Raises before a route is added to a frozen router.
    #
    # Freezing the router does not freeze its routing tables, so without this check a route would
    # be added to them, and so start serving requests, before {#routes} raised on being changed.
    #
    # @raise [FrozenError] if the router is frozen
    #
    # @since 3.1.0
    # @api private
    def raise_if_frozen
      raise FrozenError.new("can't modify frozen #{self.class}", receiver: self) if frozen?
    end

    # @since 2.0.0
    # @api private
    def prefixed_path(path)
      # Intern the path so every use of it shares a single string. This includes the routing tables,
      # such as the hash keys in {#add_fixed_route}, and each route we record for {#routes}. This
      # means a route defined for several HTTP methods (including the HEAD added for every GET) then
      # keeps just one copy of its path.
      -@path_prefix.join(path).to_s
    end

    # @api private
    def prefixed_name(name)
      prefix, suffix = name_parts(name)
      parts = [prefix, @name_prefix.relative_join(suffix, PREFIXED_NAME_SEPARATOR)]

      normalized_name(parts.compact.reject(&:empty?).join(PREFIXED_NAME_SEPARATOR))
    end

    # Returns a [prefix, suffix] array for a given route name.
    #
    # @api private
    def name_parts(name)
      name = Array(name)

      if name.size < 2
        [nil, name.first&.to_s]
      else
        [name.first&.to_s, name[1..].join("_")]
      end
    end

    # @api private
    def normalized_name(name)
      name.gsub(UNDERSCORED_NAME_REGEXP, "_").to_sym
    end

    # @since 2.0.0
    # @api private
    def _redirect(to, code)
      body = ::Rack::Utils::HTTP_STATUS_CODES.fetch(code) do
        raise UnknownHTTPStatusCodeError.new(code)
      end

      destination = if to.is_a?(URI)
                      to.to_s
                    elsif to.start_with?("http://") || to.start_with?("https://")
                      to
                    else
                      prefixed_path(to)
                    end
      Redirect.new(destination, code, ->(*) { [code, {HTTP_HEADER_LOCATION => destination}, [body]] })
    end

    # Sets the params for the endpoint: those from earlier middleware, then those from the query
    # string, the request body and the path, with symbol keys. Each source overrides the ones
    # before it, in the same order as {Params#to_h}.
    #
    # @api private
    def _env_with_params(env, params) # rubocop:disable Metrics/PerceivedComplexity
      # The router captures path params with symbol keys, into a new hash for each request (or a
      # frozen empty hash for a fixed route), so the hash can be given to the endpoint as it is.
      path_params = params.nil? || params.empty? ? nil : params

      # In a mounted router, the path params also hold those from the mount prefix. Merge them all,
      # so a query or body param cannot replace a path param from the mount.
      params = _set_path_params(env, path_params)

      earlier = env[PARAMS]
      query_string = env[::Rack::QUERY_STRING]
      no_query = query_string.nil? || query_string.empty?

      # For performance: most requests have no earlier params, no query string and no body (a
      # request without a content type has no body), so there is nothing to parse. Return a copy of
      # all the path params, the same as the full path below would give. They already have symbol
      # keys and are flat Strings (or nil), so a shallow copy is enough to keep the two hashes apart.
      if earlier.nil? && no_query && env[CONTENT_TYPE].nil?
        env[PARAMS] = params.empty? ? {} : params.dup
        return env
      end

      query = no_query ? EMPTY_HASH : _parse_query(query_string)

      env[PARAMS] = _request_params(env, query, params, earlier)
      env
    end

    # Sets the path params for the endpoint, given as a Hash with symbol keys, or nil if there are
    # none. Returns all the path params now in the env.
    #
    # A mounted app or nested router routes the request again, with its own path params. Add these
    # to the path params from the outer router, so a param in a mount prefix (such as
    # `/stations/:station_id`) and a param in the inner route (such as `:id`) are both present.
    #
    # @api private
    def _set_path_params(env, path_params)
      existing = env[PATH_PARAMS]

      env[PATH_PARAMS] =
        if path_params.nil?
          existing || {}
        elsif existing
          existing.merge(path_params)
        else
          path_params
        end
    end

    # Returns combined params from earlier middleware (if any), the query string, the request body
    # and the path, with symbol keys. Each source overrides the ones before it.
    #
    # @api private
    def _request_params(env, query, params, earlier)
      query_and_body =
        if (body = _parsed_body_params(env))
          # A body parser can give Symbol keys, so symbolize the query string and body params each
          # on their own, so that the body's override the query string's of the same name.
          _merge_symbolized(_merge_symbolized(nil, query), body)
        else
          _query_and_form_params(env, query)
        end

      # If the path params are the only params, return a copy of them. This happens for a body that
      # the router does not parse, such as JSON without a body parser, or a multipart body.
      return params.dup if earlier.nil? && query_and_body.nil?

      request_params = _merge_symbolized(nil, earlier)
      request_params = request_params ? request_params.merge!(query_and_body || EMPTY_HASH) : query_and_body

      Params.merge_path_params(request_params || {}, params)
    end

    # Returns the query string and form-urlencoded body params, merged and with symbol keys, or nil
    # if there are none. The form's params override the query string's of the same name.
    #
    # For performance: Rack gives both String keys, so merge them first, then symbolize them once,
    # rather than symbolizing each.
    #
    # @api private
    def _query_and_form_params(env, query)
      form = _form_urlencoded_body(env)
      merged =
        if form.empty? then query
        elsif query.empty? then form
        else form.merge!(query) { |_key, form_value, _query_value| form_value }
        end

      merged.empty? ? nil : Params.deep_symbolize(merged)
    rescue EncodingError
      # A key that is not valid UTF-8 can't become a symbol. Leave out only the params from the
      # source with that key. The merge above may have changed the form params, so parse them again.
      # This is rare.
      _merge_symbolized(_merge_symbolized(nil, query), _form_urlencoded_body(env))
    end

    # Returns the given params merged with the given source's params, with symbol keys, so the
    # source's params override params of the same name. Returns the source's params alone if there
    # are no params yet, or nil if there are none at all.
    #
    # Symbolizes each source on its own, before merging, so that a String key and a Symbol key for
    # the same name (such as `"title"` from the query string and `:title` from a body parser) are
    # the same key when merged.
    #
    # Leaves out a source with a key that is not valid UTF-8, since that key cannot become a symbol.
    # As with {#_parse_query}, this lets the request reach its endpoint, which can then decide how
    # to handle the bad key.
    #
    # @api private
    def _merge_symbolized(params, source)
      return params if source.nil? || source.empty?

      # A new Hash, so merging into it leaves the source unchanged.
      symbolized = Params.deep_symbolize(source)
      params ? params.merge!(symbolized) : symbolized
    rescue EncodingError
      params
    end

    # Returns the params from the body that a body parser parsed (such as JSON), or nil if no body
    # parser has parsed the body. Like {Params#body}, a parsed body that is not a Hash (such as a
    # JSON array) is given under {FALLBACK_PARAMS_KEY}.
    #
    # @api private
    def _parsed_body_params(env)
      return unless env.key?(ROUTER_PARSED_BODY)

      parsed_body = env[ROUTER_PARSED_BODY]
      parsed_body.is_a?(::Hash) ? parsed_body : {FALLBACK_PARAMS_KEY => parsed_body}
    end

    # Returns the params from a query string, or an empty hash if Rack cannot parse it.
    #
    # The router does not need the query string to route a request, so a query string it cannot
    # parse should not stop the request from reaching its endpoint. The endpoint can then parse the
    # query string itself (such as with {Params}, which raises {ParamsParsingError}) and decide how
    # to respond. Raising here instead would give an error before any endpoint could handle it.
    #
    # @api private
    def _parse_query(query_string)
      ::Rack::Utils.parse_nested_query(query_string)
    rescue *Params::PARSING_ERRORS
      {}
    end

    # Returns the params from a form body. Like {#_parse_query}, returns an empty hash if Rack
    # cannot parse it.
    #
    # @api private
    def _form_urlencoded_body(env)
      return EMPTY_HASH unless _form_urlencoded?(env)
      return EMPTY_HASH unless (input = env[::Rack::RACK_INPUT])

      input.rewind
      begin
        ::Rack::Utils.parse_nested_query(input.read)
      rescue *Params::PARSING_ERRORS
        EMPTY_HASH
      ensure
        input.rewind # leave the stream readable for downstream consumers
      end
    end

    # Returns true if the request's content type is a form-urlencoded body.
    #
    # Reads the media type from the content type the same way as Rack (and so {Params#body}), so
    # both agree on which bodies are forms.
    #
    # @api private
    def _form_urlencoded?(env)
      content_type = env[CONTENT_TYPE]
      return false unless content_type

      # For performance: most form content types are the media type alone, or followed directly by
      # `;` (such as `; charset=utf-8`). Check for these first, without allocating.
      if content_type.start_with?(FORM_URLENCODED_MEDIA_TYPE)
        next_byte = content_type.getbyte(FORM_URLENCODED_MEDIA_TYPE.bytesize)
        return true if next_byte.nil? || next_byte == SEMICOLON_BYTE
      end

      FORM_URLENCODED_CONTENT_TYPE.match?(content_type)
    end

    # @since 2.0.0
    # @api private
    def _not_allowed_fixed(env)
      found = []

      @fixed.each do |http_method, routes|
        next if routes.fetch(env[::Rack::PATH_INFO], nil).nil?

        found << http_method
      end

      return nil if found.empty?

      found
    end

    # @since 2.0.0
    # @api private
    def _not_allowed_variable(env)
      return if @variable.empty?

      # For performance, since this runs for every request that matches no route: split the path
      # once and look up the same segments in each HTTP method's trie, rather than splitting it
      # again for each method.
      path_info = env[::Rack::PATH_INFO]
      segments = Trie.segments(path_info)
      found = []

      @variable.each do |http_method, routes|
        next if routes.find(path_info, segments).nil?

        found << http_method
      end

      return nil if found.empty?

      found
    end
  end
end

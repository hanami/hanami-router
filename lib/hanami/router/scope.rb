# frozen_string_literal: true

require "rack/builder"

module Hanami
  class Router
    # A block of route definitions, and the middleware given to {Router#use} within it.
    #
    # The router has a root scope, and each {Router#scope} block opens a scope inside the current
    # one. Every route, mount and globbed route keeps a reference to the scope it was defined in.
    #
    # The root scope's middleware wraps the router: it runs for every request, before routing (see
    # {#build_around}). The middleware of other scopes wraps their routes: when a request matches a
    # route, the router runs the middleware of the route's scope and of every enclosing scope
    # (except the root), outermost first, and then the route's endpoint.
    #
    # The middleware belongs to the scope, not to a path. A scope's middleware applies to every
    # route defined in its blocks (or in blocks nested inside them), whether defined before or after
    # the {Router#use} call, and to no other routes, even ones with the same path prefix.
    #
    # Blocks with the same path inside the same scope share one scope, so a scope can be opened
    # again, and `use` in any of its blocks applies to the routes in all of them. Blocks that do not
    # change the path (a scope without a path, or `scope "/"`) each get a scope of their own.
    #
    # Each scope that has middleware builds it into a Rack app once (its "chain"). A nested scope's
    # chain holds only its own middleware: the enclosing scope's chain calls it, through a {Next}
    # app at the end of the middleware chain. This means each middleware is built exactly once,
    # however deeply scopes nest and however many routes they have. Chains are built when the router
    # is frozen, or else the first time they are needed.
    #
    # @api private
    class Scope
      # The scope's full path prefix, such as "/admin", or nil for the root scope and for scopes
      # that do not change the path (a scope without a path, or `scope "/"`).
      #
      # @return [String, nil]
      attr_reader :path

      # @param dispatch [#call] called with the env and the match at the end of the middleware
      #   chain, to call the endpoint of the route that matched (see {Router#dispatch})
      # @param parent [Scope, nil] the enclosing scope, or nil for the root scope
      # @param path [String, nil] see {#path}
      def initialize(dispatch, parent = nil, path = nil)
        @dispatch = dispatch
        @parent = parent
        @path = path
        @fixed_path = !path.nil? && !path.match?(PATTERN_CHARACTERS)
        @middleware = []
        @children = []
        @children_by_path = {}
      end

      # Returns the scope inside this one for the given path: the one opened before with the same
      # path, or else a new one. A nil path always gives a new scope.
      #
      # @param path [String, nil] see {#path}
      def child(path = nil)
        return @children_by_path[path] if @children_by_path.key?(path)

        scope = self.class.new(@dispatch, self, path)
        @children << scope
        @children_by_path[path] = scope if path
        scope
      end

      # Yields this scope and every scope inside it, each scope before the scopes inside it, in the
      # order they were opened.
      def each_scope(&blk)
        return enum_for(:each_scope) unless blk

        yield self
        @children.each { |child| child.each_scope(&blk) }
      end

      # Returns true if this is the router's root scope.
      def root?
        @parent.nil?
      end

      # Returns true if this scope's middleware can run for requests that match no route (see
      # {Router#unrouted}). For that, the scope needs a path to compare with the request path, and
      # middleware of its own to run.
      def serves_unrouted_requests?
        !@path.nil? && !@middleware.empty?
      end

      # Returns the number of segments in {#path}.
      def depth
        @path.to_s.count("/")
      end

      # Returns the number of scopes this scope is inside.
      def nesting
        @parent ? @parent.nesting + 1 : 0
      end

      # Returns true if {#path} has no variables or other pattern characters, so that it can be
      # compared with a request path as a string.
      def fixed_path?
        @fixed_path
      end

      # Returns true if the request path is this scope's path, or starts with it followed by a "/".
      # A mount at the scope's path would match the same request paths.
      #
      # The router uses this only for requests that match no route.
      #
      # @param path_info [String] the request path
      # @param encoded [Boolean] whether the request path has percent-encoded characters (or "+")
      def contains_path?(path_info, encoded)
        # For performance, since this runs for every request that matches no route: a fixed path
        # can be compared as a string, which is much faster than the matcher. Only an encoded path
        # needs the matcher, which accepts percent-encoded characters, as the router's own matching
        # does.
        if @fixed_path
          return true if path_info.start_with?(@path) && fixed_path_boundary?(path_info)
          return false unless encoded
        end

        return false unless matcher && (match = matcher.peek_match(path_info))

        matched = match.to_s
        MountedPath.segment_boundary?(matched, path_info[matched.length..])
      rescue Encoding::CompatibilityError, ArgumentError
        # Some request paths can't be compared with this scope's path at all: binary bytes beside a
        # non-ASCII scope path (`start_with?` raises Encoding::CompatibilityError), or bytes that
        # aren't valid in the path's encoding (the matcher raises ArgumentError). Such a path can
        # reach here when the router finds no route for it without raising, as a lookup in its fixed
        # routes does. Treat it as outside this scope, so the request gets a 404 rather than an
        # error.
        false
      end

      # Adds a middleware, to be built with the given arguments, like `Rack::Builder#use`.
      #
      # @raise [FrozenError] if this scope's middleware is already built
      def use(middleware, *args, **kwargs, &blk)
        # Middleware added now wouldn't be in the chains already built for this scope or the scopes
        # inside it, so it would never run. Raise instead.
        if @chains || defined?(@around)
          raise FrozenError.new(LATE_MIDDLEWARE_MESSAGE, receiver: self)
        end

        @middleware << [middleware, args, kwargs, blk]
        self
      end

      # Returns the Rack app that runs the middleware for routes in this scope, and then the
      # endpoint of the route that matched. Returns nil if neither this scope nor any enclosing
      # scope (other than the root) has middleware.
      def app
        # For performance: the router asks for this on every request, so a frozen scope keeps it
        # from #freeze.
        @built ? @app : chains.first
      end

      # Builds the Rack app that runs this scope's own middleware around the given app, and returns
      # it, or nil if this scope has no middleware.
      #
      # The router uses this for the root scope, with its routing as the app (see {Router#call}), so
      # the root middleware runs for every request, before the route is chosen, as Rack middleware
      # in front of the router would.
      #
      # The router calls this when it is frozen, and on every request to a router that is not
      # frozen. So the app is built on the first call, and the same app is returned after that.
      # From then on, no more middleware can be added (see {#use}).
      def build_around(app)
        return @around if defined?(@around)

        @around = (build(app) unless @middleware.empty?)
      end

      # Builds every chain now, so that a frozen router never builds them while serving requests.
      def freeze
        @app = chains.first
        @built = true
        @children.freeze
        @children_by_path.freeze
        matcher
        @middleware.freeze
        super
      end

      # Returns the chains to run, in order, for a request routed to this scope: one for each scope
      # from the root down to this one that has middleware, leaving out the root itself, whose
      # middleware runs before routing.
      def chains
        @chains ||= begin
          enclosing_chains = @parent ? @parent.chains : []

          if root? || @middleware.empty?
            enclosing_chains
          else
            [*enclosing_chains, build(Next.new(enclosing_chains.length, @dispatch))].freeze
          end
        end
      end

      private

      LATE_MIDDLEWARE_MESSAGE =
        "can't add middleware to a scope after the router has started using that scope's " \
        "middleware: call `use` while defining the routes, before the router is frozen or " \
        "serves requests"
      private_constant :LATE_MIDDLEWARE_MESSAGE

      # Characters that make a path a pattern, or that the matcher reads as encoded.
      PATTERN_CHARACTERS = /[:(*\\%+]/
      private_constant :PATTERN_CHARACTERS

      SLASH_BYTE = "/".ord
      private_constant :SLASH_BYTE

      # Returns true if a path that starts with this scope's fixed path continues on a segment
      # boundary, as {MountedPath.segment_boundary?} does. For performance, since this runs for
      # every request that matches no route, it reads the byte after the scope's path, rather than
      # copying the rest of the path.
      def fixed_path_boundary?(path_info)
        next_byte = path_info.getbyte(@path.bytesize)
        next_byte.nil? || next_byte == SLASH_BYTE || @path.end_with?("/")
      end

      def matcher
        return @matcher if defined?(@matcher)

        # Only scopes that serve requests that match no route compare their path with request
        # paths, so only they need a matcher. Building one for every scope would cost time and
        # memory for nothing.
        @matcher = (Segment.fabricate(@path) if serves_unrouted_requests?)
      rescue Mustermann::Error
        # Not a valid pattern, so no route in this scope can match either.
        @matcher = nil
      end

      # Builds this scope's own middleware around the given app.
      def build(app)
        builder = Rack::Builder.new
        @middleware.each do |middleware, args, kwargs, blk|
          builder.use(middleware, *args, **kwargs, &blk)
        end
        builder.run(app)
        builder.to_app
      end

      # The app at the end of a scope's chain. Calls the chain of the next scope towards the matched
      # route's own scope, or, when there is none, the endpoint.
      class Next
        def initialize(level, dispatch)
          @level = level
          @dispatch = dispatch
        end

        def call(env)
          # Middleware that calls the next app with a new env, without the match, would leave the
          # router to choose a route again, after the middleware for the request ran. That route's
          # own scope middleware might not have run, so fail instead.
          match = env[ROUTE_MATCH] or
            raise Error, format(MISSING_MATCH_MESSAGE, method_and_path: method_and_path(env))

          following = match.scope.chains[@level + 1]
          following ? following.call(env) : @dispatch.call(env, match)
        end

        private

        MISSING_MATCH_MESSAGE = <<~MSG.tr("\n", " ").strip
          Middleware called the next app with a new Rack env, so the router has lost the route it
          matched for %<method_and_path>s. Middleware added with `use` inside a `scope` runs after
          the router chooses the route, so it must call the next app with the env it was given
          (changing that env is fine). To send a request to a different route, such as an error
          page, do it in middleware outside any scope, which runs before routing.
        MSG
        private_constant :MISSING_MATCH_MESSAGE

        # Returns the request's method and path, such as "GET /admin/reports", for error messages.
        def method_and_path(env)
          "#{env[::Rack::REQUEST_METHOD]} #{env[::Rack::PATH_INFO]}".strip
        end
      end
      private_constant :Next
    end
  end
end

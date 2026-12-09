# frozen_string_literal: true

require "rack/builder"
require_relative "trie"

module Hanami
  module Middleware
    # Hanami Rack middleware stack
    #
    # Runs the middleware for a request's scope, and then calls the router.
    #
    # The mapping has a middleware stack for each scope path, such as "/" or "/admin". The stack for
    # a path should include the middleware of every shorter path that it starts with, as Hanami
    # builds it. For example, if "/" has `[A]` and "/admin" has `[B]`, then the mapping should have
    # `{"/" => [A], "/admin" => [A, B]}`.
    #
    # For each scope path, the app builds a "chain": a Rack app that runs that scope's stack and
    # then calls the router. Each request runs exactly one chain. Because the stacks include the
    # middleware of enclosing scopes, the chain for "/admin" runs both A and B.
    #
    # Usually the request path chooses the chain: the one for the deepest scope path that matches
    # it. Fixed segments must be equal (percent-encoded characters match), and variable segments
    # match any segment.
    #
    # Sometimes scopes that do not enclose each other both match the request path. For example,
    # "/api" and "/:locale" both match "/api/admin". Then the path alone cannot tell which scope's
    # middleware should run. In this case only, the app asks the router which route matches, and
    # runs the chain for the scope that contains that route (see {Trie#find_by_route}).
    #
    # If the root ("/") stack has `Rack::MethodOverride`, as Hanami adds it, the app applies it
    # before it asks the router, so that the route matches the method that the endpoint will see.
    # `Rack::MethodOverride` in another stack runs only in its own chain, after the scope is chosen.
    #
    # Middleware that changes the request's path or method after the scope is chosen is trusted: the
    # router routes the changed request, even to a route in a scope whose middleware did not run.
    # Rewrites meant to affect routing belong outside this app, for example in `config.ru`.
    #
    # @since 2.0.0
    # @api private
    class App
      # @param router [Hanami::Router]
      # @param mapping [Hash]
      #
      # @since 2.0.0
      # @api private
      def initialize(router, mapping)
        @trie = Hanami::Middleware::Trie.new(router)

        # Build one chain for each scope path: its middleware stack, wrapped around the router.
        mapping.each do |path, stack|
          builder = Rack::Builder.new

          stack.each do |middleware, args, kwargs, blk|
            builder.use(middleware, *args, **kwargs, &blk)
          end

          builder.run(router)

          @trie.add(path, builder.to_app.freeze)
        end

        @trie.freeze
        @inspector = router.inspector.freeze

        # The request path alone is usually enough to choose a chain. It can go wrong only when two
        # scope paths could both match a request without one being inside the other, such as "/api"
        # and "/:locale", which both match "/api/admin". We call these "competing" scopes. If there
        # are none, #call always chooses by path, and nothing else here is needed.
        #
        # Choosing by route needs a Hanami router, which can tell us the matched route. For any
        # other app, the request path alone chooses.
        @competing = @trie.competing? && router.respond_to?(:route_path)
        return unless @competing

        @router = router

        # When the chain is chosen by route, the route must match the method the endpoint will see.
        # Rack::MethodOverride (which Hanami adds to the root stack) turns a form's POST into PUT,
        # PATCH or DELETE, but only when the chain runs, which is after the chain is chosen. So keep
        # our own copy of it, to apply before asking the router.
        @method_override = method_override(mapping[Router::DEFAULT_PREFIX])
      end

      # @since 2.0.0
      # @api private
      def call(env)
        path = env[::Rack::PATH_INFO]
        return @trie.find(path).call(env) unless @competing && @trie.ambiguous?(path)

        # This request matches competing scopes, so the path alone can't tell which scope's
        # middleware should run. Apply any method override first (see #initialize), then ask the
        # router which route matches, and run the chain for the scope that route belongs to.
        @method_override&.call(env)
        @trie.find_by_route(@router.route_path(env), env[::Rack::PATH_INFO]).call(env)
      end

      # @since 2.0.0
      # @api private
      def to_inspect
        @inspector&.call.to_s
      end

      private

      # Builds our own copy of the Rack::MethodOverride (or subclass) in the root stack, if there is
      # one, so that #call can apply it before asking the router (see #initialize).
      #
      # It is built with the same arguments as in the stack, but with an app that just returns the
      # env, so calling it only changes the env. When the chain runs the stack's own copy later, it
      # changes nothing more, since the request is no longer a POST.
      def method_override(stack)
        return unless defined?(::Rack::MethodOverride)

        override_class, args, kwargs, blk = stack&.find { |klass, *| klass.is_a?(Class) && klass <= ::Rack::MethodOverride }
        override_class&.new(->(env) { env }, *args, **kwargs, &blk)
      end
    end
  end
end

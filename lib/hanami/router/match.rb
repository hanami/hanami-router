# frozen_string_literal: true

module Hanami
  class Router
    # The route that matched a request: everything the router needs to call its endpoint.
    #
    # - `endpoint`: the route's Rack app, or nil when no route matched
    # - `params`: the params captured from the path, with symbol keys
    # - `scope`: the {Scope} whose middleware runs before the endpoint
    # - `http_methods`: the request methods the route takes (such as GET and HEAD for a `get` route)
    #
    # For performance, a fixed route stores one frozen match, and returns it for every request, so
    # that matching a fixed route allocates nothing.
    #
    # @api private
    Match = Struct.new(:endpoint, :params, :scope, :http_methods) do
      # Returns a copy of this match with the given params. A variable route stores a match without
      # params, and each request gets a copy.
      def with_params(params)
        Match.new(endpoint, params, scope, http_methods)
      end

      # Changes the env as the endpoint should see it. Only a {MountMatch} changes anything: it sets
      # the `SCRIPT_NAME` and `PATH_INFO` for the mounted app.
      #
      # The router calls this only after the route's middleware has run, just before it calls the
      # endpoint, so that the middleware sees the request as it came in.
      def enter(env)
      end

      # Returns true if the route takes the given request method.
      def accepts_method?(http_method)
        http_methods.include?(http_method)
      end
    end

    # The {Match} for a mount, with the `SCRIPT_NAME` and `PATH_INFO` the mounted app should see.
    #
    # @api private
    MountMatch = Struct.new(:endpoint, :params, :scope, :script_name, :path_info) do
      def enter(env)
        env[::Rack::SCRIPT_NAME] = script_name
        env[::Rack::PATH_INFO] = path_info
      end

      # Returns true: a mount takes any request method, and the mounted app routes it itself.
      def accepts_method?(_http_method)
        true
      end
    end
  end
end

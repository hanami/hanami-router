# frozen_string_literal: true

module Hanami
  class Router
    class GlobbedPath
      # @param http_method [String] the request method this entry matches
      # @param http_methods [Array<String>] all the request methods the route takes (such as GET and
      #   HEAD for a `get` route), for the match
      def initialize(http_method, path, to, scope, http_methods)
        @http_method = http_method
        @path = path
        @to = to
        @scope = scope
        @http_methods = http_methods
      end

      # Returns a {Match} for the request, or nil. Does not change the env.
      #
      # @api private
      def match(env)
        return unless @http_method == env[::Rack::REQUEST_METHOD]
        return unless (match = @path.match(env[::Rack::PATH_INFO]))

        Match.new(@to, match.named_captures(symbolize_names: true), @scope, @http_methods)
      end
    end
  end
end

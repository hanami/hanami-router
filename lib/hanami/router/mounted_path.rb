# frozen_string_literal: true

module Hanami
  class Router
    class MountedPath
      def initialize(prefix, app, scope)
        @prefix = prefix
        @app = app
        @scope = scope
        @captures = !prefix.names.empty?
      end

      # Returns a {Match} for the request, or nil. Does not change the env: the match carries the
      # `SCRIPT_NAME` and `PATH_INFO` for the mounted app, which the router sets just before calling
      # it.
      #
      # @api private
      def match(env)
        path_info = env[::Rack::PATH_INFO]
        return unless (match = @prefix.peek_match(path_info))

        if @prefix.to_s == "/"
          script_name = EMPTY_STRING
        else
          # To set SCRIPT_NAME, use the actual matched portion of the path, not the prefix string
          # itself. This is important for prefixes with dynamic segments like "/stations/:id". In
          # this case, we want e.g. "/stations/42" as SCRIPT_NAME, not "/stations/:id".
          matched_path = match.to_s
          path_info = path_info[matched_path.length..]

          # Match whole segments only, so "/admin" does not match "/adminfoo" or "/admin%2Fx".
          return unless MountedPath.segment_boundary?(matched_path, path_info)

          script_name = env[::Rack::SCRIPT_NAME].to_s + matched_path
        end

        MountMatch.new(@app, params(match), @scope, script_name, path_info)
      end

      # Returns true if a prefix match ends at a segment boundary: the rest of the path is empty or
      # starts with "/", or the matched part itself ends with "/".
      #
      # @api private
      def self.segment_boundary?(matched_path, rest)
        rest.empty? || rest.start_with?("/") || matched_path.end_with?("/")
      end

      private

      # Most mount prefixes have no dynamic segments, so skip extracting their (empty) captures.
      def params(match)
        @captures ? match.named_captures(symbolize_names: true) : EMPTY_HASH
      end
    end
  end
end

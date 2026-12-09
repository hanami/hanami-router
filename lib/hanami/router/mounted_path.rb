# frozen_string_literal: true

module Hanami
  class Router
    class MountedPath
      def initialize(prefix, app)
        @prefix = prefix
        @app = app
      end

      def endpoint_and_params(env)
        path_info = env[::Rack::PATH_INFO]
        return [] unless (match = @prefix.peek_match(path_info))

        if @prefix.to_s == "/"
          env[::Rack::SCRIPT_NAME] = EMPTY_STRING
        else
          # To set SCRIPT_NAME, use the actual matched portion of the path, not the prefix string
          # itself. This is important for prefixes with dynamic segments like "/stations/:id". In
          # this case, we want e.g. "/stations/42" as SCRIPT_NAME, not "/stations/:id".
          matched_path = match.to_s
          rest = path_info[matched_path.length..]

          # Match whole segments only, so "/admin" does not match "/adminfoo" or "/admin%2Fx".
          # Path middleware is chosen by segment, so a partial match would skip it. See
          # GHSA-3rqp-v47r-m76g.
          return [] unless segment_boundary?(matched_path, rest)

          env[::Rack::SCRIPT_NAME] = env[::Rack::SCRIPT_NAME].to_s + matched_path
          env[::Rack::PATH_INFO] = rest
        end

        [@app, match.named_captures]
      end

      # The path, as it was defined.
      #
      # @api private
      def route_path
        @prefix.to_s
      end

      private

      def segment_boundary?(matched_path, rest)
        rest.empty? || rest.start_with?("/") || matched_path.end_with?("/")
      end
    end
  end
end

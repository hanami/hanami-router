# frozen_string_literal: true

module Hanami
  class Router
    # Rack env key containing the request body as parsed by the body parser middleware. Signals that
    # the body has already been parsed, so the router should not attempt to parse it again.
    #
    # @api private
    ROUTER_PARSED_BODY = "router.parsed_body"

    # Rack env key for the {Match} of the current request, set while its scope middleware runs.
    #
    # The middleware chains are built once and shared by every request, and Rack gives each app only
    # the env. So the request carries its match through the middleware, for the router to call the
    # matched route's endpoint once the middleware has run (see {Router#dispatch}).
    #
    # @api private
    ROUTE_MATCH = "hanami.router.match"
  end
end

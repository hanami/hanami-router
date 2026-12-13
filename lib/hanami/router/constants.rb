# frozen_string_literal: true

module Hanami
  class Router
    # Rack env key containing the request body as parsed by the body parser middleware. Signals that
    # the body has already been parsed, so the router should not attempt to parse it again.
    #
    # @api private
    ROUTER_PARSED_BODY = "router.parsed_body"

    # The params key for a parsed body that is not a Hash (such as a JSON array), which can't be
    # merged with the other params as it is. The router and {Params} both give such a body under
    # this key, which becomes `:_` once the params are symbolized.
    #
    # @api private
    FALLBACK_PARAMS_KEY = "_"

    # Rack env key for all the params of the current request, with symbol keys: those from earlier
    # middleware, the query string, the request body and the path.
    #
    # @since 2.0.0
    # @api private
    PARAMS = "router.params"

    # Rack env key for the path params of the current request, with symbol keys.
    #
    # Unlike {PARAMS}, this holds only the params from the request path: route variables, globs,
    # and variables in the prefix of a mounted app or nested router. It never holds params from the
    # query string or the request body, so it tells apart a path param from a query or body param
    # of the same name.
    #
    # @example
    #   router = Hanami::Router.new do
    #     get "/books/:id", to: ->(env) { [200, {}, [env["router.path_params"].inspect]] }
    #   end
    #
    #   # GET /books/1?id=2
    #   # => {id: "1"}
    #
    # @since 3.1.0
    # @api public
    PATH_PARAMS = "router.path_params"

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

# frozen_string_literal: true

require "rack/mock"

# Middleware for specs of scoped middleware, given to `use` inside router blocks. They record in
# the env, or in the response body, which middleware ran.
#
# These are top-level constants so that router blocks, which run with the router as `self`, can
# reach them.
module Chain
  # Records its name in the env, then calls the app.
  class Tag
    def initialize(app, name)
      @app = app
      @name = name
    end

    def call(env)
      (env["test.chain"] ||= []) << @name
      @app.call(env)
    end
  end

  # Responds with 401, its name, and the chain so far, without calling the app.
  class Deny
    def initialize(_app, name)
      @name = name
    end

    def call(env)
      [401, {}, ["DENIED #{@name} chain=#{env.fetch("test.chain", []).join(",")}"]]
    end
  end

  # Changes env values (`key => [pattern, replacement]`), then calls the app.
  class Rewrite
    def initialize(app, **changes)
      @app = app
      @changes = changes
    end

    def call(env)
      @changes.each { |key, (from, to)| env[key.to_s] = env[key.to_s].sub(from, to) }
      @app.call(env)
    end
  end

  # Calls the app with a copy of the env that lacks the router's own keys, as middleware that builds
  # a new env would.
  class FreshEnv
    def initialize(app)
      @app = app
    end

    def call(env)
      @app.call(env.reject { |key, _| key.start_with?("hanami.") })
    end
  end

  # An endpoint that responds with its name and the chain that ran before it.
  def self.endpoint(name)
    ->(env) { [200, {}, ["#{name} chain=#{env.fetch("test.chain", []).join(",")}"]] }
  end
end

module RSpec
  module Support
    # Helpers for specs of scoped middleware. Use with the middleware in {Chain}.
    #
    # Include it in the specs that use it.
    module MiddlewareChains
      private

      # An endpoint that responds with its name and the chain that ran before it.
      def endpoint(name)
        Chain.endpoint(name)
      end

      # Builds a frozen router with the given routes, as Hanami serves it.
      def build(**options, &routes)
        Hanami::Router.new(**options, &routes).freeze
      end

      # Builds the env directly, so that any PATH_INFO works (Rack::MockRequest rejects some raw
      # characters, such as a space).
      def env_for(path, method: "GET")
        ::Rack::MockRequest.env_for("/").merge(::Rack::PATH_INFO => path, ::Rack::REQUEST_METHOD => method)
      end

      # Calls the app, and returns the status and the body.
      def call(app, path, method: "GET")
        response(app, env_for(path, method:))
      end

      # Calls the app with a form POST that overrides the method, and returns the status and body.
      def override(app, path, method)
        response(app, ::Rack::MockRequest.env_for(path, method: "POST", params: {"_method" => method}))
      end

      def response(app, env)
        status, _, body = app.call(env)
        content = +""
        body.each { |chunk| content << chunk }
        [status, content]
      end
    end
  end
end

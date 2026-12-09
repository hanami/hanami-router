# frozen_string_literal: true

require "hanami/middleware/app"
require "rack/mock"

module RSpec
  module Support
    # Helpers for specs of Hanami::Middleware::App. Middleware made with `tag` and `deny`, and
    # endpoints made with `endpoint`, report in their response body which middleware chain ran.
    #
    # Include it in the specs that use it.
    module MiddlewareChains
      private

      # A stack with middleware that records its name in the env, then calls the app.
      def tag(name)
        middleware = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) do |env|
            (env["test.chain"] ||= []) << name
            @app.call(env)
          end
        end

        [[middleware, [], {}, nil]]
      end

      # A stack with middleware that responds with 401, its name, and the chain so far, without
      # calling the app.
      def deny(name)
        middleware = Class.new do
          define_method(:initialize) { |_app| }
          define_method(:call) { |env| [401, {}, ["DENIED #{name} chain=#{env.fetch("test.chain", []).join(",")}"]] }
        end

        [[middleware, [], {}, nil]]
      end

      # A stack with middleware that changes env values (`key => [pattern, replacement]`), then
      # calls the app.
      def rewrite(**changes)
        middleware = Class.new do
          define_method(:initialize) { |app| @app = app }
          define_method(:call) do |env|
            changes.each { |key, (from, to)| env[key.to_s] = env[key.to_s].sub(from, to) }
            @app.call(env)
          end
        end

        [[middleware, [], {}, nil]]
      end

      # A stack with Rack::MethodOverride.
      def method_override
        require "rack/method_override"
        [[::Rack::MethodOverride, [], {}, nil]]
      end

      # An endpoint that responds with its name and the chain that ran before it.
      def endpoint(name)
        ->(env) { [200, {}, ["#{name} chain=#{env.fetch("test.chain", []).join(",")}"]] }
      end

      # Builds a cumulative mapping, as Hanami does: each path's stack includes the stacks of every
      # path that it starts with.
      def cumulative(stacks)
        stacks.to_h { |path, _| [path, stacks.select { |prefix, _| path.start_with?(prefix) }.values.flatten(1)] }
      end

      # Builds a Hanami::Middleware::App for a router with the given routes, and the cumulative
      # mapping for the given stacks.
      def build(stacks, &routes)
        Hanami::Middleware::App.new(Hanami::Router.new(&routes), cumulative(stacks))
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

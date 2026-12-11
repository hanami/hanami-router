# frozen_string_literal: true

module Hanami
  class Router
    # Block endpoint
    #
    # @api private
    # @since 2.0.0
    class Block
      # Context to handle a single incoming HTTP request for a block endpoint
      #
      # @since 2.0.0
      class Context
        # @api private
        # @since 2.0.0
        def initialize(blk, env)
          @blk = blk
          @env = env
        end

        # Rack env
        #
        # @return [Hash] the Rack env
        #
        # @since 2.0.0
        attr_reader :env

        # @overload status
        #   Gets the current HTTP status code
        #   @return [Integer] the HTTP status code
        # @overload status(value)
        #   Sets the HTTP status
        #   @param value [Integer] the HTTP status code
        def status(value = nil)
          if value
            @status = value
          else
            @status ||= Router::HTTP_STATUS_OK
          end
        end

        # @overload headers
        #   Gets the current HTTP headers code
        #   @return [Integer] the HTTP headers code
        # @overload headers(value)
        #   Sets the HTTP headers
        #   @param value [Integer] the HTTP headers code
        def headers(value = nil)
          if value
            @headers = value
          else
            @headers ||= {}
          end
        end

        # Returns all the params for the request, with symbol keys.
        #
        # Merges the params from the query string, then the request body, then the path. So a
        # path param overrides a body or query param of the same name, and a body param overrides
        # a query param of the same name.
        #
        # The query string and body are parsed only when this method is first called.
        #
        # @return [Hash] the params
        #
        # @raise [ParamsParsingError] if the query string or body cannot be parsed. The block
        #   endpoint rescues this and returns a 400 Bad Request response.
        #
        # @see Params#to_h
        #
        # @since 2.0.0
        # @api public
        def params
          request_params.to_h
        end

        # Returns the params from the request path, with symbol keys.
        #
        # @return [Hash] the path params
        #
        # @see Params#path
        #
        # @since 3.1.0
        # @api public
        def path_params
          request_params.path
        end

        # Returns the params from the query string, with symbol keys.
        #
        # The query string is parsed only when this method is first called.
        #
        # @return [Hash] the query params
        #
        # @raise [ParamsParsingError] if the query string cannot be parsed
        #
        # @see Params#query
        #
        # @since 3.1.0
        # @api public
        def query_params
          request_params.query
        end

        # Returns the params from the request body, with symbol keys.
        #
        # The body is parsed only when this method is first called.
        #
        # @return [Hash] the body params
        #
        # @raise [ParamsParsingError] if the body cannot be parsed
        #
        # @see Params#body
        #
        # @since 3.1.0
        # @api public
        def body_params
          request_params.body
        end

        # Returns the params for the request, from each source.
        #
        # @return [Params]
        #
        # @since 3.1.0
        # @api public
        def request_params
          @request_params ||= Params.new(env)
        end

        # @api private
        # @since 2.0.0
        def call
          body = instance_exec(&@blk)

          [status, headers, [body]]
        end
      end

      # @api private
      BAD_REQUEST_STATUS = 400

      # @api private
      BAD_REQUEST_BODY = ::Rack::Utils::HTTP_STATUS_CODES.fetch(BAD_REQUEST_STATUS)

      # @api private
      BAD_REQUEST_BODY_LENGTH = BAD_REQUEST_BODY.bytesize.to_s

      private_constant :BAD_REQUEST_STATUS, :BAD_REQUEST_BODY, :BAD_REQUEST_BODY_LENGTH

      # @api private
      # @since 2.0.0
      def initialize(context_class, blk)
        @context_class = context_class || Context
        @blk = blk
        freeze
      end

      # @api private
      # @since 2.0.0
      def call(env)
        @context_class.new(@blk, env).call
      rescue ParamsParsingError
        [BAD_REQUEST_STATUS, {::Rack::CONTENT_LENGTH => BAD_REQUEST_BODY_LENGTH}, [BAD_REQUEST_BODY]]
      end
    end
  end
end

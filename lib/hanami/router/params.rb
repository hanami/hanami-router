# frozen_string_literal: true

require "rack/request"
require "rack/multipart"
require "rack/utils"

module Hanami
  class Router
    # The params for a request, from the path, the query string and the body, with symbol keys.
    #
    # Use this in any endpoint to read params from each source on its own, or all of them together.
    # The query string and body are parsed only when first asked for.
    #
    # The hashes returned belong to the current request, and you can change them. {#path} returns
    # the same hash as `env["router.path_params"]`, so changes to it show up there too.
    #
    # Block endpoints offer the same params through {Block::Context#params},
    # {Block::Context#path_params}, {Block::Context#query_params} and {Block::Context#body_params}.
    #
    # @example
    #   Hanami::Router.new do
    #     patch "/books/:id", to: ->(env) {
    #       # PATCH /books/1?page=2, with the form body title=Dune
    #       params = Hanami::Router::Params.new(env)
    #
    #       params.path   # => {id: "1"}
    #       params.query  # => {page: "2"}
    #       params.body   # => {title: "Dune"}
    #       params.to_h   # => {title: "Dune", page: "2", id: "1"}
    #       params[:id]   # => "1"
    #
    #       [200, {}, ["OK"]]
    #     }
    #   end
    #
    # @since 3.1.0
    # @api public
    class Params
      # Returns a copy of the given Hash, with its keys (and the keys of any nested Hashes, including
      # Hashes in Arrays) as symbols.
      #
      # @param params [Hash] the params to symbolize
      #
      # @return [Hash] the symbolized params
      #
      # @raise [EncodingError] if a key is a String that is not valid in its encoding
      #
      # @api private
      # @since 2.0.0
      def self.deep_symbolize(params)
        # For performance in requests with a query string or form body: transform_keys and
        # transform_values! cost less per key than building a new hash with each_with_object.
        params.transform_keys(&:to_sym).transform_values! do |value|
          case value
          when ::Hash
            deep_symbolize(value)
          when Array
            value.map do |item|
              item.is_a?(::Hash) ? deep_symbolize(item) : item
            end
          else
            value
          end
        end
      end

      # Merges the path params into the given params, giving the path params priority. Returns the
      # given params, changed in place.
      #
      # A nil path param comes from an optional segment that did not match, such as `(.:format)` in
      # a request for `/books/1`. It has no value to protect, so it does not replace a param of the
      # same name from another source.
      #
      # @param params [Hash] the params to merge into, with symbol keys
      # @param path_params [Hash] the path params, with symbol keys
      #
      # @return [Hash] the given params
      #
      # @api private
      def self.merge_path_params(params, path_params)
        params.merge!(path_params) { |_key, other_value, path_value| path_value.nil? ? other_value : path_value }
      end

      # Errors Rack raises when it cannot parse a query string or request body.
      #
      # Rack 3.1 and later mark all of these with the `Rack::BadRequest` module.
      #
      # The router also uses these to leave out a query string or form body it cannot parse when it
      # builds `env["router.params"]`.
      #
      # @api private
      PARSING_ERRORS =
        if defined?(::Rack::BadRequest)
          [::Rack::BadRequest]
        else
          [
            ::Rack::QueryParser::ParameterTypeError,
            ::Rack::QueryParser::InvalidParameterError,
            (::Rack::QueryParser::ParamsTooDeepError if defined?(::Rack::QueryParser::ParamsTooDeepError)),
            ::EOFError,
            ::Rack::Multipart::MultipartPartLimitError,
            (::Rack::Multipart::MultipartTotalPartLimitError if defined?(::Rack::Multipart::MultipartTotalPartLimitError)),
            (::Rack::Multipart::Error if defined?(::Rack::Multipart::Error))
          ].compact
        end.freeze

      # @api private
      EMPTY_PARAMS = {}.freeze
      private_constant :EMPTY_PARAMS

      # @api private
      FORM_URLENCODED_MEDIA_TYPE = "application/x-www-form-urlencoded"

      # @api private
      MULTIPART_MEDIA_TYPE = "multipart/form-data"

      private_constant :FORM_URLENCODED_MEDIA_TYPE, :MULTIPART_MEDIA_TYPE

      # Returns the Rack env.
      #
      # @return [Hash]
      #
      # @since 3.1.0
      # @api public
      attr_reader :env

      # Returns a new Params for the given Rack env.
      #
      # @param env [Hash] the Rack env
      #
      # @since 3.1.0
      # @api public
      def initialize(env)
        @env = env
      end

      # Returns all the params for the request.
      #
      # Merges the params from the query string, then the body, then the path. So a path param
      # overrides a body or query param of the same name, and a body param overrides a query param
      # of the same name.
      #
      # A path param with a nil value (from an optional segment that did not match, such as
      # `(.:format)`) does not override a param of the same name from another source.
      #
      # Params that earlier middleware put in `env["router.params"]` are also included, with the
      # lowest precedence.
      #
      # @return [Hash]
      #
      # @raise [ParamsParsingError] if the query string or body cannot be parsed
      #
      # @since 3.1.0
      # @api public
      def to_h
        @to_h ||= Params.merge_path_params(
          (env[Router::PARAMS] || EMPTY_PARAMS).merge(query).merge(body),
          path
        )
      end

      # Returns the value for the given key from all the params.
      #
      # @param key [Symbol]
      #
      # @return [Object, nil]
      #
      # @raise [ParamsParsingError] if the query string or body cannot be parsed
      #
      # @see #to_h
      #
      # @since 3.1.0
      # @api public
      def [](key)
        to_h[key]
      end

      # Returns the params from the request path.
      #
      # @return [Hash]
      #
      # @see Router::PATH_PARAMS
      #
      # @since 3.1.0
      # @api public
      def path
        @path ||= env[Router::PATH_PARAMS] || {}
      end

      # Returns the params from the query string.
      #
      # @return [Hash]
      #
      # @raise [ParamsParsingError] if the query string cannot be parsed
      #
      # @since 3.1.0
      # @api public
      def query
        @query ||= _parse { _rack_request.GET }
      end

      # Returns the params from the request body.
      #
      # If a body parser middleware (see {Hanami::Middleware::BodyParser}) has parsed the body,
      # returns its result. A parsed body that is not a Hash (such as a JSON array) is returned
      # under the `:_` key. Hashes in the parsed body have symbol keys, including hashes inside
      # arrays. Otherwise returns the fields of a form body
      # (`application/x-www-form-urlencoded` or `multipart/form-data`), including any uploaded
      # files.
      #
      # @return [Hash]
      #
      # @raise [ParamsParsingError] if the body cannot be parsed
      #
      # @since 3.1.0
      # @api public
      def body
        @body ||=
          if env.key?(Router::ROUTER_PARSED_BODY)
            parsed_body = env[Router::ROUTER_PARSED_BODY]
            _parse { parsed_body.is_a?(::Hash) ? parsed_body : {Router::FALLBACK_PARAMS_KEY => parsed_body} }
          elsif _form_body?
            _parse { _rack_request.POST }
          else
            {}
          end
      end

      private

      # Returns true if the request has a form body that Rack can parse into params.
      #
      # Rack treats a body without a content type as a form, so check the content type here. A
      # body without one (or with any other type) has no params.
      def _form_body?
        return false unless env[::Rack::RACK_INPUT]

        media_type = _rack_request.media_type
        media_type == FORM_URLENCODED_MEDIA_TYPE || media_type == MULTIPART_MEDIA_TYPE
      end

      def _rack_request
        @_rack_request ||= ::Rack::Request.new(env)
      end

      # Returns the params from the block with symbol keys, raising {ParamsParsingError} if they
      # cannot be parsed. Rack raises its errors while parsing, and a key that is not valid UTF-8
      # cannot become a symbol.
      def _parse
        Params.deep_symbolize(yield)
      rescue *PARSING_ERRORS, EncodingError => exception
        raise ParamsParsingError, exception.message
      end
    end
  end
end

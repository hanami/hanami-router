# frozen_string_literal: true

require "hanami/router/node"

module Hanami
  class Router
    # Trie data structure to store routes
    #
    # @api private
    # @since 2.0.0
    class Trie
      # @api private
      # @since 2.0.0
      attr_reader :root

      # @api private
      # @since 2.0.0
      def initialize
        @root = Node.new
      end

      # @api private
      # @since 2.0.0
      def add(route, to, constraints)
        segments = Trie.segments(route)
        node = @root

        # Start at 1 to skip the empty string from before the leading slash (see .segments).
        1.upto(segments.size - 1) do |i|
          node = node.put(segments[i])
        end

        node.leaf!(route, to, constraints)
      end

      # Returns the match for the path, or nil.
      #
      # Pass the path's segments (see {.segments}) to look up the same path in several tries without
      # splitting it each time.
      #
      # @api private
      # @since 2.0.0
      def find(path, segments = Trie.segments(path))
        node = @root

        # Start at 1 to skip the empty string from before the leading slash (see .segments).
        i = 1
        size = segments.size
        while i < size
          node = node.get(segments[i]) or return
          i += 1
        end

        node.match(path)
      end

      # @api private
      # @since 2.0.0
      SEGMENT_SEPARATOR = "/"
      private_constant :SEGMENT_SEPARATOR

      # Returns the path split on slashes.
      #
      # The paths given here start with a slash. The router adds one to every route's path, even a
      # route defined without one (see Router#prefixed_path), and Rack requires a request path to
      # start with one. So the first element is the empty string from before that slash, which
      # {#add} and {#find} skip.
      #
      # For performance, this returns the split as it is, since removing the first element would
      # allocate a second array for every request.
      #
      # @api private
      def self.segments(path)
        path.split(SEGMENT_SEPARATOR)
      end
    end
  end
end

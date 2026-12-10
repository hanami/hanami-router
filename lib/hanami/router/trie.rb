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

        segments.each do |segment|
          node = node.put(segment)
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

        return unless segments.all? { |segment| node = node.get(segment) }

        node.match(path)
      end

      # @api private
      # @since 2.0.0
      SEGMENT_SEPARATOR = "/"
      private_constant :SEGMENT_SEPARATOR

      # Returns the segments of the path that {#find} walks.
      #
      # @api private
      def self.segments(path)
        _, *segments = path.split(SEGMENT_SEPARATOR)
        segments
      end
    end
  end
end

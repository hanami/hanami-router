# frozen_string_literal: true

require_relative "node"

module Hanami
  module Middleware
    # Trie to register scopes with custom Rack middleware
    #
    # @api private
    # @since 2.0.0
    class Trie
      # @api private
      # @since 2.0.0
      def initialize(app)
        @app = app
        @root = Node.new
      end

      # @api private
      # @since 2.0.0
      def freeze
        @root.freeze
        super
      end

      # @api private
      # @since 2.0.0
      def add(path, app)
        node = @root
        segments_from(path).each do |segment|
          node = node.put(segment)
        end

        node.app!(app)
      end

      # @api private
      # @since 2.0.0
      def find(path)
        descend(@root, segments_from(path), @root).app || @app
      end

      # Returns true if more than one scope could match the same request segment, so that the request
      # path alone may not tell which scope a request belongs to.
      #
      # @api private
      def competing?
        @root.competing?
      end

      # Returns true if a scope that matches the path does not enclose the scope that {#find}
      # chooses. Then the request may belong to a scope whose middleware {#find} would skip.
      #
      # Such a scope is always below a child that {#find} passes over: at some step of its walk, more
      # than one child matches the segment, and one that {#find} does not follow leads to a scope.
      #
      # @example
      #   # Scopes for "/", "/api" and "/:locale"
      #   trie.ambiguous?("/en/admin")  # => false: only "/:locale" matches
      #   trie.ambiguous?("/api/admin") # => true: {#find} follows "api", but "/:locale" also matches
      #
      #   # Scopes for "/", "/admin" and "/admin/reports"
      #   trie.ambiguous?("/admin/reports/1") # => false: "/admin" encloses "/admin/reports"
      #
      # @api private
      def ambiguous?(path)
        segments = segments_from(path)
        node = @root

        segments.each_with_index do |segment, index|
          followed, *others = node.children_matching(segment)
          return true if others.any? { |other| other.reaches_scope?(segments, index + 1) }
          return false unless (node = followed)
        end

        false
      end

      # Returns the app for the scope that contains the route that matched the request: the deepest
      # scope along the route's path, as it was defined, such as "/books/:id" (see
      # {Node#defined_child}).
      #
      # Where the route's path has no matching scope, and below the route's path (for mounts and
      # globbed routes), the request path chooses deeper scopes, as in {#find}. Any scope found that
      # way is inside the scope reached along the route's path, so its chain includes that scope's
      # middleware.
      #
      # @param route_path [String, nil] the route's path, or nil if no route matched
      # @param path [String] the request's PATH_INFO
      #
      # @api private
      def find_by_route(route_path, path)
        request = segments_from(path)
        node = found = @root
        depth = 0

        segments_from(route_path.to_s).each do |segment|
          break unless (child = node.defined_child(segment, request[depth]))

          node = child
          found = node if node.app?
          depth += 1
        end

        descend(node, request.drop(depth), found).app || @app
      end

      # @api private
      # @since 2.0.0
      def empty?
        @root.leaf?
      end

      private

      # Follows the request segments down from the node, and returns the deepest node with an app,
      # or `found` if there is none.
      #
      # When the descent stops early (a segment with no matching child under a node that has
      # children), the request is still within the deepest scope found, so its middleware must
      # apply.
      def descend(node, segments, found)
        segments.each do |segment|
          node = node.get(segment)
          break unless node

          found = node if node.app?
        end

        found
      end

      # @api private
      def segments_from(path)
        _, *segments = path.split("/")
        segments
      end
    end
  end
end

# frozen_string_literal: true

require "hanami/router/segment"

module Hanami
  module Middleware
    # Trie node to register scopes with custom Rack middleware
    #
    # @api private
    # @since 2.0.0
    class Node
      # @api private
      # @since 2.0.0
      attr_reader :app

      # The segment of the scope path for this node, as it was given, such as "admin" or ":id".
      #
      # @api private
      attr_reader :segment

      # @api private
      # @since 2.0.0
      def initialize(segment = nil)
        @app = nil
        @variable = nil
        @fixed = nil
        @fixed_matchers = nil
        @segment = segment
      end

      # @api private
      # @since 2.0.0
      def freeze
        @variable.freeze
        @fixed.freeze
        @fixed_matchers.freeze
        super
      end

      # @api private
      # @since 2.0.0
      def put(segment)
        if variable?(segment)
          @variable ||= {}
          @variable[segment_for(segment)] ||= self.class.new(segment)
        else
          @fixed ||= {}
          @fixed[segment] ||= begin
            node = self.class.new(segment)
            add_fixed_matcher(segment, node)
            node
          end
        end
      end

      # @api private
      # @since 2.0.0
      def get(segment)
        found = fixed_child(segment)
        return found if found

        @variable&.each do |matcher, node|
          break if found

          captured = matcher.match(segment)
          found = node if captured
        end

        return found if found

        self if leaf?
      end

      # Returns all children that match the request segment: the fixed child that {#get} prefers,
      # then the variable children in the order they were added.
      #
      # @api private
      def children_matching(segment)
        fixed = fixed_child(segment)
        fixed ? [fixed, *variable_children(segment)] : variable_children(segment)
      end

      # Returns true if more than one child could match the same request segment, here or below.
      #
      # @api private
      def competing?
        return true if (@fixed && @variable) || @variable.to_h.size > 1

        [*@fixed&.values, *@variable&.values].any?(&:competing?)
      end

      # Returns true if the request segments, from the given index, reach a scope (a node with an
      # app) at or below this node.
      #
      # @example
      #   # The ":locale" node has a scope for "/:locale/settings" below it, but no scope of its own.
      #   locale.reaches_scope?(%w[api admin], 1)       # => false: nothing matches "admin"
      #   locale.reaches_scope?(%w[api settings x], 1)  # => true: "settings" is a scope
      #
      # @api private
      def reaches_scope?(segments, index)
        return true if app?
        return false if index >= segments.length

        children_matching(segments[index]).any? { |child| child.reaches_scope?(segments, index + 1) }
      end

      # Returns the child for a segment of a route's path, as it was defined: the child with the same
      # segment, such as "admin" or ":id". For a variable segment with no such child, returns the
      # only variable child that matches the request segment, if there is exactly one.
      #
      # @example
      #   # The "books" node has scopes for "/books/:id" and "/books/:book_id" below it.
      #   books.defined_child(":book_id", "1") # => the ":book_id" child (same name)
      #   books.defined_child(":isbn", "1")    # => nil (two variable children match "1")
      #
      #   # With only a "/books/:book_id" scope below the "books" node:
      #   books.defined_child(":id", "1")      # => the ":book_id" child (the only one that matches)
      #
      # @api private
      def defined_child(segment, request_segment)
        named_child(segment) || only_variable_child(segment, request_segment)
      end

      # @api private
      # @since 2.0.0
      def app!(app)
        @app = app
      end

      # @api private
      # @since 2.0.0
      def app?
        !@app.nil?
      end

      # @api private
      # @since 2.0.0
      def leaf?
        @fixed.nil? && @variable.nil?
      end

      # @api private
      # @since 2.0.3
      def variable?(segment)
        Router::ROUTE_VARIABLE_MATCHER.match?(segment)
      end

      # @api private
      # @since 2.0.3
      def segment_for(segment)
        Router::Segment.fabricate(segment)
      end

      private

      def fixed_child(segment)
        @fixed&.fetch(segment, nil) || encoded_fixed_child(segment)
      end

      def variable_children(segment)
        @variable.to_a.filter_map { |matcher, node| node if matcher.match(segment) }
      end

      def named_child(segment)
        @fixed&.fetch(segment, nil) || @variable&.each_value&.find { |node| node.segment == segment }
      end

      def only_variable_child(segment, request_segment)
        # An optional part, such as "(:locale)", may match no request segment at all, so the request
        # segment may not line up with it.
        return unless request_segment && variable?(segment) && !segment.include?("(")

        only, *others = variable_children(request_segment)
        only if others.empty?
      end

      # The router matches mounts and globbed routes with Mustermann, which accepts percent-encoded
      # characters (and "+" for a space). Match encoded segments with the same matchers, so that
      # every path that reaches a route in this scope also finds this scope's middleware.
      #
      # See GHSA-3rqp-v47r-m76g.
      def add_fixed_matcher(segment, node)
        matcher = segment_for(segment)
        @fixed_matchers ||= {}
        @fixed_matchers[matcher] = node
      rescue Mustermann::Error
        # Not a valid Mustermann pattern, so the router can't use it for a route either. The exact
        # lookup in #fixed_child still matches it.
        nil
      end

      def encoded_fixed_child(segment)
        return unless @fixed_matchers
        return unless segment.include?("%") || segment.include?("+")

        @fixed_matchers.each do |matcher, node|
          return node if matcher.match(segment)
        end

        nil
      end
    end
  end
end

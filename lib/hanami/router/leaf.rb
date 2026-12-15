# frozen_string_literal: true

require "mustermann/rails"

module Hanami
  class Router
    # Trie Leaf
    #
    # @api private
    class Leaf
      # Capture lists shared by all leaves (see {#captures_by_group}).
      #
      # Each leaf keeps a list of its route's param names and their regexp group numbers, such as
      # `[:id, 1]`. Many routes have the same list: every `/.../:id` route has `[:id, 1]`. For
      # performance, leaves with the same list share one copy of it, rather than each keep its own.
      # In an app with thousands of routes, this saves thousands of long-lived objects.
      #
      # This is a mutable constant, so the lists can be shared across all routers. Leaves add to it
      # as they are built. It stays small, since it holds just one entry for each different list.
      # The lists contain only symbols and integers, and are frozen; nothing else is kept alive.
      # If two threads add the same list at once, one copy is simply not shared.
      CAPTURES = {} # rubocop:disable Style/MutableConstant
      private_constant :CAPTURES

      attr_reader :to, :matcher

      def initialize(route, to, constraints)
        @to = to
        # TODO: For simple paths like `/books/:id`, skip Mustermann and build plain regexps, like we
        # do in {Expander::SimpleExpander}. For apps with many simple routes, this will improve boot
        # speed and reduce memory.
        @matcher = Mustermann.new(route, type: :rails, version: "5.0", capture: constraints)
        @captures = captures_by_group(@matcher.regexp)
      end

      # Returns the captured params for the given path, with symbol keys, or nil if the path doesn't
      # match.
      #
      # Leaves are shared across concurrent requests, so the captures are returned rather than
      # stored on the leaf.
      def match(path)
        match_data = matcher.match(path) or return
        return match_data.named_captures(symbolize_names: true) unless @captures

        # For performance, build the params from the names and group numbers found when the leaf
        # was made. MatchData#named_captures allocates a new string for each name on every call,
        # before turning it into a symbol.
        params = {}
        i = 0
        while i < @captures.size
          params[@captures[i]] = match_data[@captures[i + 1]]
          i += 2
        end
        params
      end

      private

      # Returns a flat array of each capture's name, as a symbol, and its group number, in the
      # order of the regexp's names, which is the order that MatchData#named_captures gives.
      #
      # Returns nil if a name is used for more than one group. MatchData#named_captures then picks
      # the value for the name, so {#match} uses it.
      def captures_by_group(regexp)
        captures = []
        regexp.named_captures.each do |name, groups|
          return nil unless groups.size == 1

          captures.push(name.to_sym, groups.first)
        end

        # Caches and returns the shared copy of this list (see CAPTURES above).
        CAPTURES[captures] ||= captures.freeze
      end
    end
  end
end

# frozen_string_literal: true

require "hanami/router/leaf"

RSpec.describe Hanami::Router::Leaf do
  let(:subject)     { described_class.new(route, to, constraints) }
  let(:route)       { "/test/route" }
  let(:to)          { "test proc" }
  let(:constraints) { {} }

  describe "#initialize" do
    it "returns a #{described_class} instance" do
      expect(subject).to be_kind_of(described_class)
    end
  end

  describe "#to" do
    it "returns the endpoint passed as 'to' when initialized" do
      expect(subject.to).to eq(to)
    end
  end

  describe "#match" do
    context "when path matches route" do
      let(:matching_path) { route }

      it "returns the (empty) captured params" do
        expect(subject.match(matching_path)).to eq({})
      end
    end

    context "when path doesn't match route" do
      let(:non_matching_path) { "/bad/path" }

      it "returns nil" do
        expect(subject.match(non_matching_path)).to be_nil
      end
    end

    context "with variable path" do
      let(:route) { "test/:route" }

      it "returns captured params" do
        expect(subject.match("test/path")).to eq(route: "path")
      end

      # Leaves are shared by concurrent requests, so matching must not write per-request state to
      # the leaf. A frozen leaf proves this: any write would raise FrozenError.
      it "does not store per-request state on the leaf" do
        subject.freeze

        expect(subject.match("test/one")).to eq(route: "one")
        expect(subject.match("test/two")).to eq(route: "two")
      end
    end

    # The leaf builds params itself, rather than call MatchData#named_captures. Check that it gives
    # the same params, in the same order, for a range of patterns.
    {
      "/books/:id" => ["/books/1", "/books/", "/books/1/2"],
      "/a/:a/b/:b/c/:c/d/:d" => ["/a/1/b/2/c/3/d/4", "/a/1/b/2/c/3"],
      "/books(/:id)(.:format)" => ["/books", "/books/1", "/books/1.json", "/books.json"],
      "/files/:name.:ext" => ["/files/a.b", "/files/a.b.c", "/files/ab"],
      "/:year-:month" => ["/2026-12", "/2026", "/caf%C3%A9-1"]
    }.each do |pattern, paths|
      context "with #{pattern}" do
        let(:route) { pattern }

        paths.each do |path|
          it "matches #{path} as MatchData#named_captures does" do
            expected = subject.matcher.regexp.match(path)&.named_captures(symbolize_names: true)

            expect(subject.match(path)).to eq(expected)
            expect(subject.match(path)&.keys).to eq(expected&.keys)
          end
        end
      end
    end

    context "with a constraint" do
      let(:route) { "/books/:id" }
      let(:constraints) { {id: /\d+/} }

      it "matches as MatchData#named_captures does" do
        expect(subject.match("/books/12")).to eq(id: "12")
        expect(subject.match("/books/ab")).to be_nil
      end
    end
  end
end

# frozen_string_literal: true

require "hanami/middleware/trie"

RSpec.describe Hanami::Middleware::Trie do
  subject { described_class.new(app) }
  let(:app) { -> (*) { [200, {"Content-Length" => "2"}, ["OK"]] } }

  describe "#initialize" do
    it "returns an instance of #{described_class}" do
      expect(subject).to be_kind_of(described_class)
    end
  end

  describe "#add" do
    it "adds node" do
      subject.add("/foo", double("foo"))
    end
  end

  describe "#find" do
    before do
      subject.add("/admin", admin)
      subject.add("/api", api)
      subject.add("/api/v1", api_v1)
    end
    let(:admin) { double("admin") }
    let(:api) { double("api") }
    let(:api_v1) { double("api_v1") }

    it "finds nodes by given path" do
      expect(subject.find("/")).to eq(app)
      expect(subject.find("/admin")).to eq(admin)
      expect(subject.find("/admin/")).to eq(admin) # trailing slash
      expect(subject.find("/api")).to eq(api)
      expect(subject.find("/api/v1")).to eq(api_v1)
    end

    it "matches path prefix" do
      expect(subject.find("/admin/users")).to eq(admin)
      expect(subject.find("/api/v1/songs")).to eq(api_v1)
      expect(subject.find("/api/v1/songs/")).to eq(api_v1) # trailing slash
    end

    it "falls back to app, if no node is associated with given path" do
      expect(subject.find("/foo")).to eq(app)
    end

    it "matches the nearest enclosing scope when a nested scope exists" do
      expect(subject.find("/api/songs")).to eq(api)
      expect(subject.find("/api/songs/1")).to eq(api)
      expect(subject.find("/api/v2/songs")).to eq(api)
    end

    # Percent-encoded segments match as the router's mounts match them (GHSA-3rqp-v47r-m76g). The
    # behavior specs cover the common cases; these are the edges.
    it "does not match an encoded slash as a segment separator" do
      expect(subject.find("/api%2Fv1/songs")).to eq(app)
      expect(subject.find("/api%2fv1/songs")).to eq(app)
    end

    it "does not match double-encoded segments" do
      expect(subject.find("/%2561dmin/users")).to eq(app)
    end

    it "accepts and matches segments that are not valid route patterns" do
      subject.add("/foo(", paren = double("paren"))
      subject.add("/a*", star = double("star"))

      expect(subject.find("/foo(/x")).to eq(paren)
      expect(subject.find("/a*/x")).to eq(star)
      expect(subject.find("/%66oo(/x")).to eq(app)
    end
  end

  describe "scopes that compete for a request" do
    def trie_with(*keys)
      described_class.new(app).tap { |trie|
        keys.each { |key| trie.add(key, key) }
        trie.freeze
      }
    end

    describe "#competing?" do
      it "is true when more than one child could match the same segment" do
        expect(trie_with("/admin", "/admin/panel", "/books/:book_id")).not_to be_competing
        expect(trie_with("/api", "/:locale")).to be_competing
        expect(trie_with("/books/:id", "/books/:book_id")).to be_competing
      end
    end

    describe "#ambiguous?" do
      it "is true only when a scope that the path alone does not choose also matches" do
        trie = trie_with("/api/x", "/:locale")

        expect(trie.ambiguous?("/api/x")).to be true
        expect(trie.ambiguous?("/api/y")).to be true
        expect(trie.ambiguous?("/en/y")).to be false
        expect(trie_with("/books/:id", "/books/:book_id/reviews").ambiguous?("/books/1")).to be false
      end
    end

    describe "#find_by_route" do
      subject { trie_with("/api", "/:locale", "/:locale/admin", "/books/:id", "/books/:book_id") }

      it "follows the scope with the route's variable name" do
        expect(subject.find_by_route("/books/:id/publish", "/books/1/publish")).to eq "/books/:id"
        expect(subject.find_by_route("/books/:book_id/reviews", "/books/1/reviews")).to eq "/books/:book_id"
      end

      it "follows the scope with the route's variable name, even when another scope is deeper" do
        trie = trie_with("/:locale", "/:org/settings")

        expect(trie.find_by_route("/:locale/settings", "/en/settings")).to eq "/:locale"
        expect(trie.find_by_route("/:org/settings/x", "/en/settings/x")).to eq "/:org/settings"
      end

      it "follows the only variable scope that matches, when none has the route's variable name" do
        expect(subject.find_by_route("/:lang/x", "/api/x")).to eq "/:locale"
      end

      it "does not line up an optional route segment with the request" do
        # "/(:lang)/admin" matches "/admin", so its first segment may match no request segment.
        expect(trie_with("/admin", "/:locale").find_by_route("/(:lang)/admin", "/admin")).to eq "/admin"
      end

      it "chooses by the request path below the route's path, and when no route matched" do
        expect(subject.find_by_route("/:org", "/en/admin/x")).to eq "/:locale/admin"
        expect(subject.find_by_route(nil, "/en/admin/x")).to eq "/:locale/admin"
      end

      it "falls back to the app when no scope contains the route" do
        expect(trie_with("/api/x", "/books/:id").find_by_route("/other", "/other")).to eq(app)
      end
    end
  end

  describe "#empty?" do
    context "without nodes" do
      it "returns true" do
        expect(subject).to be_empty
      end
    end

    context "with nodes" do
      it "returns false" do
        subject.add("/bar", double("bar"))
        expect(subject).to_not be_empty
      end
    end
  end
end

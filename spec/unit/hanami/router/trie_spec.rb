# frozen_string_literal: true

require "hanami/router/trie"

RSpec.describe Hanami::Router::Trie do
  describe "#initialize" do
    it "returns an instance of #{described_class}" do
      expect(subject).to be_kind_of(described_class)
    end
  end

  describe "#find" do
    before do
      subject.add("/:foo", Hanami::Router::Leaf.new("/:foo", foo, foo_constraints))
      subject.add("/:foo/bar", Hanami::Router::Leaf.new("/:foo/bar", bar, foo_constraints))
      subject.add("/:baz", Hanami::Router::Leaf.new("/:baz", baz, empty_constraints))
    end
    # Each route's match, without params.
    let(:foo) { Hanami::Router::Match.new(double("foo"), nil, nil) }
    let(:bar) { Hanami::Router::Match.new(double("bar"), nil, nil) }
    let(:baz) { Hanami::Router::Match.new(double("baz"), nil, nil) }
    let(:foo_constraints) { {foo: :digit} }
    let(:empty_constraints) { {} }

    it "matches path with variable segment and matching constraints" do
      match = subject.find("/123")

      expect(match.endpoint).to eq(foo.endpoint)
      expect(match.params).to eq({foo: "123"})
    end

    it "matches path with variable segment followed by fixed segment" do
      match = subject.find("/123/bar")

      expect(match.endpoint).to eq(bar.endpoint)
      expect(match.params).to eq({foo: "123"})
    end

    it "matches correct path with variable segment based on constraints" do
      match = subject.find("/qux")

      expect(match.endpoint).to eq(baz.endpoint)
      expect(match.params).to eq({baz: "qux"})
    end
  end
end

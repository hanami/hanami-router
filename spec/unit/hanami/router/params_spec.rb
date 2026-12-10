# frozen_string_literal: true

RSpec.describe Hanami::Router::Params do
  describe ".deep_symbolize" do
    it "symbolizes keys in nested hashes and in hashes inside arrays" do
      input = {
        "book" => {"title" => "Hanami", "tags" => ["ruby", "web"], "authors" => [{"name" => "Ada"}]},
        "page" => "1"
      }

      expect(described_class.deep_symbolize(input)).to eq(
        book: {title: "Hanami", tags: ["ruby", "web"], authors: [{name: "Ada"}]},
        page: "1"
      )
    end

    it "keeps the later value when two keys symbolize to the same key" do
      expect(described_class.deep_symbolize({id: "1", "id" => "2"})).to eq(id: "2")
    end

    it "does not change the given hash" do
      input = {"book" => {"title" => "Hanami"}}

      described_class.deep_symbolize(input)

      expect(input).to eq("book" => {"title" => "Hanami"})
    end
  end
end

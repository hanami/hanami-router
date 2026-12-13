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

  describe ".merge_path_params" do
    it "gives path params priority over the other params, except nil ones, and changes the given hash" do
      params = {id: "2", format: "pdf", title: "Dune"}

      result = described_class.merge_path_params(params, {id: "1", format: nil})

      expect(result).to eq(id: "1", format: "pdf", title: "Dune")
      expect(result).to equal(params)
    end

    it "keeps a nil path param when there is no other param of the same name" do
      expect(described_class.merge_path_params({}, {id: "1", format: nil})).to eq(id: "1", format: nil)
    end
  end
end

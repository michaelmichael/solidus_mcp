# frozen_string_literal: true

require "spec_helper"
require_relative "../support/tool_execution"

RSpec.describe SolidusMcp::Tools::GetProductVariants do
  include_context "tool execution"

  it "returns the stored measurements, cost and tracking flag for each SKU" do
    product.master.update!(weight: "4.25", height: "1.25", width: "2.75", depth: "3.5", cost_price: "19.95", track_inventory: false)
    child = product.variants.create!(sku: "CLEARANCE", price: "10", weight: 0, track_inventory: true)

    items = execute("get_product_variants", product_id: product.id)[:items]
    expect(items).to contain_exactly(
      hash_including("sku" => "SKU-1", "weight" => "4.25", "height" => "1.25", "width" => "2.75",
        "depth" => "3.5", "cost_price" => "19.95", "track_inventory" => false),
      hash_including("id" => child.id, "weight" => "0.0", "height" => nil, "track_inventory" => true)
    )
  end

  it "does not expose cost through the old listing grant" do
    @saved.update_column(:permissions, ["get_product_variants"])
    expect { execute("get_product_variants", product_id: product.id) }.to raise_error(SolidusMcp::AccessDenied)
  end

  it "omits an attribute the caller cannot read" do
    ability = Spree::Ability.new(user)
    ability.cannot :read, Spree::Variant, :cost_price
    allow(Spree::Ability).to receive(:new).with(user).and_return(ability)

    item = execute("get_product_variants", product_id: product.id)[:items].fetch(0)
    expect(item).to include("sku" => "SKU-1")
    expect(item).not_to have_key("cost_price")
  end
end

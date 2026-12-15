# frozen_string_literal: true

require "spec_helper"
require_relative "../support/tool_execution"

RSpec.describe SolidusMcp::Tools::ListProductProperties do
  include_context "tool execution"

  def list(id = product.id)
    execute("list_product_properties", product_id: id)
  end

  def add(name, value)
    property = Spree::Property.create!(name: name, presentation: "Different presentation")
    product.product_properties.create!(property: property, value: value)
  end

  it "returns the storefront name, raw value and both IDs in product position order" do
    last = add("Material", " Steel ")
    first = add("Capacity", "5.3 Gallons")
    first.move_to_top
    create_product(sku: "OTHER").product_properties.create!(property: last.property, value: "Other")
    expect(list).to eq(product_id: product.id, items: [
      {id: first.id, property_id: first.property_id, label: "Capacity", value: "5.3 Gallons", position: 1},
      {id: last.id, property_id: last.property_id, label: "Material", value: " Steel ", position: 2}
    ])
    expect(SolidusMcp::ActivityEvent.last.resource_ids.dig("result", "returned_ids")).to eq([first.id, last.id])
  end

  it "distinguishes an empty product from an unavailable product" do
    expect(list).to eq(product_id: product.id, items: [])
    expect { list(product.id + 1) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "scopes the product, rows and shared labels independently" do
    visible = add("Visible", "Public")
    hidden_row = add("Restricted", "Private")
    hidden_label = add("Private", "More private")
    ability = Spree::Ability.new(user)
    ability.cannot :read, Spree::ProductProperty, id: hidden_row.id
    ability.cannot :read, Spree::Property, id: hidden_label.property_id
    allow(Spree::Ability).to receive(:new).with(user).and_return(ability)
    expect(list[:items].pluck(:id)).to eq([visible.id])
    ability.cannot :read, Spree::Product, id: product.id
    expect { list }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "requires the listing grant and read scope" do
    @saved.update!(permissions: ["get_product"])
    expect { list }.to raise_error(SolidusMcp::AccessDenied)
    @saved.update!(permissions: ["list_product_properties"])
    token.update!(scopes: "mcp:write")
    expect { list }.to raise_error(SolidusMcp::InsufficientScope)
  end
end

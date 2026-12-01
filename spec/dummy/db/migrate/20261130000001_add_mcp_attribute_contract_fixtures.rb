# frozen_string_literal: true

class AddMcpAttributeContractFixtures < ActiveRecord::Migration[7.2]
  def change
    change_table :spree_products do |t|
      t.boolean :track_inventory
      t.integer :mcp_test_numbers, array: true
      t.text :mcp_test_payload
      t.string :mcp_test_fixed, default: "original"
      t.virtual :mcp_test_computed, type: :integer, as: "COALESCE(mcp_test_count, 0)", stored: true
      t.bigint :mcp_test_owner_id
      t.string :mcp_test_owner_kind
      t.string :mcp_test_code, limit: 4
      t.integer :mcp_test_small, limit: 2
    end
  end
end

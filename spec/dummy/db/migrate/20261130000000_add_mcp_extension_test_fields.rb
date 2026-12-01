# frozen_string_literal: true

class AddMcpExtensionTestFields < ActiveRecord::Migration[7.2]
  def change
    add_column :spree_products, :mcp_test_flag, :boolean, default: false, null: false
    add_column :spree_products, :mcp_test_label, :string
    add_column :spree_products, :mcp_test_count, :integer
  end
end

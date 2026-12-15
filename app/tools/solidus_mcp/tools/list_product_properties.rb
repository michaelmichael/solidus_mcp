# frozen_string_literal: true

module SolidusMcp
  module Tools
    class ListProductProperties < Base
      tool_name :list_product_properties
      description "List existing product Specs in display order. Use the row id (not property_id) and exact value with update_product_property."
      category "Products"
      permission "list_product_properties"
      read_only true
      ability :read, "Spree::Product"
      ability :read, "Spree::ProductProperty"
      ability :read, "Spree::Property"
      input :product_id, type: "integer", minimum: 1, required: true

      protected

      def call(product_id:)
        product = policy.scope(Spree::Product).find(product_id)
        policy.authorize_record!(:read, product, attribute: :product_properties)
        rows = policy.scope(Spree::ProductProperty)
          .where(product_id: product.id, property_id: policy.scope(Spree::Property).select(:id))
          .preload(:property).reorder(:position, :id)
        {product_id: product.id, items: rows.map { |row| serializers.product_property(row) }}
      end
    end
  end
end

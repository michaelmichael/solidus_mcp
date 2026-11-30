# frozen_string_literal: true

module SolidusMcp
  module Tools
    class GetProductVariants < Base
      tool_name :get_product_variants
      description "List authorized product variants, including the master, with IDs, SKUs, option assignments, weight, height, width, depth, cost_price, and track_inventory."
      category "Products"
      permission "get_product_variants_with_cost"
      read_only true
      ability :read, "Spree::Product"
      ability :read, "Spree::Variant"
      input :product_id, type: "integer", minimum: 1, required: true
      pagination

      protected

      def call(product_id:, after_id: 0, limit: 25)
        policy.authorize_record!(:read, policy.scope(Spree::Product).find(product_id))
        page(variants.where(product_id: product_id), after_id: after_id, limit: limit) do |variant|
          item = serializers.variant(variant)
          %i[weight height width depth cost_price].each do |field|
            item[field.to_s] = variant[field]&.to_s("F") if policy.can?(:read, variant, attribute: field)
          end
          item["track_inventory"] = variant.track_inventory if policy.can?(:read, variant, attribute: :track_inventory)
          item["option_values"] = serializers.option_assignment(variant.option_values)
          item
        end
      end
    end
  end
end

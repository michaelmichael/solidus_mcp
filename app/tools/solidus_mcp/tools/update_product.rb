# frozen_string_literal: true

module SolidusMcp
  module Tools
    class UpdateProduct < Base
      tool_name :update_product
      description "Update explicitly supported product attributes using Solidus validation. Changes take effect immediately."
      category "Products"
      permission "update_product"
      read_only false
      ability :update, "Spree::Product"
      input :product_id, type: "integer", minimum: 1, required: true
      input :changes, type: "object", minProperties: 1, additionalProperties: false, required: true,
        properties: {name: {type: "string", minLength: 1, maxLength: 255},
                     description: {type: "string", maxLength: 50000},
                     meta_title: {type: "string", maxLength: 255},
                     meta_description: {type: "string", maxLength: 1000},
                     meta_keywords: {type: "string", maxLength: 1000}}

      CORE_FIELDS = %i[name description meta_title meta_description meta_keywords].freeze

      def self.registration
        # Registry entries freeze their schemas; never mutate the tool declaration.
        data = super.deep_dup
        data[:input_schema][:properties]["changes"][:properties].merge!(
          SolidusMcp.configuration.writable_resource_schema(:product)
        )
        data
      end

      protected

      def call(product_id:, changes:)
        product = policy.scope(Spree::Product, :update).find(product_id)
        product.with_lock do
          authorize!
          attributes = changes.keys.map(&:to_sym)
          extensions = SolidusMcp.configuration.resource_attributes(:product)
          attributes.each do |attribute|
            next if CORE_FIELDS.include?(attribute)
            raise ToolError, "Attribute is not writable" unless extensions.dig(attribute, :writable)
            SolidusMcp.configuration.validate_resource_attribute!(:product, product, attribute)
          end
          authorize_attributes!(product, attributes)
          product.assign_attributes(changes)
          authorize_attributes!(product, attributes)
          product.save!
        end
        {product_id: product.id, updated: true}
      end

      private

      def authorize_attributes!(product, attributes)
        policy.authorize_record!(:update, product)
        attributes.each { |attribute| policy.authorize_record!(:update, product, attribute: attribute) }
      end
    end
  end
end

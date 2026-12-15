# frozen_string_literal: true

module SolidusMcp
  module Tools
    class UpdateProductProperty < Base
      tool_name :update_product_property
      description "Preview a change to one existing Specs row from list_product_properties. Pass its exact expected_value and the new value including units. Set dry_run to false to apply."
      category "Products"
      permission "update_product_property"
      read_only false
      ability :read, "Spree::Product"
      ability :update, "Spree::Product"
      ability :read, "Spree::ProductProperty"
      ability :update, "Spree::ProductProperty"
      ability :read, "Spree::Property"
      input :product_id, type: "integer", minimum: 1, required: true
      input :product_property_id, type: "integer", minimum: 1, required: true
      input :value, type: "string", minLength: 1, maxLength: 255, required: true
      input :expected_value, anyOf: [{type: "string"}, {type: "null"}], required: true
      input :dry_run, type: "boolean", default: true

      protected

      def call(product_id:, product_property_id:, value:, expected_value:, dry_run: true)
        raise ToolError, "Value must not be blank or contain a null byte" if value.blank? || value.include?("\0")

        Spree::ProductProperty.transaction do
          row = policy.scope(Spree::ProductProperty, :update).where(product_id: product_id)
            .lock(!dry_run).find(product_property_id)
          authorize! unless dry_run
          product = policy.scope(Spree::Product, :update).find(product_id)
          policy.authorize_record!(:read, product, attribute: :product_properties)
          policy.authorize_record!(:update, product, attribute: :product_properties)
          authorize_value!(row)
          current = serializers.product_property(row)
          raise ValueConflict.new(row.value) unless row.value == expected_value

          result = current.merge(product_id: product.id, previous_value: row.value)
          next result.merge(status: "no_op") if row.value == value

          row.value = value
          authorize_value!(row)
          if dry_run
            raise ActiveRecord::RecordInvalid.new(row) unless row.valid?
            result.merge(status: "preview", proposed_value: value)
          else
            row.save!
            serializers.product_property(row).merge(product_id: product.id, status: "updated", previous_value: expected_value)
          end
        end
      end

      private

      def authorize_value!(row)
        policy.authorize_record!(:update, row)
        policy.authorize_record!(:update, row, attribute: :value)
      end
    end
  end
end

# frozen_string_literal: true

module SolidusMcp
  # Record authorization stays outside host serialization. Custom serializers are
  # trusted application code and must authorize any related records they expose.
  class Serializers
    def initialize(policy)
      @policy = policy
    end

    def product(record, extensions: false)
      @policy.authorize_record!(:read, record)
      result = serialize(:product, record) do
        record.attributes.slice("id", "name", "slug", "description", "meta_title", "meta_description", "meta_keywords")
      end
      return result unless extensions

      SolidusMcp.configuration.resource_attributes(:product).each do |name, field|
        # Registered names are owned by the extension contract, even if a
        # trusted host serializer also emits them.
        result.delete(name)
        result.delete(name.to_s)
        next unless field[:readable] && @policy.can?(:read, record, attribute: name)

        SolidusMcp.configuration.validate_resource_attribute!(:product, record, name)
        result[name.to_s] = record.read_attribute(name)
      end
      result
    end

    def product_property(row)
      @policy.authorize_record!(:read, row)
      %i[property_id position value].each { |field| @policy.authorize_record!(:read, row, attribute: field) }
      @policy.authorize_record!(:read, row.property, attribute: :name)
      {id: row.id, property_id: row.property_id, label: row.property_name, value: row.value, position: row.position}
    end

    def variant(record)
      @policy.authorize_record!(:read, record.product)
      @policy.authorize_record!(:read, record)
      record.attributes.slice("id", "product_id", "sku", "is_master")
    end

    def option_assignment(values)
      values.sort_by { |value| [value.option_type_id, value.id] }.map do |value|
        @policy.authorize_record!(:read, @policy.scope(Spree::OptionValue).find(value.id))
        type = @policy.authorize_record!(:read, @policy.scope(Spree::OptionType).find(value.option_type_id))
        {option_type_id: type.id, option_type_name: type.name, option_type_presentation: type.presentation,
         option_value_id: value.id, option_value_name: value.name, option_value_presentation: value.presentation}
      end
    end

    def price(record)
      variant(record.variant)
      @policy.authorize_record!(:read, record)
      {id: record.id, variant_id: record.variant_id, currency: record.currency,
       country_iso: record.country_iso, amount: record.amount&.to_s("F")}
    end

    def inventory(record)
      variant(record.variant)
      @policy.authorize_record!(:read, record.stock_location)
      @policy.authorize_record!(:read, record)
      {id: record.id, variant_id: record.variant_id, sku: record.variant.sku,
       stock_location_id: record.stock_location_id, count_on_hand: record.count_on_hand,
       backorderable: record.backorderable}
    end

    def order(record)
      @policy.authorize_record!(:read, record)
      serialize(:order, record) do
        status(record).merge(currency: record.currency, total: record.total.to_s("F"),
          item_total: record.item_total.to_s("F"), completed_at: record.completed_at&.iso8601)
      end
    end

    def status(record)
      @policy.authorize_record!(:read, record)
      {id: record.id, number: record.number, state: record.state,
       payment_state: record.payment_state, shipment_state: record.shipment_state}
    end

    private

    def serialize(kind, record)
      serializer = SolidusMcp.configuration.serializer_class(kind)
      return yield unless serializer

      result = serializer.call(record, context: @policy)
      valid = result.is_a?(Hash) && result.keys.all? { |key| key.is_a?(String) || key.is_a?(Symbol) }
      unless valid
        raise ToolError, "#{serializer.name} must return a Hash with string or symbol keys, not encoded JSON"
      end
      keys = result.keys.map(&:to_s)
      raise ToolError, "#{serializer.name} returned duplicate field names" unless keys.uniq == keys
      if kind == :order && (keys & %w[line_items line_items_truncated]).any?
        raise ToolError, "Order serializers cannot replace line_items or line_items_truncated"
      end
      result.dup
    end
  end
end

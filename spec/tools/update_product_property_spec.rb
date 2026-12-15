# frozen_string_literal: true

require "spec_helper"
require_relative "../support/pending_tools"

RSpec.describe SolidusMcp::Tools::UpdateProductProperty do
  let(:property) { Spree::Property.create!(name: "Max Operating Pressure", presentation: "Pressure") }
  let(:row) { product.product_properties.create!(property: property, value: "55 psi") }
  let(:arguments) do
    {product_id: product.id, product_property_id: row.id, value: "3 bar (43.5 psi)", expected_value: "55 psi"}
  end

  def edit(**overrides)
    execute("update_product_property", **arguments.merge(overrides))
  end

  context "with an existing row" do
    include_context "tool execution"

    it "previews by default without saving or touching the product" do
      original = row.attributes
      touched = product.reload.updated_at
      expect(edit).to include(status: "preview", product_id: product.id, id: row.id, property_id: property.id,
        label: property.name, previous_value: "55 psi", proposed_value: "3 bar (43.5 psi)")
      expect(row.reload.attributes).to eq(original)
      expect(product.reload.updated_at).to eq(touched)
    end

    it "saves only the requested value and reads it back without changing the shared property or other rows" do
      product.update!(description: "Original overview")
      original = row.attributes.except("value", "updated_at")
      other = create_product(sku: "OTHER")
      sibling = other.product_properties.create!(property: property, value: "100 psi")
      second = product.product_properties.create!(property: Spree::Property.create!(name: "Size", presentation: "Size"), value: "L")
      unchanged = [property, other, sibling, second].map { |record| record.reload.attributes }
      result = edit(dry_run: false)
      expect(result).to include(status: "updated", previous_value: "55 psi", product_id: product.id, id: row.id,
        label: property.name, property_id: property.id, value: "3 bar (43.5 psi)", position: row.position)
      event = SolidusMcp::ActivityEvent.last
      expect(event).to have_attributes(action: "update", status: "succeeded")
      expect(event.resource_ids).to include("product_id" => product.id, "product_property_id" => row.id)
      expect(event.attributes.to_json).not_to include("55 psi", "3 bar")
      items = execute("list_product_properties", product_id: product.id)[:items]
      expect(items.pluck(:id)).to eq([row.id, second.id])
      expect(items.first).to eq(result.except(:status, :previous_value, :product_id))
      expect(row.reload.attributes.except("value", "updated_at")).to eq(original)
      expect(product.reload.description).to eq("Original overview")
      expect([property, other, sibling, second].map { |record| record.reload.attributes }).to eq(unchanged)
    end

    it "compares exact values even when the requested value is already stored" do
      [true, false].each do |dry_run|
        expect { edit(dry_run: dry_run, expected_value: "55 psi ", value: "55 psi") }
          .to raise_error(SolidusMcp::ValueConflict) { |error| expect(error.current_value).to eq("55 psi") }
      end
      expect(row.reload.value).to eq("55 psi")
    end

    it "distinguishes a stored null from an empty string and preserves whitespace and units" do
      row.update!(value: nil)
      expect { edit(expected_value: "", dry_run: false) }.to raise_error(SolidusMcp::ValueConflict)
      edit(expected_value: nil, value: " 3 bar ", dry_run: false)
      expect(row.reload.value).to eq(" 3 bar ")
    end

    it "does not save when expected, requested and current values match" do
      original = row.attributes
      expect(edit(value: "55 psi", dry_run: false)).to include(status: "no_op", value: "55 psi")
      expect(row.reload.attributes).to eq(original)
    end

    it "never creates or moves a missing or wrong-product row" do
      other = create_product(sku: "OTHER")
      expect { edit(product_id: other.id, dry_run: false) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { edit(product_property_id: row.id + 1, dry_run: false) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(other.product_properties).to be_empty
      expect(product.product_properties.reload.pluck(:id, :value)).to eq([[row.id, "55 psi"]])
    end

    it "requires an explicit prior value, a valid string and no other changes" do
      expect { execute("update_product_property", **arguments.except(:expected_value)) }.to raise_error(MCP::Tool::InputSchema::ValidationError)
      [{value: ""}, {value: nil}, {value: 55}, {value: "a" * 256}, {dry_run: "false"}, {position: 7},
        {property_id: 1}, {property_name: "Rename"}, {expected_value: 55}].each do |invalid|
        expect { edit(**invalid) }.to raise_error(MCP::Tool::InputSchema::ValidationError)
      end
      [" \t", "a\0b"].each do |value|
        expect { edit(value: value, dry_run: false) }.to raise_error(SolidusMcp::ToolError)
      end
      expect(row.reload.value).to eq("55 psi")
    end

    it "runs model validations for both preview and apply" do
      row
      allow_any_instance_of(Spree::ProductProperty).to receive(:valid?).and_return(false)
      expect { edit }.to raise_error(ActiveRecord::RecordInvalid)
      expect { edit(dry_run: false) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(row.reload.value).to eq("55 psi")
    end

    it "requires its own write grant and OAuth scope even for preview" do
      @saved.update!(permissions: %w[update_product list_product_properties])
      expect { edit }.to raise_error(SolidusMcp::AccessDenied)
      expect { edit(dry_run: false) }.to raise_error(SolidusMcp::AccessDenied)
      expect(SolidusMcp::ActivityEvent.last.status).to eq("denied")
      @saved.update!(permissions: ["update_product_property"])
      token.update!(scopes: "mcp:read")
      expect { edit }.to raise_error(SolidusMcp::InsufficientScope)
      expect { edit(dry_run: false) }.to raise_error(SolidusMcp::InsufficientScope)
      expect(row.reload.value).to eq("55 psi")
    end

    [Spree::Product, Spree::ProductProperty].each do |model|
      it "respects scoped #{model} update access" do
        ability = Spree::Ability.new(user)
        ability.cannot :update, model, id: (model == Spree::Product) ? product.id : row.id
        allow(Spree::Ability).to receive(:new).with(user).and_return(ability)
        expect { edit(dry_run: false) }.to raise_error(ActiveRecord::RecordNotFound)
        expect(row.reload.value).to eq("55 psi")
      end
    end

    it "checks value write restrictions on the proposed row" do
      ability = Spree::Ability.new(user)
      ability.cannot :update, Spree::ProductProperty, :value, value: arguments[:value]
      allow(Spree::Ability).to receive(:new).with(user).and_return(ability)
      expect { edit }.to raise_error(SolidusMcp::AccessDenied)
      expect { edit(dry_run: false) }.to raise_error(SolidusMcp::AccessDenied)
      expect(row.reload.value).to eq("55 psi")
    end

    it "does not reveal denied values in conflict errors" do
      ability = Spree::Ability.new(user)
      ability.cannot :read, Spree::ProductProperty, :value
      allow(Spree::Ability).to receive(:new).with(user).and_return(ability)
      expect { edit(expected_value: "stale", dry_run: false) }.to raise_error(SolidusMcp::AccessDenied)
    end
  end

  context "with independently committed writes" do
    include_context "external tool execution"

    it "compares after waiting for a racing writer and invalidates the product cache key" do
      request = arguments.merge(dry_run: false)
      cache_key = product.reload.cache_key_with_version
      token_id = token.id
      user_id = user.id
      worker = nil
      Timeout.timeout(10) do
        Spree::ProductProperty.transaction do
          edit(value: "50 psi", dry_run: false)
          # The uncommitted winner is invisible to an unlocked read. Wait for
          # the second connection to block before letting the winner commit.
          pid = Queue.new
          worker = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |connection|
              pid << connection.raw_connection.backend_pid
              auth = SolidusMcp::Credential.new(Doorkeeper::AccessToken.find(token_id), TestUser.find(user_id))
              described_class.execute(credential: auth, **request)
            rescue SolidusMcp::ValueConflict => error
              error.current_value
            end
          end
          waiting_pid = pid.pop
          connection = ActiveRecord::Base.connection
          while worker.alive? && !connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{waiting_pid}))")
            Thread.pass
          end
        end
        expect(worker.value).to eq("50 psi")
      end
      expect(row.reload.value).to eq("50 psi")
      expect(product.reload.cache_key_with_version).not_to eq(cache_key)
    ensure
      worker&.kill&.join
    end
  end
end

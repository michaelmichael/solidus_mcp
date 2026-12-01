# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Resource attribute extensions" do
  let(:user) { create_user }
  let(:application) { create_application }
  let(:credential) { SolidusMcp::Credential.new(create_token(application: application, user: user), user) }
  let(:product) { create_product }
  let(:configuration) do
    config = SolidusMcp::Configuration.new
    config.endpoint_url = SolidusMcp.configuration.endpoint_url
    config.issuer_url = SolidusMcp.configuration.issuer_url
    config
  end

  before do
    config = configuration
    allow(SolidusMcp).to receive(:configuration).and_return(config)
    config.extend_resource :product do
      attribute :mcp_test_flag, type: :boolean, readable: true, writable: true
      attribute :mcp_test_label, type: :string, readable: true, max_length: 30
      attribute :mcp_test_count, type: :integer, writable: true
    end
    SolidusMcp.rebuild_registry!
    grant(application: application, user: user)
  end

  def execute(name, **arguments)
    SolidusMcp.registry.tools.fetch(name).class_name.constantize.execute(credential: credential, **arguments)
  end

  it "extends the existing write schema with only writable fields" do
    schema = SolidusMcp.registry.tools.fetch("update_product").input_schema[:properties]["changes"]
    expect(schema[:additionalProperties]).to be(false)
    expect(schema[:properties]).to include(mcp_test_flag: {type: "boolean"}, mcp_test_count: {type: "integer"})
    expect(schema[:properties]).not_to have_key(:mcp_test_label)
  end

  it "can rebuild a frozen registry repeatedly without mutating the base tool schema" do
    2.times { SolidusMcp.rebuild_registry! }
    schema = SolidusMcp::Tools::UpdateProduct.registration[:input_schema][:properties]["changes"]
    expect(schema[:properties]).to have_key(:mcp_test_flag)
    allow(SolidusMcp).to receive(:configuration).and_return(SolidusMcp::Configuration.new)
    SolidusMcp.rebuild_registry!
    schema = SolidusMcp.registry.tools.fetch("update_product").input_schema[:properties]["changes"]
    expect(schema[:properties]).not_to have_key(:mcp_test_flag)
  end

  it "reads only configured readable fields and persists both boolean values" do
    product.update!(mcp_test_label: "Visible")
    expect(execute("get_product", product_id: product.id)).to include("mcp_test_flag" => false, "mcp_test_label" => "Visible")
    execute("update_product", product_id: product.id, changes: {mcp_test_flag: true, mcp_test_count: 5})
    expect(product.reload).to have_attributes(mcp_test_flag: true, mcp_test_count: 5)
    expect(execute("get_product", product_id: product.id)).not_to have_key("mcp_test_count")
    execute("update_product", product_id: product.id, changes: {mcp_test_flag: false})
    expect(product.reload.mcp_test_flag).to be(false)
  end

  it "rejects unknown, read-only and incorrectly typed input" do
    [{mcp_test_flag: "true"}, {mcp_test_label: "No"}, {available_on: "2026-11-30"}, {arbitrary_field: true}].each do |changes|
      expect { execute("update_product", product_id: product.id, changes: changes) }.to raise_error(StandardError)
      expect(product.reload.mcp_test_flag).to be(false)
    end
    expect(product.reload.mcp_test_label).to be_nil
  end

  it "omits forbidden reads and refuses forbidden writes atomically" do
    ability = Spree::Ability.new(user)
    ability.cannot :read, Spree::Product, [:mcp_test_flag]
    ability.cannot :update, Spree::Product, [:mcp_test_flag]
    allow(Spree::Ability).to receive(:new).and_return(ability)
    expect(execute("get_product", product_id: product.id)).not_to have_key("mcp_test_flag")
    expect { execute("update_product", product_id: product.id, changes: {mcp_test_flag: true, mcp_test_count: 10}) }
      .to raise_error(SolidusMcp::AccessDenied)
    expect(product.reload).to have_attributes(mcp_test_flag: false, mcp_test_count: nil)
  end

  it "does not broaden search output or allow a custom serializer to override a configured detail field" do
    klass = Class.new
    klass.define_singleton_method(:call) { |record, context:| {id: record.id, mcp_test_flag: true, mcp_test_count: 42} }
    stub_const("HostProductSerializer", klass)
    configuration.product_serializer = "HostProductSerializer"
    expect(execute("get_product", product_id: product.id)).to eq(id: product.id, "mcp_test_flag" => false, "mcp_test_label" => nil)
    configuration.product_serializer = nil
    expect(execute("search_products", query: product.name)[:items].first).not_to have_key("mcp_test_flag")
  end

  it "rejects reserved, duplicate and unsupported declarations" do
    %i[name available_on shipping_category_id variants_attributes type].each do |name|
      expect {
        configuration.extend_resource(:product) { attribute name, type: :boolean, writable: true }
      }.to raise_error(ArgumentError, /Reserved/)
    end
    expect {
      configuration.extend_resource(:product) { attribute :mcp_test_flag, type: :boolean, writable: true }
    }.to raise_error(ArgumentError, /Duplicate/)
    expect {
      configuration.extend_resource(:product) { attribute :custom, type: :object, writable: true }
    }.to raise_error(ArgumentError, /Unsupported/)
  end

  it "refuses configured names that are not matching scalar columns" do
    configuration.extend_resource(:product) { attribute :destroy, type: :boolean, writable: true }
    SolidusMcp.rebuild_registry!
    expect { execute("update_product", product_id: product.id, changes: {destroy: true}) }
      .to raise_error(SolidusMcp::ToolError, /scalar database column/)
    expect(product.reload).to be_persisted
  end
end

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

  around do |example|
    original_registry = SolidusMcp.registry
    example.run
  ensure
    SolidusMcp.registry = original_registry
  end

  before do
    config = configuration
    allow(SolidusMcp).to receive(:configuration).and_return(config)
    grant(application: application, user: user, permissions: %w[get_product search_products update_product])
    configure_fields do
      attribute :mcp_test_flag, type: :boolean, readable: true, writable: true
      attribute :mcp_test_label, type: :string, readable: true, max_length: 30
      attribute :mcp_test_count, type: :integer, writable: true
    end
  end

  def configure_fields(&block)
    configuration.extend_resource(:product, &block)
    SolidusMcp.rebuild_registry!
  end

  def execute(name, **arguments)
    SolidusMcp.registry.tools.fetch(name).class_name.constantize.execute(credential: credential, **arguments)
  end

  def update(**changes)
    execute("update_product", product_id: product.id, changes: changes)
  end

  def details
    execute("get_product", product_id: product.id)
  end

  def rpc(server, method, **params)
    JSON.parse(server.handle_json({jsonrpc: "2.0", id: 1, method: method, params: params}.to_json)).fetch("result")
  end

  it "discovers and executes new writable fields with the existing update_product grant" do
    server = SolidusMcp::Server.build(credential: credential)
    tool = rpc(server, "tools/list").fetch("tools").find { |item| item["name"] == "update_product" }
    changes = tool.fetch("inputSchema").fetch("properties").fetch("changes")
    expect(changes["additionalProperties"]).to be(false)
    expect(changes.fetch("properties")).to include("mcp_test_flag" => {"type" => "boolean"}, "mcp_test_count" => {"type" => "integer"})
    expect(changes.fetch("properties")).not_to have_key("mcp_test_label")

    response = rpc(server, "tools/call", name: "update_product", arguments: {product_id: product.id, changes: {mcp_test_flag: true}})
    expect(response.fetch("structuredContent")).to include("updated" => true, "product_id" => product.id)
    expect(product.reload.mcp_test_flag).to be(true)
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
      expect { execute("update_product", product_id: product.id, changes: changes) }.to raise_error(MCP::Tool::InputSchema::ValidationError)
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

  it "rechecks field permission against the proposed state and rolls back the whole update" do
    ability = Spree::Ability.new(user)
    ability.cannot :update, Spree::Product, :mcp_test_count, mcp_test_flag: true
    allow(Spree::Ability).to receive(:new).and_return(ability)

    update(mcp_test_count: 3)
    expect { update(name: "Restricted", mcp_test_count: 4, mcp_test_flag: true) }.to raise_error(SolidusMcp::AccessDenied)
    expect(product.reload).to have_attributes(name: "Test product", mcp_test_count: 3, mcp_test_flag: false)
  end

  it "updates the authorized physical product column without changing the master variant" do
    configure_fields { attribute :track_inventory, type: :boolean, readable: true, writable: true }
    product.master.update!(track_inventory: true)
    update(track_inventory: false)
    expect(product.reload[:track_inventory]).to be(false)
    expect(product.master.track_inventory).to be(true)
    expect(details.fetch("track_inventory")).to be(false)
  end

  it "does not broaden search output or allow a custom serializer to override a configured detail field" do
    klass = Class.new
    klass.define_singleton_method(:call) { |record, context:| {id: record.id, mcp_test_flag: true, mcp_test_count: 42} }
    stub_const("HostProductSerializer", klass)
    configuration.product_serializer = "HostProductSerializer"
    expect(execute("get_product", product_id: product.id)).to eq(:id => product.id, "mcp_test_flag" => false, "mcp_test_label" => nil)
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

  it "rejects false rather than treating it as an omitted max_length" do
    expect {
      configuration.extend_resource(:product) { attribute :custom, type: :string, writable: true, max_length: false }
    }.to raise_error(ArgumentError, /max_length/)
    expect {
      configuration.extend_resource(:product) { attribute :custom, type: :integer, writable: true, max_length: false }
    }.to raise_error(ArgumentError, /max_length/)
  end

  it "refuses configured names that are not matching scalar columns" do
    configure_fields { attribute :destroy, type: :boolean, writable: true }
    expect { execute("update_product", product_id: product.id, changes: {destroy: true}) }
      .to raise_error(SolidusMcp::ToolError, /scalar database column/)
    expect(product.reload).to be_persisted
  end

  [
    ["a PostgreSQL integer array", :mcp_test_numbers, :integer, [1, 2], 42],
    ["a Rails-serialized text column", :mcp_test_payload, :string, {"source" => "host"}, "replacement"]
  ].each do |description, name, type, original, attempted|
    it "rejects #{description} on detail reads and updates" do
      configure_fields { attribute name, type: type, readable: true, writable: true }
      product.update!(name => original)
      expect { details }.to raise_error(SolidusMcp::ToolError, /scalar database column/)
      expect { update(name => attempted) }.to raise_error(SolidusMcp::ToolError, /scalar database column/)
      expect(product.reload[name]).to eq(original)
    end
  end

  it "does not expose a polymorphic discriminator with a host-defined column name" do
    configure_fields { attribute :mcp_test_owner_kind, type: :string, readable: true, writable: true }
    product.update!(mcp_test_owner: user)
    expect { details }.to raise_error(SolidusMcp::ToolError, /structural column/)
    expect { update(mcp_test_owner_kind: "Spree::Order") }.to raise_error(SolidusMcp::ToolError, /structural column/)
    expect(product.reload.mcp_test_owner).to eq(user)
  end

  it "can read generated and readonly columns but never claims to update them" do
    configure_fields do
      attribute :mcp_test_fixed, type: :string, readable: true, writable: true
      attribute :mcp_test_computed, type: :integer, readable: true, writable: true
    end
    update(mcp_test_count: 7)
    expect(details).to include("mcp_test_fixed" => "original", "mcp_test_computed" => 7)

    expect { update(mcp_test_fixed: "changed") }.to raise_error(SolidusMcp::ToolError, /read-only|generated/)
    expect { update(mcp_test_computed: 8) }.to raise_error(SolidusMcp::ToolError, /read-only|generated/)
    expect(product.reload).to have_attributes(mcp_test_fixed: "original", mcp_test_computed: 7)
  end

  it "honors the database character limit and signed integer range before saving" do
    configure_fields do
      attribute :mcp_test_code, type: :string, writable: true
      attribute :mcp_test_small, type: :integer, writable: true
    end
    update(mcp_test_code: "café", mcp_test_small: -32_768)
    expect(product.reload).to have_attributes(mcp_test_code: "café", mcp_test_small: -32_768)
    update(mcp_test_small: 32_767)
    expect(product.reload.mcp_test_small).to eq(32_767)

    expect { update(mcp_test_flag: true, mcp_test_code: "cafés") }.to raise_error(SolidusMcp::ToolError, /limit/)
    [-32_769, 32_768].each do |outside|
      expect { update(mcp_test_flag: true, mcp_test_small: outside) }.to raise_error(SolidusMcp::ToolError, /out of range/)
    end
    expect(product.reload).to have_attributes(mcp_test_code: "café", mcp_test_small: 32_767, mcp_test_flag: false)
  end
end

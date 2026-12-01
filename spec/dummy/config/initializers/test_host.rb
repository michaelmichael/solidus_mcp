# frozen_string_literal: true

Spree.user_class = "TestUser"
SolidusMcp.configure do |config|
  config.custom_tools = ["LoadingProbe"] if ENV["MCP_LOADING_CHECK"] == "1"
  config.product_serializer = "LoadingSerializer" if ENV["MCP_LOADING_CHECK"] == "1"
  config.endpoint_url = "https://www.example.com/mcp"
  config.issuer_url = "https://www.example.com"
  config.resource_owner_authenticator = -> { TestUser.find_by(id: request.headers["X-Test-User"]) }
end
SolidusMcp::Oauth.configure!

Rails.application.config.to_prepare do
  # Customer permissions query store orders; this host only has fixture models.
  Spree::Config.roles.roles["default"].permission_sets.clear
  unless Spree::Product.reflect_on_association(:mcp_test_owner)
    Spree::Product.serialize :mcp_test_payload, coder: JSON
    Spree::Product.attr_readonly :mcp_test_fixed
    Spree::Product.belongs_to :mcp_test_owner, polymorphic: true, foreign_type: :mcp_test_owner_kind, optional: true
  end
  if defined?(SolidusAdmin::Engine)
    SolidusAdmin::Config.authentication_method = :authenticate_test_user!
    SolidusAdmin::Config.current_user_method = :current_test_user
    # Exercise the real controller and views without the store-wide admin chrome.
    [SolidusAdmin::McpConnectionsController, SolidusAdmin::McpAdministratorsController, SolidusAdmin::McpActivityController].each do |controller|
      controller.class_eval do
        def set_layout
          false
        end
      end
    end
  end
end

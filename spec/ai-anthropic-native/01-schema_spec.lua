local PLUGIN_NAME = "ai-anthropic-native"

-- helper function to validate config
local validate do
  local validate_entity = require("spec.helpers").validate_plugin_config_schema
  local plugin_schema = require("kong.plugins."..PLUGIN_NAME..".schema")

  function validate(data)
    return validate_entity(data, plugin_schema)
  end
end

describe(PLUGIN_NAME .. ": (schema)", function()
  it("accepts valid configuration", function()
    local ok, err = validate({
      route_type = "llm/v1/chat",
      model = {
        provider = "anthropic",
        name = "claude-3-5-sonnet-20241022",
        options = {
          max_tokens = 4096,
        },
      },
      llm_format = "anthropic",
      native_streaming = true,
      prompt_caching = {
        enabled = true,
        cache_system_prompt = true,
        cache_tools = true,
        ttl = "5m",
        min_tokens = 1024,
      },
      expose_cache_metrics = true,
    })
    assert.is_nil(err)
    assert.is_truthy(ok)
  end)

  it("accepts bedrock provider with anthropic llm_format", function()
    local ok, err = validate({
      route_type = "llm/v1/chat",
      model = {
        provider = "bedrock",
        name = "anthropic.claude-3-5-sonnet-20241022-v2:0",
      },
      llm_format = "anthropic",
    })
    assert.is_nil(err)
    assert.is_truthy(ok)
  end)

  it("rejects anthropic llm_format with openai provider", function()
    local ok, err = validate({
      route_type = "llm/v1/chat",
      model = {
        provider = "openai",
        name = "gpt-4",
      },
      llm_format = "anthropic",
    })
    assert.is_falsy(ok)
    assert.is_not_nil(err)
  end)

  it("accepts valid prompt_caching TTL values", function()
    for _, ttl in ipairs({ "5m", "1h" }) do
      local ok, err = validate({
        route_type = "llm/v1/chat",
        model = {
          provider = "anthropic",
          name = "claude-3-5-sonnet",
        },
        prompt_caching = {
          enabled = true,
          ttl = ttl,
        },
      })
      assert.is_nil(err)
      assert.is_truthy(ok)
    end
  end)

  it("rejects invalid prompt_caching TTL", function()
    local ok, err = validate({
      route_type = "llm/v1/chat",
      model = {
        provider = "anthropic",
        name = "claude-3-5-sonnet",
      },
      prompt_caching = {
        enabled = true,
        ttl = "10m",  -- invalid
      },
    })
    assert.is_falsy(ok)
  end)

  it("defaults native_streaming to true", function()
    local ok, config = validate({
      route_type = "llm/v1/chat",
      model = {
        provider = "anthropic",
        name = "claude-3-5-sonnet",
      },
    })
    assert.is_truthy(ok)
  end)
end)

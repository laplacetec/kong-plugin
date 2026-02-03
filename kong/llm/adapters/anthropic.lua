-- Anthropic adapter for native Anthropic format passthrough
-- This adapter is minimal since Anthropic format is kept as-is for native streaming

local cjson = require("cjson.safe")

local _AnthropicAdapter = {}

_AnthropicAdapter.role_map = {
  ["user"] = "user",
  ["assistant"] = "assistant",
  ["system"] = "system",
}

-- Creates a new AnthropicAdapter.
-- @param o (table or nil) The object to create the adapter from.
function _AnthropicAdapter:new(o)
  o = o or {}
  setmetatable(o, self)

  self.__index = self

  -- The format ID for the adapter.
  self.FORMAT_ID = "anthropic"

  -- The LLM provider drivers compatible with the adapter.
  self.PROVIDERS_COMPATIBLE = {
    ["anthropic"] = true,
    ["bedrock"] = true,  -- Bedrock with Anthropic models
  }

  return o
end

-- Determines if the adapter is compatible with a provider.
-- @param provider (string) The provider to check compatibility with.
-- @return (boolean) True if compatible, false otherwise.
function _AnthropicAdapter:is_compatible(provider)
  return self.PROVIDERS_COMPATIBLE[provider]
end


-- Extracts metadata from an Anthropic response body and returns a table of fields to add to analytics.
-- @param response_body (string) The Anthropic response body.
-- @return res (table) The Kong AI Gateway response metadata object.
function _AnthropicAdapter:extract_metadata(response_body)
  if response_body then
    local err
    if type(response_body) == "string" then
      response_body, err = cjson.decode(response_body)
      if err then
        return nil, err
      end
    end

    if response_body.usage then
      return {
        prompt_tokens = response_body.usage.input_tokens or 0,
        completion_tokens = response_body.usage.output_tokens or 0,
        cache_creation_input_tokens = response_body.usage.cache_creation_input_tokens,
        cache_read_input_tokens = response_body.usage.cache_read_input_tokens,
      }
    end
  end

  return {
    prompt_tokens = 0,
    completion_tokens = 0,
  }
end

-- Extracts the response model version from an Anthropic response table.
-- @param response_body (table) The Anthropic response table.
-- @return model (string) The model name.
function _AnthropicAdapter:extract_response_model(response_body)
  if response_body and response_body.model then
    return response_body.model
  end
  return nil
end

-- For native Anthropic format, we keep the request as-is with minimal conversion
-- This allows native streaming passthrough
-- @param anthropic_table (table) The Anthropic request table.
-- @return req (table) The Kong request table (kept as Anthropic format).
function _AnthropicAdapter:to_kong_req(anthropic_table, _kong)
  ngx.log(ngx.DEBUG, "[anthropic-adapter] to_kong_req called")

  if not anthropic_table then
    ngx.log(ngx.DEBUG, "[anthropic-adapter] anthropic_table is nil")
    return nil
  end

  ngx.log(ngx.DEBUG, "[anthropic-adapter] anthropic_table.model: ", anthropic_table.model or "nil")
  ngx.log(ngx.DEBUG, "[anthropic-adapter] anthropic_table.messages: ", anthropic_table.messages and #anthropic_table.messages or "nil")

  -- For native Anthropic format, we preserve the request structure
  -- The request is already in Anthropic format, so we just need to ensure
  -- it has the necessary fields for Kong's internal processing

  local kong_table = {}

  -- Copy model directly
  kong_table.model = anthropic_table.model

  -- Copy stream flag
  kong_table.stream = anthropic_table.stream

  -- Copy max_tokens
  kong_table.max_tokens = anthropic_table.max_tokens

  -- Handle messages - Anthropic format is compatible enough
  if anthropic_table.messages and type(anthropic_table.messages) == "table" then
    kong_table.messages = anthropic_table.messages
  end

  -- Handle system prompt - keep in Anthropic format (can be string or array)
  if anthropic_table.system then
    kong_table.system = anthropic_table.system
  end

  -- Handle tools - keep in Anthropic format
  if anthropic_table.tools then
    kong_table.tools = anthropic_table.tools
  end

  -- Handle tool_choice
  if anthropic_table.tool_choice then
    kong_table.tool_choice = anthropic_table.tool_choice
  end

  -- Copy temperature and other parameters
  kong_table.temperature = anthropic_table.temperature
  kong_table.top_p = anthropic_table.top_p
  kong_table.top_k = anthropic_table.top_k
  kong_table.stop_sequences = anthropic_table.stop_sequences

  -- Handle metadata
  if anthropic_table.metadata then
    kong_table.metadata = anthropic_table.metadata
  end

  -- Handle extended thinking (Claude 4 feature)
  -- Anthropic SDK: thinking={type="enabled", budget_tokens=5000}
  if anthropic_table.thinking then
    kong_table.thinking = anthropic_table.thinking
  end

  return kong_table
end


-- for unit tests
if _G.TEST then
  _AnthropicAdapter._set_kong = function(this_kong)
    _G.kong = this_kong
  end
  _AnthropicAdapter._get_kong = function()
    return kong
  end
end


return _AnthropicAdapter

local ai_plugin_o11y = require("kong.llm.plugin.observability")

local _M = {
  NAME = "expose-cache-metrics",
  STAGE = "RES_TRANSFORMATION",
  DESCRIPTION = "Expose prompt cache metrics as response headers",
}

function _M:run(conf)
  -- Skip if metrics exposure not enabled
  if not conf.expose_cache_metrics then
    return true
  end

  -- Get cache metrics collected during streaming
  local cache_creation_tokens = ai_plugin_o11y.metrics_get("llm_cache_creation_input_tokens")
  local cache_read_tokens = ai_plugin_o11y.metrics_get("llm_cache_read_input_tokens")

  -- Set response headers if metrics are available
  if cache_creation_tokens and cache_creation_tokens > 0 then
    kong.response.set_header("X-Cache-Creation-Input-Tokens", tostring(cache_creation_tokens))
  end

  if cache_read_tokens and cache_read_tokens > 0 then
    kong.response.set_header("X-Cache-Read-Input-Tokens", tostring(cache_read_tokens))
  end

  -- Convenience header for cache hit detection
  local cache_hit = (cache_read_tokens or 0) > 0
  kong.response.set_header("X-Cache-Hit", cache_hit and "true" or "false")

  return true
end

return _M

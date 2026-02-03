local ai_plugin_base = require("kong.llm.plugin.base")

local NAME = "ai-anthropic-native"
local PRIORITY = 770

local AIPlugin = ai_plugin_base.define(NAME, PRIORITY)

local SHARED_FILTERS = {
  "parse-request",
  "normalize-request",
  "inject-cache-control",     -- Inject cache_control for prompt caching
  "enable-buffering",
  "normalize-response-header",
  "parse-sse-chunk",
  "normalize-sse-chunk",
  "parse-json-response",
  "normalize-json-response",
  "serialize-analytics",
  "expose-cache-metrics",     -- Expose cache metrics in response headers
}

for _, filter in ipairs(SHARED_FILTERS) do
  AIPlugin:enable(AIPlugin.register_filter(require("kong.llm.plugin.shared-filters." .. filter)))
end

return AIPlugin:as_kong_plugin()

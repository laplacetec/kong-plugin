package = "kong-plugin-ai-anthropic-native"
version = "0.1.0-1"

source = {
  url = "git://github.com/laplacetec/kong-plugin-ai-anthropic-native",
  tag = "0.1.0"
}

description = {
  summary = "Kong plugin for AI Anthropic native integration",
  detailed = [[
    A Kong plugin that provides native Anthropic AI integration with support
    for chat completions, streaming responses, and multiple LLM providers.
  ]],
  homepage = "https://github.com/laplacetec/kong-plugin-ai-anthropic-native",
  license = "Apache 2.0"
}

dependencies = {
  "lua >= 5.1"
}

build = {
  type = "builtin",
  modules = {
    -- Plugin modules
    ["kong.plugins.ai-anthropic-native.handler"] = "kong/plugins/ai-anthropic-native/handler.lua",
    ["kong.plugins.ai-anthropic-native.schema"] = "kong/plugins/ai-anthropic-native/schema.lua",

    -- LLM core modules
    ["kong.llm.init"] = "kong/llm/init.lua",
    ["kong.llm.schemas.init"] = "kong/llm/schemas/init.lua",

    -- LLM plugin framework
    ["kong.llm.plugin.base"] = "kong/llm/plugin/base.lua",
    ["kong.llm.plugin.ctx"] = "kong/llm/plugin/ctx.lua",
    ["kong.llm.plugin.observability"] = "kong/llm/plugin/observability.lua",
    ["kong.llm.plugin.crud_handler"] = "kong/llm/plugin/crud_handler.lua",

    -- Shared filters
    ["kong.llm.plugin.shared-filters.parse-request"] = "kong/llm/plugin/shared-filters/parse-request.lua",
    ["kong.llm.plugin.shared-filters.normalize-request"] = "kong/llm/plugin/shared-filters/normalize-request.lua",
    ["kong.llm.plugin.shared-filters.enable-buffering"] = "kong/llm/plugin/shared-filters/enable-buffering.lua",
    ["kong.llm.plugin.shared-filters.normalize-response-header"] = "kong/llm/plugin/shared-filters/normalize-response-header.lua",
    ["kong.llm.plugin.shared-filters.parse-sse-chunk"] = "kong/llm/plugin/shared-filters/parse-sse-chunk.lua",
    ["kong.llm.plugin.shared-filters.normalize-sse-chunk"] = "kong/llm/plugin/shared-filters/normalize-sse-chunk.lua",
    ["kong.llm.plugin.shared-filters.parse-json-response"] = "kong/llm/plugin/shared-filters/parse-json-response.lua",
    ["kong.llm.plugin.shared-filters.normalize-json-response"] = "kong/llm/plugin/shared-filters/normalize-json-response.lua",
    ["kong.llm.plugin.shared-filters.serialize-analytics"] = "kong/llm/plugin/shared-filters/serialize-analytics.lua",
    ["kong.llm.plugin.shared-filters.inject-cache-control"] = "kong/llm/plugin/shared-filters/inject-cache-control.lua",
    ["kong.llm.plugin.shared-filters.expose-cache-metrics"] = "kong/llm/plugin/shared-filters/expose-cache-metrics.lua",

    -- LLM drivers
    ["kong.llm.drivers.shared"] = "kong/llm/drivers/shared.lua",
    ["kong.llm.drivers.anthropic"] = "kong/llm/drivers/anthropic.lua",
    ["kong.llm.drivers.openai"] = "kong/llm/drivers/openai.lua",
    ["kong.llm.drivers.azure"] = "kong/llm/drivers/azure.lua",
    ["kong.llm.drivers.bedrock"] = "kong/llm/drivers/bedrock.lua",
    ["kong.llm.drivers.cohere"] = "kong/llm/drivers/cohere.lua",
    ["kong.llm.drivers.gemini"] = "kong/llm/drivers/gemini.lua",
    ["kong.llm.drivers.huggingface"] = "kong/llm/drivers/huggingface.lua",
    ["kong.llm.drivers.llama2"] = "kong/llm/drivers/llama2.lua",
    ["kong.llm.drivers.mistral"] = "kong/llm/drivers/mistral.lua",

    -- LLM adapters
    ["kong.llm.adapters.anthropic"] = "kong/llm/adapters/anthropic.lua",
    ["kong.llm.adapters.bedrock"] = "kong/llm/adapters/bedrock.lua",
    ["kong.llm.adapters.gemini"] = "kong/llm/adapters/gemini.lua",
  }
}

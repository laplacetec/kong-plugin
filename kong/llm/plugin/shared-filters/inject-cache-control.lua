local ai_plugin_ctx = require("kong.llm.plugin.ctx")

local _M = {
  NAME = "inject-cache-control",
  STAGE = "REQ_TRANSFORMATION",
  DESCRIPTION = "Inject cache_control into system prompt and tools for Anthropic prompt caching",
}

-- Helper: Deep copy a table
local function deep_copy(t)
  if type(t) ~= "table" then
    return t
  end
  local copy = {}
  for k, v in pairs(t) do
    copy[k] = deep_copy(v)
  end
  return copy
end

-- Helper: Inject cache_control to system prompt
local function inject_system_cache_control(system, cache_control)
  if type(system) == "string" then
    -- Convert string to content block array with cache_control
    return {
      { type = "text", text = system, cache_control = cache_control }
    }
  elseif type(system) == "table" then
    -- Make a deep copy and add cache_control to last text block
    local system_copy = deep_copy(system)

    -- Find last text block and add cache_control
    for i = #system_copy, 1, -1 do
      if system_copy[i] and system_copy[i].type == "text" then
        system_copy[i].cache_control = cache_control
        break
      end
    end
    return system_copy
  end
  return system
end

-- Helper: Inject cache_control to tools (last tool)
local function inject_tools_cache_control(tools, cache_control)
  if not tools or #tools == 0 then
    return tools
  end

  -- Make a deep copy to avoid modifying original
  local tools_copy = deep_copy(tools)

  -- Add cache_control to last tool
  if tools_copy[#tools_copy] then
    tools_copy[#tools_copy].cache_control = cache_control
  end
  return tools_copy
end

function _M:run(conf)
  -- Skip if caching not enabled
  if not conf.prompt_caching or not conf.prompt_caching.enabled then
    return true
  end

  -- Only for anthropic llm_format
  if conf.llm_format ~= "anthropic" then
    return true
  end

  -- Get the current request body (immutable)
  local body, source = ai_plugin_ctx.get_request_body_table_inuse()
  if not body then
    return true
  end

  -- Create a mutable copy of the body
  local new_body = deep_copy(body)

  local modified = false
  local cache_control = { type = "ephemeral" }

  -- Inject into system prompt
  if conf.prompt_caching.cache_system_prompt and new_body.system then
    new_body.system = inject_system_cache_control(new_body.system, cache_control)
    modified = true
  end

  -- Inject into tools
  if conf.prompt_caching.cache_tools and new_body.tools then
    new_body.tools = inject_tools_cache_control(new_body.tools, cache_control)
    modified = true
  end

  -- Update the request body if modified
  if modified then
    ai_plugin_ctx.set_request_body_table_inuse(new_body, _M.NAME)
    kong.log.debug("injected cache_control into request body")
  end

  return true
end

return _M

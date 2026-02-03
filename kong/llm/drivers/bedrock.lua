local _M = {}

-- imports
local cjson = require("cjson.safe")
local fmt = string.format
local ai_shared = require("kong.llm.drivers.shared")
local socket_url = require("socket.url")
local string_gsub = string.gsub
local table_insert = table.insert
local signer = require("resty.aws.request.sign")
local ai_plugin_ctx = require("kong.llm.plugin.ctx")
--

-- globals
local DRIVER_NAME = "bedrock"
local get_global_ctx, _ = ai_plugin_ctx.get_global_accessors(DRIVER_NAME)
--

local _OPENAI_ROLE_MAPPING = {
  ["system"] = "assistant",
  ["user"] = "user",
  ["assistant"] = "assistant",
  ["tool"] = "user",
}

local _OPENAI_STOP_REASON_MAPPING = {
  ["max_tokens"] = "length",
  ["end_turn"] = "stop",
  ["tool_use"] = "tool_calls",
  ["guardrail_intervened"] = "guardrail_intervened",
}

_M.bedrock_unsupported_system_role_patterns = {
  "amazon.titan.-.*",
  "cohere.command.-text.-.*",
  "cohere.command.-light.-text.-.*",
  "mistral.mistral.-7b.-instruct.-.*",
  "mistral.mixtral.-8x7b.-instruct.-.*",
}

local function to_bedrock_generation_config(request_table)
  return {
    ["maxTokens"] = request_table.max_tokens,
    ["stopSequences"] = request_table.stop,
    ["temperature"] = request_table.temperature,
    ["topP"] = request_table.top_p,
  }
end

local function to_bedrock_guardrail_config(guardrail_config)
  return guardrail_config  -- may be nil; this is handled
end

-- this is a placeholder and is archaic now,
-- leave it in for backwards compatibility
local function to_additional_request_fields(request_table)
  return {
    request_table.bedrock.additionalModelRequestFields
  }
end

-- this is a placeholder and is archaic now,
-- leave it in for backwards compatibility
local function to_tool_config(request_table)
  return {
    request_table.bedrock.toolConfig
  }
end

local function to_tools(in_tools)
  if not in_tools then
    return nil
  end

  local out_tools

  for i, v in ipairs(in_tools) do
    out_tools = out_tools or {}

    -- Support both OpenAI format (function key) and Anthropic format (direct keys)
    if v['function'] then
      -- OpenAI format: {type: "function", function: {name, description, parameters}}
      out_tools[i] = {
        toolSpec = {
          name = v['function'].name,
          description = v['function'].description,
          inputSchema = {
            json = v['function'].parameters,
          },
        },
      }
    elseif v.name then
      -- Anthropic format: {name, description, input_schema}
      out_tools[i] = {
        toolSpec = {
          name = v.name,
          description = v.description,
          inputSchema = {
            json = v.input_schema,
          },
        },
      }
      -- Preserve cache_control if present (for prompt caching with tools)
      if v.cache_control then
        out_tools[i].cachePoint = { type = "default" }
      end
    end
  end

  return out_tools
end

local function from_tool_call_response(content)
  if not content then return nil end

  local tools_used

  for _, t in ipairs(content) do
    if t.toolUse then
      tools_used = tools_used or {}

      local arguments
      if t.toolUse['input'] and next(t.toolUse['input']) then
        arguments = cjson.encode(t.toolUse['input'])
      end

      tools_used[#tools_used+1] = {
        -- set explicit numbering to ensure ordering in later modifications
          ['function'] = {
            arguments = arguments,
            name = t.toolUse.name,
          },
          id = t.toolUse.toolUseId,
          type = "function",
      }
    end
  end

  return tools_used
end

-- Transform Bedrock event to Anthropic SSE format
local function transform_bedrock_to_anthropic_sse(event_t, model_info)
  if (not event_t) or (not event_t.data) then
    return "", nil, nil
  end

  local event = cjson.decode(event_t.data)
  local event_type = event and event.headers and event.headers[":event-type"]

  if not event_type then
    return "", nil, nil
  end

  local body = event.body and cjson.decode(event.body)
  if not body then
    return "", nil, nil
  end

  local anthropic_event, anthropic_type
  local metadata = nil

  if event_type == "messageStart" then
    anthropic_type = "message_start"
    -- Use setmetatable to ensure content encodes as an empty JSON array []
    local empty_content = {}
    setmetatable(empty_content, cjson.empty_array_mt)
    anthropic_event = {
      type = "message_start",
      message = {
        id = "msg_bedrock_" .. (ngx.now() * 1000),
        type = "message",
        role = body.role or "assistant",
        content = empty_content,
        model = model_info.name,
        stop_reason = cjson.null,
        stop_sequence = cjson.null,
        usage = {
          input_tokens = 0,
          output_tokens = 0,
        },
      },
    }

  elseif event_type == "contentBlockStart" then
    local block_index = body.contentBlockIndex or 0

    -- Track that this block has been started (to avoid synthesizing duplicate start events)
    ngx.ctx.bedrock_started_blocks = ngx.ctx.bedrock_started_blocks or {}
    ngx.ctx.bedrock_started_blocks[block_index] = true

    anthropic_type = "content_block_start"
    if body.start and body.start.toolUse then
      anthropic_event = {
        type = "content_block_start",
        index = block_index,
        content_block = {
          type = "tool_use",
          id = body.start.toolUse.toolUseId,
          name = body.start.toolUse.name,
          input = {},
        },
      }
    elseif body.start and body.start.reasoningContent then
      -- Extended Thinking: Bedrock reasoningContent -> Anthropic thinking block
      anthropic_event = {
        type = "content_block_start",
        index = block_index,
        content_block = {
          type = "thinking",
          thinking = "",
        },
      }
      -- Track this as a thinking block
      ngx.ctx.bedrock_thinking_blocks = ngx.ctx.bedrock_thinking_blocks or {}
      ngx.ctx.bedrock_thinking_blocks[block_index] = true
    else
      anthropic_event = {
        type = "content_block_start",
        index = block_index,
        content_block = {
          type = "text",
          text = "",
        },
      }
    end

  elseif event_type == "contentBlockDelta" then
    local block_index = body.contentBlockIndex or 0

    -- Track started content blocks using ngx.ctx
    ngx.ctx.bedrock_started_blocks = ngx.ctx.bedrock_started_blocks or {}
    ngx.ctx.bedrock_thinking_blocks = ngx.ctx.bedrock_thinking_blocks or {}

    -- Check if this is a thinking block (Extended Thinking)
    local is_thinking_block = ngx.ctx.bedrock_thinking_blocks[block_index] or
                              (body.delta and body.delta.reasoningContent)

    -- Check if we need to synthesize a content_block_start event
    local prefix_sse = ""
    if not ngx.ctx.bedrock_started_blocks[block_index] then
      ngx.ctx.bedrock_started_blocks[block_index] = true

      if is_thinking_block then
        -- Mark as thinking block for future deltas
        ngx.ctx.bedrock_thinking_blocks[block_index] = true
        -- Synthesize content_block_start for thinking blocks
        local start_event = {
          type = "content_block_start",
          index = block_index,
          content_block = {
            type = "thinking",
            thinking = "",
          },
        }
        prefix_sse = fmt("event: content_block_start\ndata: %s\n\n", cjson.encode(start_event))
      else
        -- Synthesize content_block_start for text blocks
        local start_event = {
          type = "content_block_start",
          index = block_index,
          content_block = {
            type = "text",
            text = "",
          },
        }
        prefix_sse = fmt("event: content_block_start\ndata: %s\n\n", cjson.encode(start_event))
      end
    end

    anthropic_type = "content_block_delta"
    if body.delta and body.delta.reasoningContent then
      -- Extended Thinking: Bedrock reasoningContent -> Anthropic thinking_delta
      anthropic_event = {
        type = "content_block_delta",
        index = block_index,
        delta = {
          type = "thinking_delta",
          thinking = body.delta.reasoningContent.text or "",
        },
      }
    elseif body.delta and body.delta.toolUse then
      -- For tool use, synthesize tool_use content_block_start if needed
      if prefix_sse ~= "" then
        local tool_start_event = {
          type = "content_block_start",
          index = block_index,
          content_block = {
            type = "tool_use",
            id = body.delta.toolUse.toolUseId or ("tool_" .. block_index),
            name = body.delta.toolUse.name or "unknown",
            input = {},
          },
        }
        prefix_sse = fmt("event: content_block_start\ndata: %s\n\n", cjson.encode(tool_start_event))
      end
      anthropic_event = {
        type = "content_block_delta",
        index = block_index,
        delta = {
          type = "input_json_delta",
          partial_json = body.delta.toolUse.input or "",
        },
      }
    else
      anthropic_event = {
        type = "content_block_delta",
        index = block_index,
        delta = {
          type = "text_delta",
          text = (body.delta and body.delta.text) or "",
        },
      }
    end

    -- Return with prefix if we synthesized content_block_start
    if prefix_sse ~= "" then
      local delta_sse = fmt("event: %s\ndata: %s\n\n", anthropic_type, cjson.encode(anthropic_event))
      return prefix_sse .. delta_sse, nil, nil
    end

  elseif event_type == "contentBlockStop" then
    local block_index = body.contentBlockIndex or 0
    -- Dedupe: Track sent content_block_stop events
    ngx.ctx.bedrock_stopped_blocks = ngx.ctx.bedrock_stopped_blocks or {}
    if ngx.ctx.bedrock_stopped_blocks[block_index] then
      return "", nil, nil  -- Already sent, skip duplicate
    end
    ngx.ctx.bedrock_stopped_blocks[block_index] = true

    anthropic_type = "content_block_stop"
    anthropic_event = {
      type = "content_block_stop",
      index = block_index,
    }

  elseif event_type == "messageStop" then
    -- Store the stop reason for the final metadata event
    -- Don't emit message_delta here - wait for metadata event with usage info
    ngx.ctx.bedrock_stop_reason = body.stopReason
    return "", nil, nil  -- Don't emit anything, metadata will send the final event

  elseif event_type == "metadata" then
    -- Dedupe: Only send metadata once
    if ngx.ctx.bedrock_metadata_sent then
      return "", nil, nil  -- Already sent, skip duplicate
    end
    ngx.ctx.bedrock_metadata_sent = true

    -- Debug: Log the full usage object to see what Bedrock returns
    if body.usage then
      ngx.log(ngx.DEBUG, "[bedrock] metadata usage: ", cjson.encode(body.usage))
    end

    local input_tokens = body.usage and body.usage.inputTokens or 0
    local output_tokens = body.usage and body.usage.outputTokens or 0
    -- Bedrock uses different field names for cache metrics
    local cache_creation = body.usage and body.usage.cacheWriteInputTokenCount
    local cache_read = body.usage and body.usage.cacheReadInputTokenCount

    metadata = {
      prompt_tokens = input_tokens,
      completion_tokens = output_tokens,
      cache_creation_input_tokens = cache_creation,
      cache_read_input_tokens = cache_read,
    }

    -- Use the actual stop_reason from messageStop, not hardcoded end_turn
    local stop_reason = ngx.ctx.bedrock_stop_reason or "end_turn"

    -- Build usage object with cache tokens (Anthropic format)
    local usage = {
      input_tokens = input_tokens,
      output_tokens = output_tokens,
    }
    -- Only include cache tokens if they exist
    if cache_creation then
      usage.cache_creation_input_tokens = cache_creation
    end
    if cache_read then
      usage.cache_read_input_tokens = cache_read
    end

    anthropic_type = "message_delta"
    anthropic_event = {
      type = "message_delta",
      delta = {
        stop_reason = stop_reason,
        stop_sequence = cjson.null,
      },
      usage = usage,
    }
    -- Return SSE with metadata
    local sse = fmt("event: %s\ndata: %s\n\n", anthropic_type, cjson.encode(anthropic_event))
    return sse, nil, metadata
  end

  if anthropic_event then
    local sse = fmt("event: %s\ndata: %s\n\n", anthropic_type, cjson.encode(anthropic_event))
    return sse, nil, metadata
  end

  return "", nil, nil
end

local function handle_stream_event(event_t, model_info, route_type)
  -- NEW: Preserve mode - convert to Anthropic SSE format
  if route_type == "stream/preserve" then
    return transform_bedrock_to_anthropic_sse(event_t, model_info)
  end

  local new_event, metadata

  if (not event_t) or (not event_t.data) then
    return "", nil, nil
  end

  -- decode and determine the event type
  local event = cjson.decode(event_t.data)
  local event_type = event and event.headers and event.headers[":event-type"]

  if not event_type then
    return "", nil, nil
  end

  local body = event.body and cjson.decode(event.body)

  if not body then
    return "", nil, nil
  end

  if event_type == "messageStart" then
    new_event = {
      choices = {
        [1] = {
          delta = {
            content = "",
            role = body.role,
          },
          index = 0,
          logprobs = cjson.null,
        },
      },
      model = model_info.name,
      object = "chat.completion.chunk",
      system_fingerprint = cjson.null,
    }

  elseif event_type == "contentBlockStart" then
    -- check for tool-usage entrypoint
    if body.start and body.start.toolUse then
      local tool_name = body.start.toolUse.name
      local tool_id = body.start.toolUse.toolUseId

      new_event = {
        choices = {
          [1] = {
            delta = {
              tool_calls = {
                {
                  index = body.contentBlockIndex,
                  id = tool_id,
                  ['function'] = {
                    name = tool_name,
                    arguments = "",
                  },
                }
              }
            },
            index = 0,
            logprobs = cjson.null,
          },
        },
        model = model_info.name,
        object = "chat.completion.chunk",
        system_fingerprint = cjson.null,
      }
    end

  elseif event_type == "contentBlockDelta" then
    -- check for async streamed tool parameters
    if body.delta and body.delta.toolUse then
      new_event = {
        choices = {
          [1] = {
            delta = {
              tool_calls = {
                {
                  index = body.contentBlockIndex,
                  ['function'] = {
                    arguments = body.delta.toolUse.input,
                  },
                }
              }
            },
            index = 0,
            logprobs = cjson.null,
          },
        },
        model = model_info.name,
        object = "chat.completion.chunk",
        system_fingerprint = cjson.null,
      }

    else
      new_event = {
        choices = {
          [1] = {
            delta = {
              content = (body.delta
                     and body.delta.text)
                     or "",
            },
            index = 0,
            logprobs = cjson.null,
          },
        },
        model = model_info.name,
        object = "chat.completion.chunk",
        system_fingerprint = cjson.null,
      }
    end

  elseif event_type == "messageStop" then
    new_event = {
      choices = {
        [1] = {
          delta = {},
          index = 0,
          finish_reason = _OPENAI_STOP_REASON_MAPPING[body.stopReason] or "stop",
          logprobs = cjson.null,
        },
      },
      model = model_info.name,
      object = "chat.completion.chunk",
    }

  elseif event_type == "metadata" then
    metadata = {
      prompt_tokens = body.usage and body.usage.inputTokens or 0,
      completion_tokens = body.usage and body.usage.outputTokens or 0,
    }

    new_event = ai_shared._CONST.SSE_TERMINATOR

  -- "contentBlockStop" is absent because it is not used for anything here
  end

  if new_event then
    if new_event ~= ai_shared._CONST.SSE_TERMINATOR then
      new_event = cjson.encode(new_event)
    end

    return new_event, nil, metadata
  else
    return nil, nil, metadata  -- caller code will handle "unrecognised" event types
  end
end

local function to_bedrock_chat_openai(request_table, model_info, route_type)
  if not request_table then
    local err = "empty request table received for transformation"
    ngx.log(ngx.ERR, "[bedrock] ", err)
    return nil, nil, err
  end

  local new_r = {}

  -- anthropic models support variable versions, just like self-hosted
  new_r.anthropic_version = model_info.options and model_info.options.anthropic_version
                         or "bedrock-2023-05-31"

  if request_table.messages and #request_table.messages > 0 then
    local system_prompts = {}

    for i, v in ipairs(request_table.messages) do
      -- for 'system', we just concat them all into one Bedrock instruction
      if v.role and v.role == "system" then
        system_prompts[#system_prompts+1] = { text = v.content }

      elseif v.role and v.role == "tool" then
        local tool_literal_content
        local tool_execution_content, err = cjson.decode(v.content)
        if err then
          return nil, nil, "failed to decode function response arguments, not JSON format"
        end

        if type(tool_execution_content) == "table" then
          tool_literal_content = {
            json = tool_execution_content
          }

        else
          tool_literal_content = {
            json = {
              result = tool_execution_content
            }
          }
        end

        local content = {
          {
            toolResult = {
              toolUseId = v.tool_call_id,
              content = {
                tool_literal_content
              },
              status = v.status,
            },
          },
        }

        new_r.messages = new_r.messages or {}
        table_insert(new_r.messages, {
          role = _OPENAI_ROLE_MAPPING[v.role or "user"],  -- default to 'user'
          content = content,
        })

      else
        local content
        if type(v.content) == "table" then
          content = v.content

        elseif v.tool_calls and (type(v.tool_calls) == "table") then
          for k, tool in ipairs(v.tool_calls) do
            local inputs, err = cjson.decode(tool['function'].arguments)
            if err then
              return nil, nil, "failed to decode function response arguments from assistant's message, not JSON format"
            end

            content = {
              {
                toolUse = {
                  toolUseId = tool.id,
                  name = tool['function'].name,
                  input = inputs,
                },
              },
            }
          end

        else
          content = {
            {
              text = v.content or ""
            },
          }
        end

        -- for any other role, just construct the chat history as 'parts.text' type
        new_r.messages = new_r.messages or {}
        table_insert(new_r.messages, {
          role = _OPENAI_ROLE_MAPPING[v.role or "user"],  -- default to 'user'
          content = content,
        })
      end
    end

    -- only works for some models
    if #system_prompts > 0 then
      for _, p in ipairs(_M.bedrock_unsupported_system_role_patterns) do
        if model_info.name:find(p) then
          return nil, nil, "system prompts are unsupported for model '" .. model_info.name
        end
      end

      new_r.system = system_prompts
    end
  end

  -- Handle top-level 'system' field (Anthropic format)
  -- This takes precedence over system messages in the messages array
  if request_table.system then
    local system_blocks = {}
    if type(request_table.system) == "string" then
      -- Simple string system prompt
      system_blocks[1] = { text = request_table.system }
    elseif type(request_table.system) == "table" then
      -- Array of content blocks (Anthropic format)
      for _, block in ipairs(request_table.system) do
        -- Add text block
        system_blocks[#system_blocks + 1] = { text = block.text or "" }
        -- Bedrock requires cachePoint as a SEPARATE block after the text block
        -- Anthropic: { type: "text", text: "...", cache_control: {...} }
        -- Bedrock: [{ text: "..." }, { cachePoint: { type: "default" } }]
        if block.cache_control then
          system_blocks[#system_blocks + 1] = { cachePoint = { type = "default" } }
        end
      end
    end
    if #system_blocks > 0 then
      new_r.system = system_blocks
    end
  end

  new_r.inferenceConfig = to_bedrock_generation_config(request_table)
  new_r.guardrailConfig = to_bedrock_guardrail_config(request_table.guardrailConfig)

  -- backwards compatibility
  new_r.toolConfig = request_table.bedrock
                 and request_table.bedrock.toolConfig
                 and to_tool_config(request_table)

  if request_table.tools
      and type(request_table.tools) == "table"
      and #request_table.tools > 0 then

    new_r.toolConfig = new_r.toolConfig or {}
    new_r.toolConfig.tools = to_tools(request_table.tools)
  end

  new_r.additionalModelRequestFields = request_table.bedrock
                                   and request_table.bedrock.additionalModelRequestFields
                                   and to_additional_request_fields(request_table)

  -- Handle Extended Thinking (Claude 4 feature)
  -- Anthropic SDK: thinking={type="enabled", budget_tokens=5000}
  -- Bedrock API: additionalModelRequestFields.reasoning_config={type="enabled", budget_tokens=5000}
  if request_table.thinking then
    new_r.additionalModelRequestFields = new_r.additionalModelRequestFields or {}
    new_r.additionalModelRequestFields.reasoning_config = {
      type = request_table.thinking.type or "enabled",
      budget_tokens = request_table.thinking.budget_tokens,
    }
    -- Extended thinking requires temperature to not be set (or set to 1)
    -- Remove temperature, top_p, top_k from inferenceConfig when thinking is enabled
    if new_r.inferenceConfig then
      new_r.inferenceConfig.temperature = nil
      new_r.inferenceConfig.topP = nil
      new_r.inferenceConfig.topK = nil
    end
  end

  return new_r, "application/json", nil
end

local function from_bedrock_chat_openai(response, model_info, route_type)
  local response, err = cjson.decode(response)

  if err then
    local err_client = "failed to decode response from Bedrock"
    ngx.log(ngx.ERR, fmt("[bedrock] %s: %s", err_client, err))
    return nil, err_client
  end

  local client_response = {}
  client_response.choices = {}

  if response.output
        and response.output.message
        and response.output.message.content
        and #response.output.message.content > 0 then

    client_response.choices[1] = {
      index = 0,
      message = {
        role = "assistant",
        content = response.output.message.content[1].text,  -- may be nil
        tool_calls = from_tool_call_response(response.output.message.content),
      },
      finish_reason = _OPENAI_STOP_REASON_MAPPING[response.stopReason] or "stop",
    }
    client_response.object = "chat.completion"
    client_response.model = model_info.name

  else -- probably a server fault or other unexpected response
    local err = "no generation candidates received from Bedrock, or max_tokens too short"
    ngx.log(ngx.ERR, "[bedrock] ", err)
    return nil, err
  end

  -- process analytics
  if response.usage then
    client_response.usage = {
      prompt_tokens = response.usage.inputTokens,
      completion_tokens = response.usage.outputTokens,
      total_tokens = response.usage.totalTokens,
    }
  end

  client_response.trace = response.trace  -- may be nil, **do not** map to cjson.null

  return cjson.encode(client_response)
end

local transformers_to = {
  ["llm/v1/chat"] = to_bedrock_chat_openai,
}

local transformers_from = {
  ["llm/v1/chat"] = from_bedrock_chat_openai,
  ["stream/llm/v1/chat"] = handle_stream_event,
  ["stream/preserve"] = handle_stream_event,  -- For native Anthropic SSE conversion
}

function _M.from_format(response_string, model_info, route_type)
  ngx.log(ngx.DEBUG, "converting from ", model_info.provider, "://", route_type, " type to kong")

  -- MUST return a string, to set as the response body
  if not transformers_from[route_type] then
    return nil, fmt("no transformer available from format %s://%s", model_info.provider, route_type)
  end

  local ok, response_string, err, metadata = pcall(transformers_from[route_type], response_string, model_info, route_type)
  if not ok then
    err = response_string
  end
  if err then
    return nil, fmt("transformation failed from type %s://%s: %s",
                    model_info.provider,
                    route_type,
                    err or "unexpected_error"
                  )
  end

  return response_string, nil, metadata
end

function _M.to_format(request_table, model_info, route_type)
  ngx.log(ngx.DEBUG, "converting from kong type to ", model_info.provider, "/", route_type)

  if route_type == "preserve" then
    -- do nothing
    return request_table, nil, nil
  end
  
  if not transformers_to[route_type] then
    return nil, nil, fmt("no transformer for %s://%s", model_info.provider, route_type)
  end

  request_table = ai_shared.merge_config_defaults(request_table, model_info.options, model_info.route_type)

  local ok, response_object, content_type, err = pcall(
    transformers_to[route_type],
    request_table,
    model_info
  )
  if err or (not ok) then
    return nil, nil, fmt("error transforming to %s://%s: %s", model_info.provider, route_type, err)
  end

  return response_object, content_type, nil
end

function _M.subrequest(body, conf, http_opts, return_res_table, identity_interface)
  -- use shared/standard subrequest routine
  local body_string, err

  if type(body) == "table" then
    body_string, err = cjson.encode(body)
    if err then
      return nil, nil, "failed to parse body to json: " .. err
    end
  elseif type(body) == "string" then
    body_string = body
  else
    return nil, nil, "body must be table or string"
  end

  -- may be overridden
  local f_url = conf.model.options and conf.model.options.upstream_url
  if not f_url then  -- upstream_url override is not set
    local uri = fmt(ai_shared.upstream_url_format[DRIVER_NAME], identity_interface.interface.config.region)
    local path = fmt(
      ai_shared.operation_map[DRIVER_NAME][conf.route_type].path,
      conf.model.name,
      "converse")

    f_url = uri ..path
  end

  local parsed_url = socket_url.parse(f_url)
  local method = ai_shared.operation_map[DRIVER_NAME][conf.route_type].method

  -- do the IAM auth and signature headers
  identity_interface.interface.config.signatureVersion = "v4"
  identity_interface.interface.config.endpointPrefix = "bedrock"

  local r = {
    headers = {},
    method = method,
    path = parsed_url.path,
    host = parsed_url.host,
    port = tonumber(parsed_url.port) or 443,
    body = body_string,
  }

  local signature, err = signer(identity_interface.interface.config, r)
  if not signature then
    return nil, "failed to sign AWS request: " .. (err or "NONE")
  end

  local headers = {
    ["Accept"] = "application/json",
    ["Content-Type"] = "application/json",
  }
  headers["Authorization"] = signature.headers["Authorization"]
  if signature.headers["X-Amz-Security-Token"] then 
    headers["X-Amz-Security-Token"] = signature.headers["X-Amz-Security-Token"]
  end
  if signature.headers["X-Amz-Date"] then
    headers["X-Amz-Date"] = signature.headers["X-Amz-Date"]
  end

  local res, err, httpc = ai_shared.http_request(f_url, body_string, method, headers, http_opts, return_res_table)
  if err then
    return nil, nil, "request to ai service failed: " .. err
  end

  if return_res_table then
    return res, res.status, nil, httpc
  else
    -- At this point, the entire request / response is complete and the connection
    -- will be closed or back on the connection pool.
    local status = res.status
    local body   = res.body

    if status > 299 then
      return body, res.status, "status code " .. status
    end

    return body, res.status, nil
  end
end

function _M.header_filter_hooks(body)
  -- nothing to parse in header_filter phase
end

function _M.post_request(conf)
  if ai_shared.clear_response_headers[DRIVER_NAME] then
    for i, v in ipairs(ai_shared.clear_response_headers[DRIVER_NAME]) do
      kong.response.clear_header(v)
    end
  end
end

function _M.pre_request(conf, body)
  -- force gzip for bedrock because brotli and others break streaming
  kong.service.request.set_header("Accept-Encoding", "gzip, identity")

  return true, nil
end

-- returns err or nil
function _M.configure_request(conf, aws_sdk)
  local model = ai_plugin_ctx.get_request_model_table_inuse()
  if not model or type(model) ~= "table" or model.provider ~= DRIVER_NAME then
    return nil, "invalid model parameter"
  end

  local operation = get_global_ctx("stream_mode") and "converse-stream"
                                                             or "converse"

  local f_url = model.options and model.options.upstream_url
  if not f_url then  -- upstream_url override is not set
    local uri = fmt(ai_shared.upstream_url_format[DRIVER_NAME], aws_sdk.config.region)
    -- URL-encode the model name (including slashes) for ARNs
    local encoded_model_name = ngx.escape_uri(model.name)
    local path = fmt(
      ai_shared.operation_map[DRIVER_NAME][conf.route_type].path,
      encoded_model_name,
      operation)

    f_url = uri ..path
    kong.log.debug("bedrock f_url: ", f_url)
    kong.log.debug("bedrock path: ", path)
    kong.log.debug("bedrock encoded_model_name: ", encoded_model_name)
  end

  local parsed_url = socket_url.parse(f_url)

  if model.options and model.options.upstream_path then
    -- upstream path override is set (or templated from request params)
    parsed_url.path = model.options.upstream_path
  end

  -- if the path is read from a URL capture, ensure that it is valid
  parsed_url.path = (parsed_url.path and string_gsub(parsed_url.path, "^/*", "/")) or "/"

  ai_shared.override_upstream_url(parsed_url, conf, model)

  kong.service.request.set_path(parsed_url.path)
  kong.service.request.set_scheme(parsed_url.scheme)
  kong.service.set_target(parsed_url.host, (tonumber(parsed_url.port) or 443))

  -- do the IAM auth and signature headers
  aws_sdk.config.signatureVersion = "v4"
  aws_sdk.config.endpointPrefix = "bedrock"

  -- Kong's set_path() will URL-encode the path again, so for signing we need
  -- to use the same double-encoded path that Kong will send
  local path_for_signing = parsed_url.path:gsub("%%", "%%25")  -- Encode % to %25
  kong.log.debug("bedrock path for signing: ", path_for_signing)

  local r = {
    headers = {},
    method = ai_shared.operation_map[DRIVER_NAME][conf.route_type].method,
    path = path_for_signing,
    host = parsed_url.host,
    port = tonumber(parsed_url.port) or 443,
    body = kong.request.get_raw_body()
  }

  local signature, err = signer(aws_sdk.config, r)
  if not signature then
    return nil, "failed to sign AWS request: " .. (err or "NONE")
  end

  kong.service.request.set_header("Authorization", signature.headers["Authorization"])
  if signature.headers["X-Amz-Security-Token"] then 
    kong.service.request.set_header("X-Amz-Security-Token", signature.headers["X-Amz-Security-Token"])
  end
  if signature.headers["X-Amz-Date"] then
    kong.service.request.set_header("X-Amz-Date", signature.headers["X-Amz-Date"])
  end

  return true
end


if _G._TEST then
  -- export locals for testing
  _M._to_tools = to_tools
  _M._to_bedrock_chat_openai = to_bedrock_chat_openai
  _M._from_tool_call_response = from_tool_call_response
end


return _M

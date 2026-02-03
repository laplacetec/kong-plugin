local PLUGIN_NAME = "ai-anthropic-native"

describe(PLUGIN_NAME .. ": (unit tests)", function()

  describe("inject-cache-control filter", function()
    local inject_cache_control

    setup(function()
      inject_cache_control = require("kong.llm.plugin.shared-filters.inject-cache-control")
    end)

    it("has correct NAME and STAGE", function()
      assert.equal("inject-cache-control", inject_cache_control.NAME)
      assert.equal("REQ_TRANSFORMATION", inject_cache_control.STAGE)
    end)
  end)

  describe("expose-cache-metrics filter", function()
    local expose_cache_metrics

    setup(function()
      expose_cache_metrics = require("kong.llm.plugin.shared-filters.expose-cache-metrics")
    end)

    it("has correct NAME and STAGE", function()
      assert.equal("expose-cache-metrics", expose_cache_metrics.NAME)
      assert.equal("RES_POST_PROCESSING", expose_cache_metrics.STAGE)
    end)
  end)

end)

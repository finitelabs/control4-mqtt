-- The MQTT event entity: the keypad tap its BUTTON_LINK binding sends, and the events items declare naming the
-- device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_event.lua

local T = require("testlib")

require("c4_shim")

-- Tests that an MQTT event drives its BUTTON_LINK binding with what a Control4
-- keypad sends for a tap, by driving MqttEvent:_processValue and reading what
-- reaches C4.
--
-- DO_CLICK and DO_RELEASE are the two mutually exclusive terminations of one
-- press, and a bound load reads DO_RELEASE as the end of a hold.
--
-- Regression test for DRV-120.
do
  require("lib.utils")

  local bindings = require("lib.bindings")
  local MqttEvent = require("mqtt.entities.event")

  local BINDING_ID = 4242

  --- Drive an event with a payload and return every command C4 received, in order.
  ---
  --- Captured at C4.SendToProxy rather than the global SendToProxy of the same
  --- name: the global is a wrapper in lib/utils.lua that forwards through C4Call,
  --- so stubbing it would measure the argument the entity passed instead of what
  --- came out the far end of the path the driver actually takes.
  local function triggerAndCapture(item, eventType, bindingId)
    local captured = {}
    local realSend = C4.SendToProxy
    local realBinding = bindings.getDynamicBinding
    C4.SendToProxy = function(_, idBinding, strCommand, tParams, strType)
      table.insert(captured, { idBinding = idBinding, command = strCommand, params = tParams, type = strType })
    end
    bindings.getDynamicBinding = function()
      return bindingId ~= nil and { bindingId = bindingId } or nil
    end
    local ok, err = pcall(function()
      MqttEvent:new(item, 1):_processValue(eventType, eventType)
    end)
    C4.SendToProxy = realSend
    bindings.getDynamicBinding = realBinding
    if not ok then
      error(err, 0)
    end
    return captured
  end

  local function commandsOf(captured)
    local commands = {}
    for i, call in ipairs(captured) do
      commands[i] = call.command
    end
    return commands
  end

  --------------------------------------------------------------------------------
  T.section("a received event sends the keypad tap sequence")
  --------------------------------------------------------------------------------

  local tap = triggerAndCapture({ id = "e1", name = "Doorbell" }, "single_press", BINDING_ID)

  T.eq("DO_PUSH then DO_CLICK, and nothing else", commandsOf(tap), { "DO_PUSH", "DO_CLICK" })
  T.eq("exactly two commands", #tap, 2)
  T.eq("DO_PUSH is first", tap[1].command, "DO_PUSH")
  T.eq("DO_CLICK terminates the press", tap[2].command, "DO_CLICK")

  for i, call in ipairs(tap) do
    T.neq(string.format("command %d is not DO_RELEASE", i), call.command, "DO_RELEASE")
    T.eq(string.format("command %d goes to the button binding", i), call.idBinding, BINDING_ID)
    T.eq(string.format("command %d is sent as a COMMAND", i), call.type, "COMMAND")
    T.eq(string.format("command %d carries no parameters", i), call.params, {})
  end

  --------------------------------------------------------------------------------
  T.section("an event type the filter rejects sends nothing")
  --------------------------------------------------------------------------------

  -- The negative control for the section above: it proves the captured sequence
  -- comes from the button path this file is measuring and not from entity setup.
  local filtered =
    triggerAndCapture({ id = "e2", name = "Remote", eventTypeFilter = "single_press" }, "double_press", BINDING_ID)

  T.eq("no commands reach C4", commandsOf(filtered), {})

  local accepted = triggerAndCapture(
    { id = "e3", name = "Remote", eventTypeFilter = "single_press, double_press" },
    "double_press",
    BINDING_ID
  )

  T.eq("an accepted type still sends the pair", commandsOf(accepted), { "DO_PUSH", "DO_CLICK" })

  --------------------------------------------------------------------------------
  T.section("an event with no binding registered sends nothing")
  --------------------------------------------------------------------------------

  local unbound = triggerAndCapture({ id = "e4", name = "Orphan" }, "single_press", nil)

  T.eq("no commands reach C4", commandsOf(unbound), {})
end

-- Tests that the events MQTT Universal adds at runtime put NAME in their
-- descriptions. Director replaces NAME with the device's name, and Composer Pro
-- titles a script with the description, so without it the title does not say
-- which device the event is from.
do
  require("lib.utils")

  local MqttDevice = require("mqtt.entities.device")
  local MqttEvent = require("mqtt.entities.event")

  --- Declared events as name -> description.
  local function declared()
    local out = {}
    for _, event in pairs(ShimEvents()) do
      out[event.name] = event.description
    end
    return out
  end

  T.section("The availability events name the device")
  ShimResetEvents()
  MqttDevice:registerAvailabilityEvents(true)
  T.eq("declared", declared(), {
    ["Device Available"] = "When NAME becomes available",
    ["Device Unavailable"] = "When NAME becomes unavailable",
  })

  T.section("An event item's Triggered event names the device")
  ShimResetEvents()
  MqttEvent:new({ id = "e1", name = "Doorbell" }, 1):registerBinding()
  T.eq("declared", declared(), {
    ["Doorbell Triggered"] = "When NAME MQTT event 'Doorbell' receives a matching message",
  })
end

T.finish()

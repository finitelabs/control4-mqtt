-- The MQTT variable entity: what a variable item shows after programming writes it, and non-finite payloads
-- rejected for the numeric types.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_variable.lua

local T = require("testlib")

require("c4_shim")

-- What an MQTT variable item shows after programming writes it, by writing the variable the way Director does and
-- driving the entity with MQTT messages.
--
-- A programming write is published to the command topic. The device's next report of its state topic is what the
-- variable shows, whether the device took the write or kept its earlier value.
do
  require("lib.utils")

  local MqttVariable = require("mqtt.entities.variable")

  local published = {}
  C4.SendToProxy = function(_, _, strCommand, tParams)
    if strCommand == "PUBLISH" then
      table.insert(published, tParams.payload)
    end
  end

  --- Programming sets the variable: Director changes it, then calls the driver's OnVariableChanged.
  local function programmingWrites(name, value)
    C4:SetVariable(name, value)
    OnVariableChanged(name)
  end

  local function newVariable(name, itemType)
    local variable = MqttVariable:new({
      id = name,
      name = name,
      itemType = itemType,
      stateTopic = "hvac/" .. name,
      commandTopic = "hvac/" .. name .. "/set",
    }, 1)
    variable:registerVariable()
    return variable
  end

  --------------------------------------------------------------------------------
  T.section("a write the device refuses gives way to its report")
  --------------------------------------------------------------------------------

  do
    local mode = newVariable("Mode", "STRING")
    mode:onMessage("auto")
    programmingWrites("Mode", "eco")
    T.eq("the write is published", published, { "eco" })
    T.eq("and shows until the device answers", Variables["Mode"], "eco")
    mode:onMessage("auto")
    T.eq("the device keeping auto puts auto back", Variables["Mode"], "auto")
  end

  do
    local setpoint = newVariable("Setpoint", "FLOAT")
    setpoint:onMessage("20")
    programmingWrites("Setpoint", "35")
    setpoint:onMessage("20")
    T.eq("a number too", Variables["Setpoint"], "20")
  end

  --------------------------------------------------------------------------------
  T.section("a write the device takes stays")
  --------------------------------------------------------------------------------

  do
    local mode = newVariable("Fan", "STRING")
    mode:onMessage("low")
    programmingWrites("Fan", "high")
    T.check("the device's echo is a change", mode:onMessage("high"))
    T.eq("the variable shows it", Variables["Fan"], "high")
    T.check("a repeat is not", not mode:onMessage("high"))
  end
end

-- Tests that a non-finite MQTT payload is rejected at the numeric variable entity, by driving
-- _processValue with the payload string a broker would deliver and reading what
-- reaches C4.
--
-- The payloads are strings rather than 0/0 because a failed probe publishes the
-- text "nan", and tonumber parses "nan", "inf" and an overflowing literal into
-- real non-finite numbers, which a nil guard lets through.
--
-- Regression test for DRV-122.
do
  require("lib.utils")

  local MqttVariable = require("mqtt.entities.variable")

  local NONFINITE = { "nan", "NaN", "-nan", "inf", "-inf", "INF", "infinity", "1e999", "-1e999" }

  --------------------------------------------------------------------------------
  T.section("a numeric variable rejects a non-finite payload")
  --------------------------------------------------------------------------------

  -- Values:update coerces a FLOAT or NUMBER with tonumber, so an unguarded "nan"
  -- would make the C4 variable hold the string "nan", and every comparison on it
  -- in Control4 programming would compare a non-number.
  for _, varType in ipairs({ "FLOAT", "NUMBER" }) do
    local name = "Setpoint " .. varType
    local variable = MqttVariable:new({ id = name, name = name, itemType = varType }, 1)

    T.check("a finite payload is a change", variable:_processValue("19", "19") == true)
    T.eq(varType .. " holds the payload", Variables[name], "19")

    for _, payload in ipairs(NONFINITE) do
      local accepted = variable:_processValue(payload, payload)
      T.check(string.format("%s rejects %q", varType, payload), accepted == false)
      T.eq(string.format("%s keeps its last good value past %q", varType, payload), Variables[name], "19")
    end

    T.check("a later finite payload is still a change", variable:_processValue("20.5", "20.5") == true)
    T.eq(varType .. " holds the later payload", Variables[name], "20.5")
  end

  --------------------------------------------------------------------------------
  T.section("the guard is scoped to the numeric variable types")
  --------------------------------------------------------------------------------

  -- The negative control for the section above. "nan" is a legitimate STRING
  -- payload, so a guard that fired on the value rather than on the declared type
  -- would silently drop it.
  local text = MqttVariable:new({ id = "Mode Text", name = "Mode Text", itemType = "STRING" }, 1)
  T.check("a STRING variable accepts nan", text:_processValue("nan", "nan") == true)
  T.eq("and stores it verbatim", Variables["Mode Text"], "nan")
  T.check("a STRING variable accepts inf", text:_processValue("inf", "inf") == true)
  T.eq("and stores that verbatim too", Variables["Mode Text"], "inf")

  local flag = MqttVariable:new({ id = "Mode Flag", name = "Mode Flag", itemType = "BOOL" }, 1)
  T.check("a BOOL variable still accepts a truthy payload", flag:_processValue("on", "on") == true)
  T.eq("and coerces it", Variables["Mode Flag"], "1")
  T.check("a BOOL variable still accepts nan", flag:_processValue("nan", "nan") == true)
  T.eq("and coerces it to false", Variables["Mode Flag"], "0")
end

T.finish()

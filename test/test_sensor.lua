-- The MQTT sensor entity: what a temperature or humidity item tells its bound consumer, the binding payload
-- every consumer can read, and non-finite payloads dropped.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_sensor.lua

local T = require("testlib")

require("c4_shim")

-- When an MQTT temperature or humidity item tells its bound consumer a reading, by driving the entity with MQTT
-- messages and reading what reaches C4.SendToProxy.
--
-- A reading goes out when it changes. The first one after a start or a broker rebind goes out even when it equals
-- the last, since a bound thermostat comes back from a controller restart with none.
do
  require("lib.utils")

  local bindings = require("lib.bindings")
  local MqttSensor = require("mqtt.entities.sensor")

  local sent = {}
  C4.SendToProxy = function(_, idBinding, strCommand, tParams, strMessage)
    table.insert(sent, { idBinding = idBinding, command = strCommand, params = tParams, message = strMessage })
  end

  --- The VALUE of each send, in order.
  local function told()
    local out = {}
    for _, call in ipairs(sent) do
      table.insert(out, call.params.VALUE)
    end
    return out
  end

  --- A fresh sensor with its binding registered and nothing yet sent.
  local function newSensor(itemType)
    bindings:reset()
    ShimResetDynamicBindings()
    local sensor = MqttSensor:new({ id = "s1", name = "Probe", itemType = itemType, stateTopic = "probe/state" }, 1)
    sensor:registerBinding()
    sent = {}
    return sensor
  end

  --------------------------------------------------------------------------------
  T.section("a reading goes out when it changes")
  --------------------------------------------------------------------------------

  do
    local sensor = newSensor("TEMPERATURE")
    sensor:onMessage("21.5")
    sensor:onMessage("21.5")
    sensor:onMessage("21.5")
    T.eq("three equal readings go out once", told(), { 21.5 })
    sensor:onMessage("22")
    T.eq("a new reading goes out", told(), { 21.5, 22 })
    sensor:onMessage("22", true)
    T.eq("re-reading the last message sends nothing", told(), { 21.5, 22 })
    T.eq("as VALUE_CHANGED", sent[1] and sent[1].command, "VALUE_CHANGED")
    T.eq("sent as a NOTIFY", sent[1] and sent[1].message, "NOTIFY")
  end

  do
    local sensor = newSensor("HUMIDITY")
    sensor:onMessage("48")
    sensor:onMessage("48")
    T.eq("humidity too", told(), { 48 })
    T.eq("as a NOTIFY", sent[1] and sent[1].message, "NOTIFY")
  end

  --------------------------------------------------------------------------------
  T.section("the first reading after a start or a rebind goes out")
  --------------------------------------------------------------------------------

  do
    local sensor = newSensor("TEMPERATURE")
    sensor:onMessage("21.5")
    sensor:reset()
    sensor:onMessage("21.5", true)
    T.eq("an unchanged reading after a broker rebind goes out again", told(), { 21.5, 21.5 })
  end

  do
    local restarted = newSensor("TEMPERATURE")
    restarted:onMessage("21.5", true)
    T.eq("after a start, the retained reading goes out", told(), { 21.5 })
  end

  --------------------------------------------------------------------------------
  T.section("a bind and GET_VALUE still get the reading")
  --------------------------------------------------------------------------------

  do
    local sensor = newSensor("TEMPERATURE")
    sensor:onMessage("21.5")
    local id = bindings:getDynamicBinding("MqttSensor", sensor:getBindingKey()).bindingId
    sent = {}
    OnBindingChanged(id, "TEMPERATURE_VALUE", true, 900, 1)
    ReceivedFromProxy(id, "GET_VALUE", {})
    T.eq("each gets the reading", told(), { 21.5, 21.5 })
  end
end

-- Tests that a non-finite MQTT payload is rejected at the sensor entity, by driving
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

  local bindings = require("lib.bindings")
  local MqttSensor = require("mqtt.entities.sensor")

  local BINDING_ID = 7311
  local NONFINITE = { "nan", "NaN", "-nan", "inf", "-inf", "INF", "infinity", "1e999", "-1e999" }

  --- Feed a payload to a sensor and return what changed and what reached C4.
  ---
  --- Captured at C4.SendToProxy rather than the global SendToProxy of the same
  --- name: the global is a wrapper in lib/utils.lua that forwards through C4Call,
  --- so stubbing it would measure the argument the entity passed instead of what
  --- came out the far end of the path the driver actually takes.
  local function feed(sensor, payload)
    local captured = {}
    local realSend = C4.SendToProxy
    local realBinding = bindings.getDynamicBinding
    C4.SendToProxy = function(_, idBinding, strCommand, tParams)
      table.insert(captured, { idBinding = idBinding, command = strCommand, params = tParams })
    end
    bindings.getDynamicBinding = function()
      return { bindingId = BINDING_ID }
    end
    local ok, changedOrErr = pcall(function()
      return sensor:_processValue(payload, payload)
    end)
    C4.SendToProxy = realSend
    bindings.getDynamicBinding = realBinding
    if not ok then
      error(changedOrErr, 0)
    end
    return changedOrErr, captured
  end

  local function newSensor(name, itemType)
    return MqttSensor:new({ id = name, name = name, itemType = itemType }, 1)
  end

  --------------------------------------------------------------------------------
  T.section("a temperature sensor reports a finite reading")
  --------------------------------------------------------------------------------

  -- The positive control for every rejection below: it fixes what a reading that
  -- is meant to get through looks like on the far side.
  local temp = newSensor("Probe Temperature", "TEMPERATURE")

  local changed, sent = feed(temp, "21.5")
  T.check("the first reading is a change", changed == true)
  T.eq("one command reaches C4", #sent, 1)
  T.eq("it is a VALUE_CHANGED on the sensor binding", sent[1].command, "VALUE_CHANGED")
  T.eq("VALUE carries the reading", sent[1].params.VALUE, 21.5)
  T.eq("CELSIUS carries it too", sent[1].params.CELSIUS, 21.5)
  T.eq("the cached state is the reading", temp:getValue(), 21.5)
  T.eq("the C4 variable holds the reading", Variables["Probe Temperature"], "21.5")

  --------------------------------------------------------------------------------
  T.section("a non-finite reading is dropped and the last good one stands")
  --------------------------------------------------------------------------------

  for _, payload in ipairs(NONFINITE) do
    local rejected, alsoSent = feed(temp, payload)
    T.check(string.format("%q is not reported as a change", payload), rejected == false)
    T.eq(string.format("%q sends nothing to the binding", payload), #alsoSent, 0)
    T.eq(string.format("%q leaves the cached state alone", payload), temp:getValue(), 21.5)
    T.eq(string.format("%q leaves the C4 variable alone", payload), Variables["Probe Temperature"], "21.5")
  end

  --------------------------------------------------------------------------------
  T.section("a repeated non-finite reading does not churn")
  --------------------------------------------------------------------------------

  -- NaN never equals itself, so an unguarded value would count as a change on
  -- every redelivery and re-notify the proxy each time the device published.
  local churn = newSensor("Churn Temperature", "TEMPERATURE")
  local firstChanged = feed(churn, "nan")
  local secondChanged, secondSent = feed(churn, "nan")
  T.check("the first nan is not a change", firstChanged == false)
  T.check("nor is the second", secondChanged == false)
  T.eq("and the second sends nothing", #secondSent, 0)
  T.eq("nothing was cached to compare against", churn:getValue(), nil)

  --------------------------------------------------------------------------------
  T.section("the guard does not block readings it should pass")
  --------------------------------------------------------------------------------

  changed, sent = feed(temp, "22.5")
  T.check("a later finite reading is still a change", changed == true)
  T.eq("and still reaches the binding", Select(sent, 1, "params", "VALUE"), 22.5)
  T.eq("and still updates the C4 variable", Variables["Probe Temperature"], "22.5")

  changed, sent = feed(temp, "0")
  T.check("a genuine zero is a change", changed == true)
  T.eq("zero is not confused with a rejection", Select(sent, 1, "params", "VALUE"), 0)

  changed, sent = feed(temp, "-40")
  T.check("a negative reading is a change", changed == true)
  T.eq("and reaches the binding", Select(sent, 1, "params", "VALUE"), -40)

  --------------------------------------------------------------------------------
  T.section("a non-numeric payload is still rejected the way it always was")
  --------------------------------------------------------------------------------

  local rejected, nothing = feed(temp, "warm")
  T.check("text is not a change", rejected == false)
  T.eq("text sends nothing", #nothing, 0)
  T.eq("text leaves the last good reading in place", temp:getValue(), -40)

  --------------------------------------------------------------------------------
  T.section("the humidity path is guarded too")
  --------------------------------------------------------------------------------

  local humidity = newSensor("Probe Humidity", "HUMIDITY")

  changed, sent = feed(humidity, "48")
  T.check("a finite humidity is a change", changed == true)
  T.eq("it reaches the binding as a percentage", Select(sent, 1, "params", "SCALE"), "PERCENT")

  rejected, nothing = feed(humidity, "inf")
  T.check("an infinite humidity is not a change", rejected == false)
  T.eq("and sends nothing", #nothing, 0)
  T.eq("and leaves the last good reading in place", humidity:getValue(), 48)
end

-- Tests that the MQTT sensor entity emits a binding payload every consumer can
-- read, by driving MqttSensor:sendValue and reading what reaches C4.
--
-- The helpers' own behavior is covered by test_sensor_params.lua. What is
-- checked here is the call site: a thermostat bound to a sensor reads the
-- temperature from CELSIUS and never looks at VALUE or SCALE, and crashes when
-- TIMESTAMP is absent, so a payload of only VALUE and SCALE can't be read.
--
-- Regression test for DRV-121.
do
  require("lib.utils")

  local bindings = require("lib.bindings")
  local MqttSensor = require("mqtt.entities.sensor")

  local BINDING_ID = 4001

  bindings.getDynamicBinding = function()
    return { bindingId = BINDING_ID }
  end

  --- Drive a sensor and return the payload C4 received.
  ---
  --- Captured at C4.SendToProxy rather than the global SendToProxy of the same
  --- name: the global is a wrapper in lib/utils.lua that forwards through C4Call,
  --- so stubbing it would measure the argument the entity passed instead of what
  --- came out the far end of the path the driver actually takes.
  local function sendAndCapture(item, value)
    local captured = nil
    local real = C4.SendToProxy
    C4.SendToProxy = function(_, idBinding, strCommand, tParams)
      captured = { idBinding = idBinding, command = strCommand, params = tParams }
    end
    local ok, err = pcall(function()
      MqttSensor:new(item, 1):sendValue(value)
    end)
    C4.SendToProxy = real
    if not ok then
      error(err, 0)
    end
    return captured
  end

  local function temperatureItem(scale)
    return { id = "t1", name = "Probe", itemType = "TEMPERATURE", temperatureScale = scale }
  end

  --------------------------------------------------------------------------------
  T.section("a Celsius temperature carries every key convention")
  --------------------------------------------------------------------------------

  local celsius = sendAndCapture(temperatureItem("Celsius"), 21.5)

  T.check("the send reached C4", celsius ~= nil, "no SendToProxy call")
  T.eq("goes to the sensor binding", celsius.idBinding, BINDING_ID)
  T.eq("as VALUE_CHANGED", celsius.command, "VALUE_CHANGED")
  T.eq("VALUE is the measured number", celsius.params.VALUE, 21.5)
  T.eq("SCALE names the measured scale", celsius.params.SCALE, "CELSIUS")
  T.eq("CELSIUS is what a bound thermostat reads", celsius.params.CELSIUS, 21.5)
  T.eq("FAHRENHEIT is converted alongside", celsius.params.FAHRENHEIT, 70.7)

  --------------------------------------------------------------------------------
  T.section("a Fahrenheit sensor keeps VALUE in the scale it measured")
  --------------------------------------------------------------------------------

  -- The scale is per-item configuration, so VALUE stays in it for consumers that
  -- read VALUE, and CELSIUS goes alongside for those that read Celsius.
  local fahrenheit = sendAndCapture(temperatureItem("Fahrenheit"), 70.7)

  T.eq("VALUE is left as measured", fahrenheit.params.VALUE, 70.7)
  T.eq("SCALE says so", fahrenheit.params.SCALE, "FAHRENHEIT")
  T.eq("CELSIUS is converted for a bound thermostat", fahrenheit.params.CELSIUS, 21.5)
  T.eq("FAHRENHEIT round-trips", fahrenheit.params.FAHRENHEIT, 70.7)

  --------------------------------------------------------------------------------
  T.section("humidity carries no temperature keys")
  --------------------------------------------------------------------------------

  -- PERCENT is not a temperature scale, so a CELSIUS here would be a converted
  -- humidity reading: a number a bound thermostat would happily act on.
  local humidity = sendAndCapture({ id = "h1", name = "Probe", itemType = "HUMIDITY" }, 55)

  T.eq("VALUE is the percentage", humidity.params.VALUE, 55)
  T.eq("SCALE is PERCENT", humidity.params.SCALE, "PERCENT")
  T.eq("no CELSIUS", humidity.params.CELSIUS, nil)
  T.eq("no FAHRENHEIT", humidity.params.FAHRENHEIT, nil)

  --------------------------------------------------------------------------------
  T.section("TIMESTAMP is present and fresh on every payload")
  --------------------------------------------------------------------------------

  -- A bound thermostat discards a reading stamped older than 900 seconds and
  -- crashes on one with no stamp at all, so both properties are asserted rather
  -- than presence alone. Bounded generously: what is under test is that the stamp
  -- is epoch seconds from os.time(), not the clock.
  local now = os.time()
  for _, case in ipairs({
    { what = "celsius", captured = celsius },
    { what = "fahrenheit", captured = fahrenheit },
    { what = "humidity", captured = humidity },
  }) do
    local stamp = case.captured.params.TIMESTAMP
    T.check(case.what .. ": TIMESTAMP is a number", type(stamp) == "number", type(stamp))
    T.check(
      case.what .. ": TIMESTAMP is epoch seconds within a thermostat's 900s gate",
      type(stamp) == "number" and stamp > now - 900 and stamp <= now,
      stamp
    )
  end
end

T.finish()

-- MQTT Universal's start: what OnDriverLateInit does when a property's handler fails, and the dynamic events it
-- declares again, by loading the driver as each build compiles it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_universal_late_init.lua

local T = require("testlib")

require("c4_shim")

-- MQTT Universal's start: what OnDriverLateInit does when a property's handler fails, by loading the driver as each
-- build compiles it and reading what is printed and reported.
do
  require("drivers-common-public.global.timer")
  local F = require("c4_fixtures")

  local ROOT = (debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./") .. "../"
  local DRIVER = ROOT .. "drivers/mqtt_universal/driver.lua"

  package.preload["cloud-client-byte"] = function()
    return {}
  end

  local configInfo = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "version" then
      return "20261106"
    elseif section == "minimum_os_version" then
      return "3.3.0"
    end
    return configInfo(self, section)
  end
  function C4:UpdateProperty(name, value)
    Properties[name] = value
  end

  --- Every property driver.xml declares, empty, with logging set as given.
  --- @param logLevel string
  --- @param logMode string
  local function freshProperties(logLevel, logMode)
    Properties = {}
    local f = assert(io.open(ROOT .. "drivers/mqtt_universal/driver.xml"))
    for name in f:read("*a"):gmatch("<property>%s*<name>(.-)</name>") do
      Properties[name] = ""
    end
    f:close()
    Properties["Log Level"] = logLevel
    Properties["Log Mode"] = logMode
  end

  --- Load `build` and start it with the handler of one property, "Boom", raising `message`.
  --- @param build string
  --- @param message string
  --- @param monitoring? string Cloud Monitoring's value, "Disabled" unless given.
  --- @return boolean ok Whether OnDriverLateInit returned.
  --- @return string output What it printed.
  local function startWithFailingProperty(build, message, monitoring)
    freshProperties("1 - Error", "Print")
    Properties["Boom"] = ""
    Properties["Cloud Monitoring"] = monitoring or "Disabled"
    F.dofileBuild(DRIVER, build)
    OPC.Boom = function()
      error(message, 0)
    end
    OnDriverInit()
    local ok, _, output = T.capture(function()
      OnDriverLateInit("DIT_STARTUP")
    end)
    OPC.Boom = nil
    CancelTimer("LogMode")
    return ok, output
  end

  --------------------------------------------------------------------------------
  T.section("an error from a property's handler at start is printed and the start carries on")
  --------------------------------------------------------------------------------

  do
    local ok, output = startWithFailingProperty("oss", "payload is 100%")
    T.check("OnDriverLateInit returns", ok)
    T.eq("and the driver is initialized", gInitialized, true)
    T.contains("the error goes to the driver's log at Error", output, "[ERROR]: OPC.Boom Lua error:")
    T.contains("as written", output, "payload is 100%")
  end

  --------------------------------------------------------------------------------
  T.section("in a DriverCentral build with Cloud Monitoring on it is also reported")
  --------------------------------------------------------------------------------

  do
    local diagnostics = require("lib.diagnostics")
    local reported = {}
    diagnostics.captureError = function(_, message, _, source)
      table.insert(reported, { message = message, source = source })
    end
    -- This build carries no server, so Cloud Monitoring is made available here.
    diagnostics._available = true
    local ok = startWithFailingProperty("drivercentral", "boom", "Enabled")
    diagnostics.captureError = nil
    T.check("OnDriverLateInit returns", ok)
    T.eq("one error, with where it came from", reported, { { message = "boom", source = "OPC.Boom" } })
  end
end

-- MQTT Universal declares its events again in OnDriverLateInit. Director drops a driver's dynamic events at a controller
-- reboot, keeping the driver's records of them, and C4:AddEvent and C4:DeleteEvent are not safe during OnDriverInit.
-- The shim takes them at any time, so this records when they are called.
do
  local F = require("c4_fixtures")
  package.preload["cloud-client-byte"] = function()
    return {}
  end

  local events = require("lib.events")

  local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"

  local configInfo = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "minimum_os_version" then
      return "3.3.0"
    elseif section == "version" then
      return "20261105"
    end
    return configInfo(self, section)
  end

  -- An event from the last run: the driver's record stays, and the reboot has dropped the event from Director.
  local eventId = events:getOrAddEvent("Item", "doorbell", "Doorbell pressed", "The doorbell was pressed").eventId
  ShimResetEvents()

  local f = assert(io.open(HERE .. "../drivers/mqtt_universal/driver.xml"))
  for name in f:read("*a"):gmatch("<property>%s*<name>(.-)</name>") do
    Properties[name] = ""
  end
  f:close()

  local adds, deletes = 0, 0
  local addEvent, deleteEvent = C4.AddEvent, C4.DeleteEvent
  function C4:AddEvent(...)
    adds = adds + 1
    return addEvent(self, ...)
  end
  function C4:DeleteEvent(...)
    deletes = deletes + 1
    return deleteEvent(self, ...)
  end

  F.dofileBuild(HERE .. "../drivers/mqtt_universal/driver.lua", "drivercentral")

  T.section("OnDriverInit leaves the events alone")
  do
    OnDriverInit()
    T.eq("it declares none", adds, 0)
    T.eq("and deletes none", deletes, 0)
  end

  T.section("OnDriverLateInit declares them again")
  do
    ShimLateInit("DIT_STARTUP")
    T.eq("the event is back under its id", (ShimEvents()[eventId] or {}).name, "Doorbell pressed")
  end
end

T.finish()

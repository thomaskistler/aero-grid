-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local load = assert(loadfile(root .. "/tests/support/module_loader.lua"))(root)
local support, detector, config =
    load("lib/services.lua"), load("lib/flight_service.lua"), load("lib/flight_config.lua")
local scheduler = load("lib/scheduler.lua")
local equal = assert(loadfile(root .. "/tests/support/assertions.lua"))().assertEqual
local modules = {
    telemetry = load("lib/telemetry_service.lua"),
    control = load("lib/control_service.lua"),
    smart = load("lib/smart_flight.lua"),
}

--- Run one tick the way a widget callback does: setup, then the broker's
--- tasks through a scheduler with room for all of them. The second pass
--- checks that nothing runs twice in a tick.
local queues = setmetatable({}, { __mode = "k" })
local function pump(owner, now)
    local filename = owner:identity()
    if filename ~= owner.filename then
        owner:reset(filename)
    end
    local queue = queues[owner]
    if not queue then
        queue = { scheduler = scheduler.new({ capacity = 1000 }), list = {} }
        queues[owner] = queue
    end
    local runner = queue.scheduler
    owner.schedulers[runner] = true
    for _ = 1, 2 do
        owner:setup(now, true)
        local tasks = owner:tasks()
        if tasks ~= queue.list then
            for index = 1, #queue.list do
                runner.remove(queue.list[index])
            end
            for index = 1, #tasks do
                runner.add(tasks[index])
            end
            queue.list = tasks
        end
        runner.run(now, 1000)
    end
end

local function fixture(cadence)
    local radio = {
        now = 0,
        count = 39,
        arms = { false, false },
        motor = 0,
        filename = "model1.yml",
        writes = 0,
        sounds = 0,
        lines = {},
        fileAccesses = 0,
        dateReads = 0,
        sticky = false,
        commands = {},
        full = false,
        rssi = 80,
    }
    local env = {
        getTime = function()
            return radio.now
        end,
        getInfo = function()
            return { filename = radio.filename, name = "Test" }
        end,
        getFieldInfo = function(name)
            local index = tonumber(string.match(name, "^telem(%d+)$"))
            if index and radio.sensors and radio.sensors[index - 1] then
                return { id = 100 + index, unit = radio.sensors[index - 1].unit }
            end
            return name == "ch3" and { id = 1, name = name }
        end,
        getModule = function(index)
            return { Type = index == 0 and 5 or 0 }
        end,
        getSensor = function(index)
            assert(not radio.failSmart, "Smart sensor reader failed")
            return radio.sensors and radio.sensors[index]
        end,
        getSourceValue = function(id)
            local sample = radio.samples and radio.samples[id]
            if sample then
                if sample.period then
                    local packetAt = math.floor(math.min(radio.now, sample.stoppedAt or radio.now) / sample.period)
                        * sample.period
                    if packetAt < (sample.firstAt or 0) then
                        return nil
                    end
                    local age = radio.now - packetAt
                    local value = type(sample.value) == "function" and sample.value(packetAt) or sample.value
                    if radio.now == sample.unavailableAt then
                        return value, false, false
                    end
                    if type(value) == "table" then
                        value = { lat = value.lat, lon = value.lon, delay = math.floor(age / 16) }
                    end
                    return value, age < 1000, age < sample.freshTicks
                end
                return sample.value, sample.current ~= false, sample.fresh ~= false
            end
        end,
        getValue = function()
            assert(not radio.failTelemetry, "telemetry reader failed")
            return radio.motor
        end,
        getRSSI = function()
            return radio.rssi
        end,
        getSwitchIndex = function(name)
            return tonumber(string.match(name, "^L(%d+)$"))
        end,
        getSwitchValue = function(index)
            if index == 20 then
                return radio.sticky
            end
            assert(not radio.failControl, "control reader failed")
            return radio.arms[index]
        end,
        getGlobalVariable = function(index)
            if radio.external then
                return radio.external[index]
            end
            return radio.count
        end,
        setGlobalVariable = function()
            error("AeroGrid must never write a global variable")
        end,
        getGlobalVariableDetails = function()
            return { min = 0, max = 999, prec = 0 }
        end,
        getDateTime = function()
            radio.dateReads = radio.dateReads + 1
            return { year = 2026, mon = 10, day = 28, hour = 1, min = 0 }
        end,
        playTone = function()
            radio.sounds = radio.sounds + 1
        end,
        playNumber = function() end,
        fileOpen = function(_, access)
            radio.fileAccesses = radio.fileAccesses + 1
            return access ~= "r" and {} or nil
        end,
        fileWrite = function(_, line)
            radio.lines[#radio.lines + 1] = line
        end,
        fileClose = function() end,
        getLogicalSwitch = function()
            return { func = 17, v1 = 0, v2 = 0, v3 = 0, ["and"] = 0, delay = 0, duration = 0 }
        end,
        setStickySwitch = function(index, value)
            if radio.full then
                return true
            end

            equal(index, 19)
            radio.commands[#radio.commands + 1] = value
            radio.sticky = value
            return false
        end,
    }
    local owner = detector.newBroker(env, support, modules, config)
    local publish = owner.setDocument
    function owner:setDocument(document)
        document.flightCount = document.flightCount or radio.count
        if document.armed == nil then
            document.armed = "L01"
        end
        return publish(self, document)
    end
    owner.store = {
        counter = load("lib/flight_count.lua"),
        prepareCount = function(_, _, previous, value)
            return true, { baseRevision = owner.document.revision, value = value }
        end,
        commit = function(_, prepared)
            radio.count, radio.writes = prepared.value, radio.writes + 1
            assert(not radio.failCount, "uncertain count persistence")
            return true,
                {
                    revision = owner.document.revision,
                    flight = owner.document.flight,
                    sessionReset = owner.document.sessionReset,
                    flightCount = prepared.value,
                }
        end,
    }
    owner:reset(radio.filename)
    local settings =
        config.resolve({ minFlightDuration = 1, disarmDuration = 1, announcements = true, flightSwitch = "L20" })
    owner:setDocument({ revision = 1, flight = settings })
    local first, second = {}, {}
    radio.participants = { first, second }
    local function participant()
        return { modelFilename = radio.filename, layoutName = "Test" }
    end
    owner.members[first], owner.members[second] = participant(), participant()
    local function step(count)
        for _ = 1, count or 1 do
            radio.now = radio.now + (cadence or 20)
            pump(owner, radio.now)
        end
    end
    return owner, radio, step, first, second, participant
end

do
    local owner = fixture()
    owner:setDocument({ revision = 3 })
    owner.settingsError = "record failed"
    owner:prepare(100)
    equal(owner.view.persistenceError, "record failed", "ordinary detection must not hide adoption failures")
    owner:setDocument({ revision = 3 })
    assert(not owner.view.persistenceError and not owner.settingsError)
end

do
    local owner, radio, step = fixture()
    local clock = { year = 2026, mon = 12, day = 31, hour = 23, min = 59, sec = 58 }
    owner.env.getDateTime = function()
        radio.dateReads = radio.dateReads + 1
        return clock
    end
    radio.external = { [8] = 842 }
    local settings = config.resolve(owner.document.flight)
    settings.countSource = "gv9"
    owner:setDocument({ revision = 2, flight = settings })
    step(3)
    radio.arms[1] = true
    step(15)
    local start = owner:boundaries(0)[1]
    equal(start.header, nil, "only completed flights need a header snapshot")
    equal(radio.dateReads, 0, "active flight polls do not read the wall clock")
    radio.arms[1], radio.rssi = false, 0
    step(15)
    local ended = owner:boundaries(0)[2]
    local header = assert(ended.header)
    equal(header.flight, 842, "use the external displayed count, not the internal count")
    equal(header.model, "Test")
    equal(header.startedAt, start.at)
    equal(header.observedAt, ended.observedAt)
    equal(header.identity.sequence, ended.sequence)
    equal(header.identity.epoch, ended.epoch)
    equal(radio.dateReads, 1)
    clock.year, clock.min = 2027, 0
    radio.external[8] = 843
    owner.env.getInfo = function()
        return { filename = radio.filename, name = "Renamed" }
    end
    step(3)
    equal(owner.view.displayCount, 843)
    equal(header.flight, 842, "later counts cannot relabel a completed flight")
    equal(header.model, "Test", "later model names cannot relabel a completed flight")
    equal(header.date.year, 2026, "copy the clock rather than retaining the API's table")
    equal(header.date.min, 59)
    for _, target in ipairs({ header, header.date, header.identity }) do
        assert(not pcall(function()
            target.changed = true
        end), "published header metadata must be read-only")
    end
    owner.env.getDateTime = nil
    owner.env.getGlobalVariableDetails = function()
        return { prec = 1 }
    end
    radio.arms[1], radio.rssi = true, 80
    step(15)
    radio.arms[1], radio.rssi = false, 0
    step(15)
    local unknown = owner:boundaries(0)[4].header
    equal(unknown.flight, nil, "an unavailable count stays unknown")
    equal(unknown.date, nil, "a missing clock stays unknown")
    assert(unknown.identity.sequence ~= header.identity.sequence, "successive flights have distinct identities")
    owner:reset("other.yml")
    assert(owner.epoch ~= header.identity.epoch, "model changes establish a different identity epoch")
    equal(header.date.year, 2026, "reset cannot change an earlier snapshot")
end

do
    local owner, radio, step = fixture()
    radio.external = { [7] = 2, [8] = 501 }
    local values = config.resolve(owner.document.flight)
    values.countSource = "gv9"
    owner:setDocument({ revision = 2, flight = values })
    step(3)
    equal(owner.view.displayCount, 501)
    radio.arms[1] = true
    step(20)
    equal(owner.view.count, 40)
    equal(owner.view.displayCount, 501, "external display never stops internal counting")
    local session = owner.session
    values = config.resolve(values)
    values.countSource = "gv8gv9"
    owner:setDocument({ revision = 3, flight = values })
    step(3)
    equal(owner.session, session)
    equal(owner.readyAfterDisarm, nil, "display changes do not inhibit the detector")
    equal(owner.view.displayCount, 2501)
    owner.env.getGlobalVariableDetails = function()
        return { prec = 1 }
    end
    step(3)
    equal(owner.view.countAvailable, false)
    assert(owner.view.sourceError and not owner.view.countError)
    radio.arms[1], radio.rssi = false, 0
    step(15)
    radio.arms[1], radio.rssi = true, 80
    step(20)
    equal(owner.view.count, 41, "invalid external data must not block internal counting")
    equal(radio.external[8], 501)
    equal(radio.external[7], 2)
end

for _, source in ipairs({ "gv9", "gv8gv9" }) do
    for _, available in ipairs({ true, false }) do
        local owner, radio, step = fixture()
        radio.external = { [7] = 2, [8] = 842 }
        local settings = config.resolve(owner.document.flight)
        settings.countSource = source
        owner:setDocument({ revision = 2, flight = settings })
        step(3)
        radio.arms[1] = true
        step(15)
        radio.arms[1], radio.rssi = false, 0
        repeat
            step(1)
        until owner.session.disarmedAt
        while radio.now + 20 - owner.session.disarmedAt < 100 do
            step(1)
        end
        assert(owner.view.active, "the completion callback has not run yet")
        equal(owner.view.displayCount, source == "gv9" and 842 or 2842)
        radio.external[7], radio.external[8] = 3, available and 843 or 1000
        step(1)
        local ended = assert(owner:boundaries(0)[2], "this callback confirms the end")
        local expected = available and (source == "gv9" and 843 or 3843) or nil
        equal(ended.header.flight, expected, "completion must snapshot the current validated external count")
        equal(owner.view.displayCount, expected)
        equal(owner.view.countAvailable, available)
    end
end

do
    local owner, radio, step = fixture()
    radio.rssi, radio.arms[1] = 0, true
    step(20)
    equal(radio.writes, 0, "a receiver is required by default")
    equal(owner.view.phase, "ground")
    radio.rssi = 80
    step(3)
    equal(owner.view.phase, "starting")
    radio.rssi = 0
    step(10)
    equal(owner.view.phase, "ground", "link loss resets an unqualified start")
    radio.rssi = 80
    step(3)
    equal(radio.writes, 0, "link recovery must start a fresh detection window")
    step(15)
    equal(radio.writes, 1)
end

for _, smart in ipairs({ false, true }) do
    local owner, radio, step = fixture()
    local settings = config.resolve(owner.document.flight)
    settings.requireReceiver, settings.smartDetection = false, smart
    assert(
        config.key(settings) ~= config.key(owner.document.flight),
        "receiver policy is part of configuration identity"
    )
    owner:setDocument({ revision = 2, flight = settings })
    radio.rssi, radio.motor = 0, 1024
    step(15)
    equal(radio.writes, 0, "receiver opt-out still requires arming")
    radio.arms[1], radio.motor = true, -512
    step(15)
    equal(radio.writes, 0, "receiver opt-out still requires motor output strictly above the threshold")
    radio.motor = 0
    step(3)
    equal(radio.writes, 0, "receiver opt-out still requires the full start detection window")
    step(15)
    equal(owner.session.link.live, false, "test must qualify without a live telemetry link")
    equal(owner.view.active, true)
    equal(owner.view.reason, "standard", "missing Smart sensors do not block standard offline detection")
    equal(radio.writes, 1)
    step(15)
    equal(radio.writes, 1, "offline qualification counts exactly once")
    settings = config.resolve(settings)
    settings.requireReceiver = true
    owner:setDocument({ revision = 3, flight = settings })
    step(15)
    equal(owner.view.active, true, "changing receiver policy does not end an active flight")
    radio.arms[1] = false
    step(2)
    equal(owner.view.active, true, "offline flights retain the end detection window")
    step(15)
    equal(owner.view.active, false)
    equal(radio.commands[#radio.commands], false, "offline completion releases the flight status output")
    radio.arms[1] = true
    step(20)
    equal(radio.writes, 1, "re-enabling the receiver requirement blocks the next offline flight")
end

do
    local owner, radio, step = fixture()
    radio.arms[1] = true
    step(15)
    radio.arms[1] = false
    step(15)
    equal(owner.view.phase, "ending", "the disarm window alone cannot end a receiver-required flight")
    equal(radio.sticky, true, "flight status stays on while waiting for receiver disconnection")
    equal(#owner:boundaries(0), 1, "waiting for receiver disconnection must not publish an end")
    radio.arms[1] = true
    step(3)
    equal(owner.view.phase, "active", "rearming after the disarm window keeps the same flight open")
    equal(owner.session.disarmedAt, nil)
    equal(radio.writes, 1, "rearming while connected must not count a second flight")
    radio.rssi, radio.arms[1] = 0, false
    step(2)
    equal(owner.view.active, true, "receiver loss cannot bypass the restarted disarm window")
    radio.rssi = 80
    step(15)
    equal(owner.view.phase, "ending", "a recovered receiver must still block completion")
    local disarmedAt = owner.session.disarmedAt
    radio.rssi = 0
    step(3)
    equal(owner.view.active, false, "disconnection completes an already-qualified disarm window")
    equal(radio.sticky, false)
    local events = owner:boundaries(0)
    equal(#events, 2)
    equal(events[2].at, disarmedAt, "the end timestamp remains the beginning of disarming")
    step(15)
    equal(#owner:boundaries(0), 2, "completion is published exactly once")
end

do
    local owner, radio, step = fixture()
    local settings = config.resolve(owner.document.flight)
    settings.requireReceiver = false
    owner:setDocument({ revision = 2, flight = settings })
    step(3)
    radio.arms[1] = true
    step(15)
    radio.arms[1] = false
    step(2)
    equal(owner.view.active, true, "receiver opt-out still requires the full disarm window")
    step(15)
    equal(owner.session.link.live, true)
    equal(owner.view.active, false, "receiver opt-out completes even while the receiver remains connected")
    equal(radio.sticky, false)
end

do
    local owner, radio, step, first, second = fixture()
    radio.arms[3] = true
    owner:setDocument({ revision = 2, flight = owner.document.flight, sessionReset = "L03" })
    local function pump(count)
        for _ = 1, count do
            step()
        end
    end
    local epoch = owner.epoch
    pump(10)
    equal(owner.epoch, epoch, "booting with reset held is not an activation")
    radio.arms[1] = true
    pump(15)
    equal(radio.writes, 1)
    equal(owner.view.active, true)
    owner.session.altitudeReference, owner.session.referenceCandidate, owner.session.referencePending = 100, 99, 101
    first.dashboardLifecycle, second.dashboardLifecycle = {}, {}
    first.navigationHomes, second.navigationHomes = { saved = true }, { saved = true }
    radio.arms[3] = false
    pump(3)
    radio.arms[3], radio.full = true, true
    pump(3)
    equal(owner.epoch, epoch + 1)
    equal(owner.view.active, false)
    equal(owner.view.startedAt, nil)
    equal(owner.session.altitudeReference, nil)
    equal(owner.session.referenceCandidate, nil)
    equal(owner.session.referencePending, nil)
    equal(#owner.events, 0, "reset does not manufacture a completed flight")
    equal(radio.writes, 1, "reset must not write the durable total")
    assert(first.sessionResetPending and second.sessionResetPending, "all matching dashboards queue an in-place reset")
    equal(first.reloadState, nil, "session reset must not request a page rebuild")
    equal(second.reloadState, nil)
    assert(
        first.navigationHomes.saved and second.navigationHomes.saved,
        "home clearing is staged by each host without replacing its shared table"
    )
    assert(owner.output and not owner.output.desired, "a full output queue must retain the release request")
    radio.full = false
    owner.members[first].pending, owner.members[second].pending = false, false
    pump(20)
    equal(owner.epoch, epoch + 1, "holding reset cannot repeatedly clear data")
    equal(radio.sticky, false, "the dedicated flight output is released with retry")
    equal(radio.writes, 1, "an already armed flight cannot qualify twice")
    radio.arms[1] = false
    pump(4)
    radio.arms[1] = true
    pump(15)
    equal(radio.writes, 2, "a new arm after a fresh disarm can qualify normally")
    radio.arms[3] = false
    pump(3)
    radio.arms[3] = nil
    pump(3)
    assert(owner.view.resetError, "unavailable reset input must be reported")
    radio.arms[3] = true
    pump(3)
    equal(owner.epoch, epoch + 1, "recovery while held is not a reset edge")
    equal(owner.view.resetError, nil)
    assert(not pcall(owner.validateOutput, owner, "L03", "L01", "!L03"))
end

do
    local owner, radio, step = fixture()
    radio.arms[1] = true
    step(2)
    equal(owner.session.phase, "starting")
    owner:resetSession(radio.now)
    step(20)
    equal(radio.writes, 0, "reset cancels an unqualified start without counting it later")
end

local owner, radio, step = fixture()
radio.arms[1] = true
step(15)
equal(owner.view.active, true)
equal(radio.writes, 1, "two callers/widgets have one count effect")
equal(radio.sounds, 0)
equal(radio.commands[1], true)
local start = owner:boundaries(0)
equal(#start, 1)
equal(start[1].kind, "start")
equal(start[1].armKey, "L01")
assert(start[1].at < start[1].observedAt)
assert(not pcall(function()
    start[1].at = 0
end))
owner:setDocument({ revision = 2, flight = owner.document.flight, armed = "L02" })
step(5)
equal(owner.view.active, true, "changing the Armed condition does not end the pinned flight")
equal(radio.writes, 1)
radio.rssi = 0
step(10)
equal(owner.view.active, true, "telemetry loss cannot end a flight")
radio.arms[1] = false
step(15)
equal(owner.view.active, false)
equal(radio.commands[#radio.commands], false, "pinned old-arm completion clears the old output")
equal(radio.sounds, 0)
equal(#radio.lines, 0, "completed flights must not write CSV rows")
equal(radio.fileAccesses, 0, "flight detection must not access CSV files")
equal(radio.dateReads, 1, "only flight completion snapshots the wall clock for the debrief")
local boundaries = owner:boundaries(0)
equal(#boundaries, 2)
equal(boundaries[2].kind, "end")
equal(boundaries[2].armKey, "L01", "completion retains the pinned arm despite changed settings")
assert(boundaries[2].at < boundaries[2].observedAt)

owner, radio, step = fixture()
radio.arms[1] = true
step(3)
radio.now = radio.now + 101
pump(owner, radio.now)
step(2)
equal(radio.writes, 0)
step(15)
equal(radio.writes, 1)
radio.arms[1] = false
step(2)
radio.now = radio.now + 200
pump(owner, radio.now)
equal(owner.view.active, true, "unobserved disarm grace cannot complete")
radio.rssi = 0
step(15)
equal(owner.view.active, false)

owner, radio, step = fixture()
radio.arms[1] = true
step(15)
radio.filename = "model2.yml"
step()
equal(owner.view.modelFilename, "model2.yml")
equal(owner.view.active, false)
equal(#owner:boundaries(0), 0)
equal(radio.writes, 1, "old-model work cannot increment in a new model")

owner, radio, step = fixture()
radio.arms[1] = true
step(3)
radio.failTelemetry = true
step(15)
equal(radio.writes, 0, "a retired reader must not qualify from its last fresh observation")
assert(owner.view.detectionError)

owner, radio, step = fixture()
radio.arms[1] = true
step(15)
radio.arms[1] = false
step(2)
radio.failControl = true
step(15)
equal(owner.view.active, true, "failed control polling is unknown, not reliable disarm")
equal(owner.session.disarmedAt, nil)

owner, radio, step = fixture()
radio.arms[1], radio.failCount = true, true
step(15)
equal(radio.writes, 1)
assert(owner.view.countError)
step(15)
equal(radio.writes, 1, "an uncertain write must never be retried blindly")
radio.failCount = false
owner:setDocument({ revision = 2, flight = owner.document.flight })
step(15)
equal(radio.writes, 1, "acknowledging a count error must still require disarm")
radio.arms[1], radio.rssi = false, 0
step(10)
radio.arms[1], radio.rssi = true, 80
step(15)
equal(radio.writes, 2, "a new arm cycle can recover after explicit model Save")
equal(owner.view.countError, nil)

owner, radio, step = fixture()
step(3)
assert(owner.session.groundAt)
radio.now = radio.now + 200
pump(owner, radio.now)
equal(#radio.commands, 0, "an observation gap must restart idle-output disarm confirmation")
step(15)
equal(#radio.commands, 1, "continuous reliable disarm can initialize the idle output")
equal(radio.commands[1], false)

owner, radio, step = fixture()
for _ = 1, 33 do
    radio.arms[1], radio.rssi = true, 80
    step(20)
    radio.arms[1], radio.rssi = false, 0
    step(20)
end
local records, oldest, gap = owner:boundaries(0, owner.epoch)
equal(#records, 64)
equal(oldest, 3)
equal(gap, true, "consumers must be told when journal records were evicted")
local _, _, currentGap = owner:boundaries(oldest - 1, owner.epoch)
equal(currentGap, false)
assert(not pcall(function()
    owner.view.active = false
end))
assert(not pcall(function()
    owner:validateOutput("L20", "!L20")
end), "an inverted Armed logical switch is still the same forbidden output")

equal(
    config.key(config.resolve({ motorSource = "CH03", minFlightDuration = 1.0 })),
    config.key(config.resolve({ motorSource = "ch3", minFlightDuration = 1 })),
    "equivalent channel spelling and numeric representations must reach consensus"
)

-- A real Smart input service feeds the same shared count/output
-- path and preserves the documented candidate/observation timestamp contract.
owner, radio, step = fixture()
radio.sensors = { [12] = { type = 0, id = 9, instance = 0, unit = 9, prec = 2, name = "High" } }
radio.samples = { [113] = { value = 0 } }
local settings = config.resolve({
    smartDetection = true,
    minFlightDuration = 30,
    disarmDuration = 1,
    announcements = true,
    flightSwitch = "L20",
})
owner:setDocument({ revision = 2, flight = settings })
step(45)
equal(owner.session.smart.altitude.value, 0, "received zero is a trustworthy altitude, not missing data")
radio.arms[1] = true
step(4)
equal(owner.session.altitudeReference, 0)
local candidateAt = owner.session.startedAt
radio.samples[113].value = 4
step(20)
equal(radio.writes, 1)
equal(radio.sounds, 0)
equal(radio.commands[#radio.commands], true)
equal(owner.view.reason, "smart-altitude")
local events = owner:boundaries(0)
equal(#events, 1)
equal(events[1].reason, "smart-altitude")
equal(events[1].at, candidateAt)
equal(events[1].observedAt, owner.view.qualifiedAt)
assert(events[1].observedAt - events[1].at < 3000)
step(180)
equal(radio.writes, 1, "the later standard deadline cannot produce a second transition")
radio.arms[1], radio.rssi = false, 0
step(15)
events = owner:boundaries(0)
equal(#events, 2)
equal(events[2].reason, "smart-altitude")
equal(radio.sounds, 0)
equal(#radio.lines, 0)
equal(radio.fileAccesses, 0)
equal(radio.dateReads, 1)
equal(radio.commands[#radio.commands], false)

owner, radio, step = fixture()
owner:setDocument({ revision = 2, flight = settings })
step(45)
radio.arms[1] = true
step(160)
equal(radio.writes, 1, "absent Smart sensors never block the standard OR path")
equal(owner.view.reason, "standard")

local function timedStream(path, period, freshTicks, stopped, firstAt)
    local broker, state, advance = fixture(5)
    state.sensors, state.samples = {}, {}
    local function sensor(index, id, instance, unit, value, stop)
        state.sensors[index] = { type = 0, id = id, instance = instance, unit = unit, prec = 2 }
        state.samples[101 + index] = {
            value = value,
            period = period,
            freshTicks = freshTicks,
            stoppedAt = stop,
            firstAt = firstAt,
        }
    end
    if path == "altitude" then
        sensor(12, 9, 0, 9, function(at)
            return at >= 600 and 4 or 0
        end, stopped and 700)
    else
        sensor(37, 2, 0, 40, { lat = 1, lon = 2 }, stopped == "gps" and 700)
        sensor(49, 2, 2, 8, function(at)
            return at >= 600 and 11 or 0
        end, stopped == "speed" and 700)
        sensor(59, 2, 5, 0, 8, stopped == "satellites" and 700)
    end
    broker:setDocument({ revision = 2, flight = settings })
    advance(100)
    state.arms[1] = true
    return broker, state, advance
end

for _, path in ipairs({ "altitude", "speed" }) do
    for _, period in ipairs({ 50, 100 }) do
        for _, freshTicks in ipairs({ 16, 32 }) do
            local broker, state, advance = timedStream(path, period, freshTicks)
            for _ = 1, 100 do
                advance()
                if state.writes > 0 then
                    break
                end
            end
            equal(state.writes, 1, path .. " must qualify with a healthy " .. period * 10 .. "ms stream")
            equal(broker.view.reason, "smart-" .. path)
            assert(broker.view.qualifiedAt >= 800 and broker.view.qualifiedAt <= 1000)
            if path == "altitude" then
                equal(broker.session.altitudeReference, 0, "a recent witnessed disarmed sample is a valid reference")
            end
            advance(100)
            equal(state.writes, 1)
            equal(state.sounds, 0)
            state.arms[1], state.rssi = false, 0
            advance(50)
            equal(#broker:boundaries(0), 2)
            equal(state.sounds, 0)
            equal(#state.lines, 0)
            equal(state.fileAccesses, 0)
            equal(state.commands[#state.commands], false)
        end
    end
end

for _, stopped in ipairs({ "altitude", "speed", "gps", "satellites" }) do
    local path = stopped == "altitude" and "altitude" or "speed"
    local broker, state, advance = timedStream(path, 100, 32, stopped)
    advance(62)
    equal(state.now, 810)
    equal(state.writes, 0, "a current cached " .. stopped .. " value cannot finish the two-second hold")
    advance(38)
    equal(state.now, 1000)
    equal(state.writes, 0)
    equal(broker.session.smart[path].fresh, false, "stopped data must expire before the firmware's old flag")
    advance(550)
    equal(state.writes, 1, "stopped Smart inputs cannot block independent standard qualification")
    equal(broker.view.reason, "standard")
end

do
    local broker, state, advance = timedStream("altitude", 100, 16)
    state.samples[113].value = function(at)
        return at >= 500 and 4 or 0
    end
    advance(8)
    equal(broker.session.altitudeReference, 0, "prefer the witnessed pre-arm sample over a later new reading")
    assert(broker.session.smart.altitude.sampleFresh == false, "arming need not align with the firmware fresh window")
end

do
    local broker, state, advance = timedStream("altitude", 50, 32)
    state.samples[113].unavailableAt = 715
    advance(60)
    equal(state.now, 800)
    equal(state.writes, 0)
    advance(40)
    equal(state.writes, 1)
    assert(broker.view.qualifiedAt >= 925, "an invalid poll between detector ticks must restart the hold")
end

do
    local broker, state, advance = timedStream("altitude", 100, 32, "altitude")
    advance(100)
    state.samples[113].stoppedAt = nil
    advance(39)
    equal(state.writes, 0, "recovery must start a new full two-second hold")
    advance(4)
    equal(state.writes, 1)
    equal(broker.view.reason, "smart-altitude")
end

do
    local broker, state, advance = timedStream("altitude", 100, 32, nil, 600)
    advance(100)
    equal(state.writes, 0)
    equal(broker.session.altitudeReference, nil, "first receipt after arming cannot retroactively create a reference")
end
assert(string.find(owner.view.smartStatus, "absent/unsupported", 1, true))

owner, radio, step = fixture()
radio.sensors = {
    [42] = { type = 0, id = 2, instance = 0, unit = 40, prec = 0 },
    [49] = { type = 0, id = 2, instance = 2, unit = 8, prec = 1 },
    [59] = { type = 0, id = 2, instance = 5, unit = 0, prec = 0 },
}
radio.samples = {
    [143] = { value = { lat = 37, lon = -122, delay = 0 } },
    [150] = { value = 11 },
    [160] = { value = 8 },
}
owner:setDocument({ revision = 2, flight = settings })
step(45)
radio.arms[1] = true
step(20)
equal(radio.writes, 1)
equal(owner.view.reason, "smart-speed", "GPS without barometric altitude can qualify independently")
equal(#owner:boundaries(0), 1)
equal(radio.sounds, 0)
equal(radio.commands[#radio.commands], true)

owner, radio, step = fixture()
owner:setDocument({ revision = 2, flight = settings })
radio.failSmart = true
step(45)
radio.arms[1] = true
step(160)
equal(radio.writes, 1, "failed Smart polling cannot retire the standard detector")
equal(owner.view.reason, "standard")
assert(owner.view.detectionError and string.find(owner.view.smartStatus, "reader failed", 1, true))

owner, radio, step = fixture()
radio.sensors = { [12] = { type = 0, id = 9, instance = 0, unit = 9, prec = 2 } }
radio.samples = { [113] = { value = 0 } }
owner:setDocument({ revision = 2, flight = settings })
step(45)
radio.arms[1] = true
step(4)
radio.samples[113].value = 4
step(6)
radio.now = radio.now + 101
pump(owner, radio.now)
equal(owner.session.altitudeSince, nil, "scheduling gaps reset the Smart hold")
equal(owner.session.altitudeReference, nil, "unobserved arm cycles cannot inherit an old reference")
step(20)
equal(radio.writes, 0)
step(150)
equal(radio.writes, 1)
equal(owner.view.reason, "standard")

-- Detection runs in each widget's setup; the broker schedules no polling or decision tasks.
owner, radio, step = fixture()
owner:setDocument({ revision = 2, flight = settings })
step(45)
for _, task in ipairs(owner:tasks()) do
    assert(task.name ~= "flight.decide" and task.name ~= "flight.control", "detection polls inline")
end

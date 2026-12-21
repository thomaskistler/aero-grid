-- SPDX-License-Identifier: GPL-2.0-only

local module = {}

local function validArmName(switch)
    local logical = type(switch) == "string" and tonumber(string.match(switch, "^!?L(%d%d)$"))
    return type(switch) == "string"
        and (string.match(switch, "^S[A-Z][%^v%-]$") ~= nil or logical ~= nil and logical >= 1 and logical <= 64)
end

--- Released layouts set the arm switch on panels, preferring the Flight counter's;
--- model settings adopt it once. Services are built before panels, so the raw
--- source is searched before it is parsed.
local function legacyArmSwitch(source)
    if not string.find(source, "armSwitch:", 1, true) then
        return nil
    end
    local starts, kinds = {}, {}
    for at, kind in string.gmatch(source, "()\n[ %-]*type:[ ]*[\"']?([%w%-]+)") do
        starts[#starts + 1], kinds[#kinds + 1] = at, kind
    end
    local armed, index = nil, 0
    for at, switch in string.gmatch(source, "()\n[ ]*armSwitch:[ ]*[\"']?([^\"'%s]+)") do
        while starts[index + 1] and starts[index + 1] < at do
            index = index + 1
        end
        if validArmName(switch) then
            if kinds[index] == "flight-counter" then
                return switch
            end
            armed = armed or switch
        end
    end
    return armed
end

--- Bind host operations once; callbacks retain their original work limits.
---@param dependencies table
---@return table
function module.new(dependencies)
    local addError = dependencies.addError
    local addNotice = dependencies.addNotice
    local showErrors = dependencies.showErrors
    local loadModule = dependencies.loadModule
    local isFullScreen = dependencies.isFullScreen
    local readThemeDefinition = dependencies.readThemeDefinition
    local sharedTelemetry = dependencies.sharedTelemetry or {}

    local function applyTheme(context, resolved, opacity)
        context.theme, context.panelOpacity = resolved, opacity
        resolved.panelOpacity = opacity
        for _, warning in ipairs(resolved.warnings) do
            addError(context, "theme: " .. warning)
        end
        for _, notice in ipairs(resolved.notices) do
            addNotice(context, notice.severity, "theme: " .. notice.text)
        end
        context.canvas:set({
            color = resolved.color.canvas,
            opacity = context.radioBackground and 0 or 255,
        })
    end

    --- Advance to the next layout candidate after a read or parse failure.
    ---@param context AeroGridContext
    ---@param reason string
    ---@return boolean recovered
    local function recoverLayout(context, reason)
        local candidates = context.loadCandidates
        if type(candidates) ~= "table" then
            return false
        end

        local index = context.loadCandidateIndex or 0
        local nextIndex = index + 1
        local candidate = candidates[nextIndex]
        if not candidate then
            return false
        end

        context.recoveryCandidate = {
            candidate = candidate,
            index = nextIndex,
            reason = context.recoveryReason or reason,
        }
        context.recoveryReason = context.recoveryCandidate.reason
        context.reloadState = "clear"
        return true
    end

    --- The rectangle one placement occupies inside the host zone.
    --- Both building and reflow go through this, so the two cannot drift apart.
    ---@param context AeroGridContext
    ---@param placement table
    ---@return AeroGridRect? rect
    ---@return string? error
    local function panelRect(context, placement, dimensions)
        dimensions = dimensions or context.document.grid
        return context.grid.rect(context.zone, placement, dimensions.columns, dimensions.rows, 4)
    end

    --- The part of one placement's own rectangle the menu button covers.
    ---
    --- Expressed in the panel's coordinates, because a panel is handed a
    --- container-local rectangle and can neither see nor reach the zone. On a
    --- 480 x 272 display only a placement at column zero, row zero can overlap,
    --- but that is a property of the arithmetic rather than a rule, so the
    --- intersection is computed rather than assumed.
    ---@param context AeroGridContext
    ---@param placement table
    ---@param rect? AeroGridRect The placement's rectangle, when already known.
    ---@return table? reserved
    local function reservedFor(context, placement, rect)
        local reserved = context.reserved
        if not reserved then
            return nil
        end

        rect = rect or panelRect(context, placement)
        if not rect then
            return nil
        end

        local width = reserved.w - rect.x
        local height = reserved.h - rect.y
        if width <= 0 or height <= 0 then
            return nil
        end

        width = width < rect.w and width or rect.w
        height = height < rect.h and height or rect.h
        -- A one-row panel keeps the button beside its content, unless the button
        -- only clips its top edge and stepping below it leaves more room.
        local side = placement.rowSpan == 1 and (rect.w - width - 4) * rect.h >= rect.w * (rect.h - height)
        -- Nothing fits beside the button or below it: the panel is hidden
        -- while the button is drawn.
        return { w = width, h = height, side = side, covered = not side and height >= rect.h or nil }
    end

    --- Assemble the shared objects handed to one panel.
    --- Typography depends on the panel's span, so services are built per
    --- placement rather than shared across the dashboard. The data services
    --- themselves are dashboard-wide singletons and are passed through by
    --- reference, so two panels naming the same source share one poll.
    ---@param context AeroGridContext
    ---@param placement table
    ---@return table services
    ---@return table at Placement and grid the frame reservation follows.
    local function buildServices(context, placement, preview, dimensions)
        local builder = context.themeBuilder
        local theme = context.theme
        local registry = context.serviceRuntime
        local byId = registry and registry.byId or {}
        local publisher = registry and registry.telemetryPublisher or nil

        -- Where the radio paints over us, the theme builder this panel sees
        -- resolves its panel frame around that corner. Binding it here rather than
        -- adding an argument to every panel means a panel written by
        -- someone else is laid out correctly too, without knowing any of this
        -- exists. The reservation is read on each call, not captured, so a zone
        -- that moves is picked up by the update that follows it.
        -- Always bound: a panel built in fullscreen, where nothing is reserved, is
        -- still shown in App mode later. Saving an edit updates `placement` in place.
        -- An editor preview moves the panel, so it updates `at` to the previewed geometry.
        local at = { placement = placement, grid = dimensions }
        builder = setmetatable({
            frame = function(resolved, rect, fonts, reserved, badgeText)
                local where = at.placement
                local reservation = reservedFor(context, where, panelRect(context, where, at.grid))
                return context.themeBuilder.frame(resolved, rect, fonts, reservation, badgeText)
            end,
        }, { __index = context.themeBuilder })

        return {
            theme = theme,
            -- Retained layout-level session block.
            session = context.session or {},
            primitives = context.primitives,
            themeBuilder = builder,
            fonts = builder.typography(placement.colSpan, placement.rowSpan),
            span = { colSpan = placement.colSpan, rowSpan = placement.rowSpan },
            state = function(name, accentName)
                return builder.state(theme, name, accentName)
            end,
            clock = getTime,
            -- Whether the layout editor is open over the dashboard.
            editing = function()
                return context.editorUi ~= nil
            end,
            -- The host's own state, for the diagnostics view and nothing else.
            --
            -- The live context, not a copy. A diagnostics view reporting on a
            -- snapshot assembled for it would be reporting on a world built
            -- separately from the one the dashboard is using, and would be
            -- confidently wrong at exactly the moment it is being trusted. Handing it
            -- over costs one table field per panel and nothing else; a panel
            -- that abuses it is isolated like any other.
            host = context,
            -- Shared data services. Any of these may be absent when its module failed
            -- to load, so a panel must tolerate nil rather than assume.
            telemetry = byId.telemetry,
            telemetryPublisher = publisher,
            -- Only the first panel of a type in layout order publishes, and
            -- only on the first widget to claim that type. There is no backup.
            ownsTelemetry = function()
                if preview or not publisher then
                    return false
                end
                for _, entry in ipairs(context.panels) do
                    if entry.placement.type == placement.type then
                        return entry.placement.id == placement.id and publisher:owns(placement.type, context)
                    end
                end
                return false
            end,
            model = byId.model,
            control = byId.control,
            armed = byId.armed,
            navigation = byId.navigation,
            history = byId.history,
            chartColumns = context.chartColumns,
            chartColumnsRenderer = context.chartColumnsRenderer,
            flight = byId.flight,
        },
            at
    end

    --- Register a saved panel's thresholds with telemetry; no module clears them.
    ---@param context AeroGridContext
    ---@param id any
    ---@param panel? table
    ---@param settings? table
    local function registerThresholds(context, id, panel, settings)
        local runtime = context.serviceRuntime
        local telemetry = runtime and runtime.byId.telemetry
        if telemetry then
            local ok, message = telemetry:registerPanel(id, panel, settings)
            if not ok then
                addError(context, tostring(id) .. ": thresholds: " .. tostring(message))
            end
        end
    end

    --- Load, validate, and instantiate every panel in the selected layout.
    --- Instantiate one validated placement.
    ---@param context AeroGridContext
    ---@param placement table
    local function buildPanel(context, placement, container, preview, dimensions)
        local host = context.panelHost

        --- Record a placement that will not be built, and why.
        ---
        --- A panel that never constructs leaves nothing behind but an error in
        --- a banner that may have scrolled, and it is absent from `panels`
        --- because there is no instance to put there. So the reason is kept where
        --- it is known. Without this the diagnostics view could report every panel
        --- that works and no panel that does not, which is the wrong half.
        local function reject(reason)
            if not preview then
                registerThresholds(context, placement.id)
                addError(context, placement.id .. ": " .. tostring(reason))
                context.rejected[#context.rejected + 1] = {
                    placement = placement,
                    reason = tostring(reason),
                }
            end
            return nil, tostring(reason)
        end

        local panel, panelError = loadModule(
            context.path,
            "panels/" .. placement.type .. ".lua",
            context.scheduler.budget,
            context.armedConfig
        )
        local contractValid, contractError

        if panel then
            contractValid, contractError = host.validateModule(panel, placement.type)
        end

        if not panel then
            return reject(panelError)
        end
        if not contractValid then
            return reject(contractError)
        end
        if not host.supportsSpan(panel, placement.colSpan, placement.rowSpan) then
            return reject("panel does not support span " .. host.spanName(placement.colSpan, placement.rowSpan))
        end

        local rect, rectError = panelRect(context, placement, dimensions)
        if not rect then
            return reject(rectError)
        end

        local settings, warnings =
            host.resolveSettings(panel, placement.config, { colSpan = placement.colSpan, rowSpan = placement.rowSpan })
        if preview and #warnings > 0 then
            return reject(table.concat(warnings, "; "))
        end
        for _, warning in ipairs(warnings) do
            addError(context, placement.id .. ": " .. warning)
        end

        -- Each panel draws inside its own container, so it cannot reach the
        -- dashboard root or paint over a neighbour. The container is deliberately
        -- unpainted; the panel's own panel fills it.
        local geometry = {
            x = rect.x,
            y = rect.y,
            w = rect.w,
            h = rect.h,
        }
        if container then
            container:set(geometry)
            lvgl.show(container)
        else
            container = lvgl.box(context.panelLayer or context.page, geometry)
            -- Preview pools reuse containers, so their origin follows the object.
            if isFullScreen() then
                context.fullscreenContainers = context.fullscreenContainers or setmetatable({}, { __mode = "k" })
                context.fullscreenContainers[container] = true
            end
        end

        local services, frameAt = buildServices(context, placement, preview == true, dimensions)
        services.preview = preview == true
        local ok, instance =
            pcall(panel.create, container, { x = 0, y = 0, w = rect.w, h = rect.h }, settings, services)

        if not preview then
            registerThresholds(context, placement.id, ok and panel or nil, settings)
        end

        if ok then
            local interval = host.refreshInterval(panel)
            local reserved = reservedFor(context, placement, rect)
            if reserved and reserved.covered then
                lvgl.hide(container)
            end
            context.panels[#context.panels + 1] = {
                placement = placement,
                module = panel,
                instance = instance,
                settings = settings,
                container = container,
                -- What the panel was last laid out for; reflow skips an unchanged frame.
                rect = rect,
                reserved = reserved,
                frameAt = frameAt,
                -- Boxes built in fullscreen stay touchable in App mode.
                builtFullscreen = isFullScreen() or nil,
                interval = interval,
                -- Stagger panels that share an interval so they do not all fall
                -- due on the same frame.
                nextRefresh = getTime() + host.phaseOffset(interval, #context.panels + 1),
            }
            return context.panels[#context.panels]
        else
            -- Discard whatever the failed panel managed to build.
            container:clear()
            lvgl.hide(container)
            local _, message = reject(instance)
            return nil, message, container
        end
    end

    --- Lines tokenized per widget callback.
    local TOKENIZE_LINES = 24
    local HEADER_TOKENS = 320

    local function completeLoad(context, failed)
        context.pending, context.pendingIndex = nil, nil
        context.debriefDeriving = nil
        context.stage = nil
        if context.flightFactory then
            context.flightFactory.startupThemes = nil
        end
        for _, entry in ipairs(context.panels) do
            if not failed and not entry.failed and type(rawget(entry.module, "refresh")) == "function" then
                -- A modal or a panel that cannot refresh must not stall hidden UI indefinitely.
                context.firstRefreshUntil = getTime() + 100
                break
            end
        end
        if not failed and context.recoveryReason then
            addNotice(context, "warning", "layout recovered after: " .. context.recoveryReason)
            context.recoveryReason = nil
        end
        showErrors(context)
        local retained = context.retainedPage
        if retained then
            lvgl.show(context.page)
            lvgl.hide(retained.root or retained.page)
            retained.published = true
            context.stage = "retained-release"
            return true
        end
        return false
    end

    --- Advance the staged loader by exactly one step.
    --- EdgeTX allows roughly 20000 VM instructions per widget callback, and a
    --- whole dashboard costs far more than that, so loading is spread over
    --- consecutive calls. Every stage is bounded by a fixed amount of work rather
    --- than by the size of the layout: the file is tokenized a fixed number of
    --- lines at a time, and each panel is parsed, validated, and built in its
    --- own step. Hidden layouts register flight declarations before construction,
    --- so their UI can yield without holding up flight initialization.
    ---@param context AeroGridContext
    ---@param hidden? boolean
    ---@return boolean busy True while more work remains.
    local function advanceLoad(context, hidden)
        if context.stage == "retained-release" then
            local retained = context.retainedPage
            local entry = retained.panels[retained.index]
            if entry then
                local ok, message = context.panelHost.dispatch(entry, "destroy")
                if not ok and message then
                    addError(context, entry.placement.id .. ": destroy: " .. tostring(message))
                end
                retained.index = retained.index + 1
                return true
            end
            (retained.root or retained.page):clear()
            context.retainedPage = nil
            return completeLoad(context)
        end
        local stage = context.stage

        --- Abandon the load, reporting why.
        local function fail(message)
            if
                stage ~= "services"
                and stage ~= "theme-read"
                and stage ~= "theme-validate"
                and stage ~= "glass"
                and recoverLayout(context, tostring(message))
            then
                return true
            end
            addError(context, context.recoveryReason or message)
            local member = context.flightFactory and context.flightFactory.members[context]
            if member then
                member.pending, member.error =
                    false, "Flight configuration unavailable: repair layout " .. context.layoutName
                context.flightFactory.revision = (context.flightFactory.revision or 0) + 1
            end
            context.stage = nil
            context.pending, context.pendingIndex, context.pendingPlacement = nil, nil, nil
            context.tokens = nil
            context.source = nil
            context.loadCandidates = nil
            context.loadCandidateIndex = nil
            context.themeNames, context.themeDefinitions = nil, nil
            context.themeCache = nil
            return completeLoad(context, true)
        end

        if stage == "theme-read" then
            local names = context.themeNames
            local index = context.themeReadIndex
            local name = names[index]
            local cache = context.themeCache
            local definition = cache and cache[name]
            local readError
            if not definition then
                definition, readError = readThemeDefinition(context.path, name, context.yaml)
                if definition and cache then
                    cache[name] = definition
                end
            end
            if not definition and readError ~= "theme file is missing: " .. name .. ".yml" then
                return fail("themes: " .. tostring(readError))
            end
            if definition then
                context.themeDefinitions[#context.themeDefinitions + 1] = definition
            end
            context.themeReadIndex = index + 1
            if index == #names then
                context.themeCache = nil
                context.stage = "theme-validate"
            end
            return true
        end

        if stage == "theme-validate" then
            local configured, configureError = context.themeBuilder.setCatalog({
                version = 1,
                themes = context.themeDefinitions,
            })
            context.themeNames, context.themeDefinitions, context.themeReadIndex = nil, nil, nil
            if not configured then
                return fail("themes: " .. tostring(configureError))
            end
            context.stage = "read"
            return true
        end

        if stage == "read" then
            -- The runtime may have failed to load; refuse rather than index nil.
            if not context.layoutStore then
                return fail("AeroGrid runtime module failed to load")
            end

            local modelInfo = model.getInfo()
            local content, readError, filename, origin, candidates
            local recoveryIndex
            if context.recoveryCandidate then
                local recovery = context.recoveryCandidate
                context.recoveryCandidate = nil
                context.recoveryReason = recovery.reason
                local candidate = recovery.candidate
                content, readError = context.layoutStore.readCandidate(candidate.filename)
                filename, origin = candidate.filename, candidate.origin
                candidates = context.layoutStore.candidates(context.path, context.layoutName)
                recoveryIndex = recovery.index
            elseif type(context.layoutStore.readCandidates) == "function" then
                content, readError, filename, origin, candidates =
                    context.layoutStore.readCandidates(context.path, context.layoutName)
            else
                content, readError, filename, origin = context.layoutStore.read(context.path, context.layoutName)
            end

            if content or context.layoutPath == nil then
                context.layoutPath = filename
                context.layoutOrigin = origin
            end
            local modelFilename = modelInfo and modelInfo.filename or nil
            if context.modelFilename ~= modelFilename then
                context.navigationHomes = nil
            end
            context.modelFilename = modelFilename
            context.loadCandidates = candidates
            context.loadCandidateIndex = recoveryIndex
            if candidates and not recoveryIndex then
                for index, candidate in ipairs(candidates) do
                    if candidate.filename == filename then
                        context.loadCandidateIndex = index
                        break
                    end
                end
                if not context.loadCandidateIndex and origin == "none" then
                    context.loadCandidateIndex = #candidates
                end
            end
            if not content then
                return fail(readError)
            end

            context.source = content
            context.tokens = {}
            context.headerScan = nil
            context.readPosition = 1
            context.readLine = 1
            context.stage = "tokenize"
            return true
        end

        if stage == "tokenize" then
            local position, line, tokenError = context.yaml.tokenizeChunk(
                context.source,
                context.readPosition,
                context.readLine,
                TOKENIZE_LINES,
                context.tokens
            )

            if tokenError then
                return fail(tokenError)
            end

            context.readLine = line
            if position then
                context.readPosition = position
                return true
            end

            context.legacyFlight.armed = legacyArmSwitch(context.source)
            context.source = nil
            context.stage = "header"
            return true
        end

        if stage == "header" then
            local tokens = context.tokens
            if not tokens then
                return fail("layout tokens are missing")
            end
            -- Split the panel sequence out so the document itself stays small,
            -- a bounded number of tokens per step since a dense layout has thousands.
            local scan = context.headerScan
            if not scan then
                scan = { header = {}, index = 1 }
                context.headerScan = scan
            end
            local header, index = scan.header, scan.index
            local stop = math.min(#tokens, index + HEADER_TOKENS - 1)

            while index <= stop do
                local token = tokens[index]
                if scan.inPanels and token.indent > 0 then
                    -- Skip the sequence body; it is parsed one entry at a time later.
                    scan.panelsIndent = scan.panelsIndent or token.indent
                elseif token.indent == 0 and string.match(token.content, "^panels:") then
                    scan.panelsIndex = index + 1
                    scan.inPanels = true
                else
                    scan.inPanels = nil
                    header[#header + 1] = token
                end
                index = index + 1
            end
            scan.index = index
            if index <= #tokens then
                return true
            end
            context.headerScan = nil
            local panelsIndex, panelsIndent = scan.panelsIndex, scan.panelsIndent

            if not panelsIndex then
                return fail("panels must be a sequence")
            end

            local document, buildError = context.yaml.build(header)
            if not document then
                return fail(buildError)
            end

            local validated, headerErrors, sourceVersion = context.layoutValidator.validateHeader(document)
            local screenError = validated and context.grid.sizeError(validated.grid.columns)
            if screenError then
                headerErrors = { screenError }
            end
            if not validated or #(headerErrors or {}) > 0 then
                local reason = table.concat(headerErrors or { "unsupported layout header" }, "; ")
                if recoverLayout(context, reason) then
                    return true
                end
                if context.recoveryReason then
                    addError(context, context.recoveryReason)
                else
                    for _, headerError in ipairs(headerErrors or {}) do
                        addError(context, headerError)
                    end
                end
                context.stage = nil
                context.tokens = nil
                context.loadCandidates = nil
                context.loadCandidateIndex = nil
                return completeLoad(context, true)
            end

            context.document = validated
            context.layoutSourceVersion = sourceVersion
            context.layoutMigrationVersion = sourceVersion
            context.itemIndex = panelsIndex
            context.itemIndent = panelsIndent or 2
            context.itemNumber = 0
            context.identifiers = {}
            context.serviceIndex = 0
            context.stage = sourceVersion < context.layoutValidator.VERSION and "header-migrate" or "header-finalize"
            return true
        end

        if stage == "header-migrate" then
            local migrated, nextVersion = context.layoutValidator.migrateHeaderStep(context.document)
            if not migrated then
                return fail(nextVersion)
            end
            context.layoutMigrationVersion = nextVersion
            if nextVersion == context.layoutValidator.VERSION then
                context.stage = "header-finalize"
            end
            return true
        end

        if stage == "header-finalize" then
            local validated, headerErrors = context.layoutValidator.finalizeHeader(context.document)
            if not validated or #(headerErrors or {}) > 0 then
                local reason = table.concat(headerErrors or { "unsupported layout header" }, "; ")
                if recoverLayout(context, reason) then
                    return true
                end
                if context.recoveryReason then
                    addError(context, context.recoveryReason)
                else
                    for _, headerError in ipairs(headerErrors or {}) do
                        addError(context, headerError)
                    end
                end
                context.stage = nil
                context.tokens = nil
                context.loadCandidates = nil
                context.loadCandidateIndex = nil
                return completeLoad(context, true)
            end

            context.themeSource = "option"
            if not context.radioBackground then
                applyTheme(context, context.themeBuilder.build(context.themeMode), 255)
            end

            context.session = validated.session or {}
            if not context.legacyFlight.armed and validArmName(context.session.armSource) then
                context.legacyFlight.armed = context.session.armSource
            end
            -- A bad debrief must not cost the dashboard; keep its valid tiles.
            local debriefErrors, debriefWarnings = context.layoutValidator.validateDebrief(validated)
            for _, message in ipairs(debriefErrors) do
                addNotice(context, "warning", message)
            end
            for _, message in ipairs(debriefWarnings) do
                addNotice(context, "warning", message)
            end
            context.document = validated
            if context.layoutSourceVersion < context.layoutValidator.VERSION then
                addNotice(
                    context,
                    "warning",
                    "Layout version "
                        .. tostring(context.layoutSourceVersion)
                        .. " was migrated in memory; use Save to write version "
                        .. tostring(context.layoutValidator.VERSION)
                        .. "."
                )
            end
            context.glassWork = nil
            context.stage = context.radioBackground and "glass" or "services"
            return true
        end

        if stage == "glass" then
            if not context.glassWork then
                if not context.glassModule then
                    local analyzer, message = loadModule(context.path, "lib/glass.lua")
                    if not analyzer then
                        return fail("glass: " .. tostring(message))
                    end
                    context.glassModule = analyzer
                    return true
                end
                if not context.backgroundCacheModule then
                    local cache, message = loadModule(context.path, "lib/background_cache.lua")
                    if not cache then
                        return fail("glass cache: " .. tostring(message))
                    end
                    context.backgroundCacheModule = cache
                    return true
                end
                if not context.glassFile then
                    local file, message = loadModule(context.path, "lib/verified_file.lua")
                    if not file then
                        return fail("glass cache: " .. tostring(message))
                    end
                    context.glassFile = file
                    return true
                end
                local persistent = context.backgroundCacheModule.new(
                    context.yaml,
                    context.glassFile,
                    context.layoutStore.sdRoot(context.path) .. "AEROGRID/cache/backgrounds.yml"
                )
                context.glassCache = context.glassCache or {}
                context.glassWork =
                    context.glassModule.new(context.themeBuilder, context.yaml, context.glassCache, persistent)
                return true
            end
            local work = context.glassWork
            if work:step() then
                applyTheme(context, work.theme, work.opacity)
                if work.reason and context.diagnosticsLog then
                    context.diagnosticsLog:append(context, "glass", work.reason, getTime())
                end
                if work.cacheReason and context.diagnosticsLog then
                    context.diagnosticsLog:append(context, "glass cache", work.cacheReason, getTime())
                end
                context.glassWork = nil
                context.stage = "services"
            end
            return true
        end

        if stage == "services" then
            -- Services are staged for the same reason panels are: each module has
            -- to be compiled and run, and the whole set does not fit in one callback.
            -- They are built before any panel, so a panel can subscribe from
            -- inside its own create call.
            local index = context.serviceIndex

            if index == 0 then
                local support, supportError = loadModule(context.path, "lib/services.lua")
                if not support then
                    -- A dashboard without services still renders: every panel sees
                    -- nil and must degrade to an unavailable presentation.
                    addError(context, "services: " .. tostring(supportError))
                    context.serviceIndex = nil
                    context.stage = "panels"
                    return true
                end

                context.servicesModule = support
                context.serviceRuntime = support.runtime(support.environment())
                context.serviceRuntime.host = context
                context.serviceRuntime.modules = {}
                context.serviceRuntime.chartColumns = context.chartColumns
                context.navigationHomes = context.navigationHomes or {}
                context.serviceRuntime.navigationHomes = context.navigationHomes
                context.serviceIndex = 1
                return true
            end

            if not context.telemetryPublisherReady then
                context.telemetryPublisherReady = true
                -- Shared by every widget and rebuilt when the model changes,
                -- since sensor sources belong to the model.
                if not sharedTelemetry.publisher or sharedTelemetry.model ~= context.modelFilename then
                    local module, moduleError = loadModule(context.path, "lib/telemetry_publisher.lua")
                    local ok, instance = false, moduleError
                    if module then
                        ok, instance = pcall(module.new, context.serviceRuntime.env)
                    end
                    if not ok then
                        addError(context, "telemetry publisher: " .. tostring(instance))
                        return true
                    end
                    sharedTelemetry.publisher, sharedTelemetry.model = instance, context.modelFilename
                end
                context.serviceRuntime.telemetryPublisher = sharedTelemetry.publisher
                return true
            end

            local definition = context.servicesModule.DEFINITIONS[index]
            if not definition then
                context.serviceIndex = nil
                context.stage = "panels"
                return true
            end

            context.serviceIndex = index + 1

            local module, moduleError
            if definition.id == "armed" then
                module = context.armedConfig
            else
                module, moduleError = loadModule(context.path, definition.file)
            end
            local constructor = module and rawget(module, "new") or nil
            if type(constructor) == "function" then
                local runtime = context.serviceRuntime
                if not runtime then
                    return fail("service runtime is missing")
                end
                runtime.modules[definition.id] = module
                if definition.id == "armed" then
                    local owner = context.flightFactory.broker
                    local legacy = context.legacyFlight
                    runtime.modelArmed = owner and owner.document and owner.document.armed or legacy and legacy.armed
                    context.builtArmed = { value = runtime.modelArmed }
                end
                local ok, instance = pcall(constructor, runtime.env, context.servicesModule, runtime)
                if ok and type(instance) == "table" then
                    context.servicesModule.register(runtime, instance, getTime())
                    if definition.id == "telemetry" then
                        instance:setLayoutOrder(function()
                            return context.document and context.document.panels
                        end)
                    end
                else
                    addError(context, definition.id .. ": " .. tostring(instance))
                end
            else
                addError(context, definition.id .. ": " .. tostring(moduleError or "service module has no constructor"))
            end

            return true
        end

        if stage == "panels" then
            local tokens = context.tokens
            local index = context.itemIndex

            if not tokens then
                return fail("layout tokens are missing")
            end
            local token = index and tokens[index] or nil
            if not index or not token or token.indent < context.itemIndent then
                context.tokens = nil
                context.loadCandidates = nil
                context.loadCandidateIndex = nil
                if context.configureFlight then
                    context.configureFlight(context)
                end
                local document = context.document
                -- A layout that has never had a debrief derives one once every
                -- panel has registered its thresholds, just before the load ends.
                context.debriefDeriving = document and document.debrief == nil and context.deriveDebrief ~= nil
                if context.configureDebrief and not context.debriefDeriving then
                    context.configureDebrief(context)
                end
                context.loadConfigured = true
                if context.pending then
                    context.pendingIndex = 1
                    context.pendingPlacement = context.pending[1]
                    context.stage = "panel-build"
                    return true
                end
                if context.debriefDeriving then
                    context.stage = "debrief"
                    return true
                end
                return completeLoad(context)
            end

            local placement, nextIndex, itemError = context.yaml.itemAt(tokens, index, context.itemIndent)
            if itemError then
                return fail(itemError)
            end

            context.itemIndex = nextIndex
            context.itemNumber = context.itemNumber + 1
            context.pendingPlacement = placement
            context.panelMigrationVersion = context.layoutSourceVersion
            context.stage = context.panelMigrationVersion < context.layoutValidator.VERSION and "panel-migrate"
                or "panel-validate"
            return true
        end

        -- Deriving a debrief loads its module in one step, derives the tiles
        -- a few panels per step, and configures the recorder in a last one.
        if stage == "debrief" then
            local module = context.debriefDeriving
            if module == true then
                module = context.layoutValidator.debrief and context.layoutValidator.debrief()
                if module then
                    context.debriefDeriving = module
                    return true
                end
            elseif module then
                if context.deriveDebrief(context, module) then
                    context.debriefDeriving = false
                end
                return true
            end
            context.debriefDeriving = nil
            if context.configureDebrief then
                context.configureDebrief(context)
            end
            return completeLoad(context)
        end

        if stage == "panel-migrate" then
            local migrated, nextVersion =
                context.layoutValidator.migratePanelStep(context.pendingPlacement, context.panelMigrationVersion)
            if not migrated then
                return fail(nextVersion)
            end
            context.panelMigrationVersion = nextVersion
            if nextVersion == context.layoutValidator.VERSION then
                context.stage = "panel-validate"
            end
            return true
        end

        if stage == "panel-validate" then
            local placement = context.pendingPlacement
            if type(placement) ~= "table" then
                return fail("pending panel migration is missing")
            end
            -- Released layouts set flight detection on the counter; model settings adopt it once.
            local config, legacy = placement.config, context.legacyFlight
            if type(config) == "table" then
                if
                    placement.type == "flight-counter"
                    and ((context.layoutSourceVersion or 5) < 5 or config._legacyFlight)
                    and not legacy.flight
                then
                    legacy.flight = context.flightConfig.resolve(config)
                end
            end
            local valid, panelError = context.layoutValidator.validatePanel(
                placement,
                context.itemNumber,
                context.grid,
                context.document.panels,
                context.identifiers,
                context.document.grid
            )
            if valid then
                context.identifiers[placement.id] = true
                context.document.panels[#context.document.panels + 1] = placement
                if not hidden and not context.pending then
                    context.stage = "panel-build"
                    return true
                end
                context.pending = context.pending or {}
                context.pending[#context.pending + 1] = placement
            else
                addError(context, panelError)
            end
            context.pendingPlacement = nil
            context.panelMigrationVersion = nil
            context.stage = "panels"
            return true
        end

        if stage == "panel-build" then
            if hidden and not context.pendingIndex then
                context.pending = context.pending or {}
                context.pending[#context.pending + 1] = context.pendingPlacement
            else
                buildPanel(context, context.pendingPlacement)
            end
            if context.pendingIndex then
                context.pendingIndex = context.pendingIndex + 1
                context.pendingPlacement = context.pending[context.pendingIndex]
                context.stage = context.pendingPlacement and "panel-build"
                    or context.debriefDeriving and "debrief"
                    or "load-complete"
            else
                context.pendingPlacement = nil
                context.panelMigrationVersion = nil
                context.stage = "panels"
            end
            return true
        end

        if stage == "load-complete" then
            return completeLoad(context)
        end

        return false
    end

    --- Begin a staged load, discarding anything already on screen.
    ---@param context AeroGridContext
    local function beginLoad(context)
        context.glassWork = nil
        context.themeCache, context.startupThemes = context.startupThemes, nil
        context.firstRefreshUntil = nil
        if context.flightFactory then
            local member = context.flightFactory.members[context]
            if member then
                member.pending = true
                context.flightFactory.revision = (context.flightFactory.revision or 0) + 1
            end
        end
        context.panels = {}
        context.rejected = {}
        context.errors = {}
        context.notices = {}
        context.errorLabel = nil
        context.tokens = nil
        context.headerScan = nil
        context.source = nil
        context.document = nil
        context.layoutSourceVersion = nil
        context.layoutMigrationVersion = nil
        context.pending = nil
        context.pendingIndex = nil
        context.loadConfigured = nil
        context.debriefDeriving = nil
        context.debriefJob = nil
        context.debriefDerivePending = nil
        context.debriefGenerated = nil
        context.derivedDebrief = nil
        context.pendingPlacement = nil
        context.panelMigrationVersion = nil
        context.identifiers = nil
        context.itemIndex = nil
        context.loadCandidates = nil
        context.loadCandidateIndex = nil
        context.itemNumber = 0
        context.legacyFlight = {}
        context.builtArmed = nil
        -- Subscriptions belong to the panels that made them, so the registry is
        -- rebuilt with the dashboard rather than reused across a reload.
        context.serviceRuntime = nil
        context.serviceIndex = nil
        context.telemetryPublisherReady = nil
        context.themeNames = { "modern-dark" }
        if context.radioBackground then
            context.themeNames[#context.themeNames + 1] = "modern-light"
        elseif context.themeMode ~= "modern-dark" then
            context.themeNames[#context.themeNames + 1] = context.themeMode
        end
        context.themeDefinitions = {}
        context.themeReadIndex = 1
        context.stage = "theme-read"
    end

    return {
        recoverLayout = recoverLayout,
        panelRect = panelRect,
        reservedFor = reservedFor,
        buildServices = buildServices,
        buildPanel = buildPanel,
        registerThresholds = registerThresholds,
        advanceLoad = advanceLoad,
        beginLoad = beginLoad,
    }
end

return module

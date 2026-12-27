-- SPDX-License-Identifier: GPL-2.0-only

local archive, verifiedFile, sidecar = ...
local save = {}
-- Each step also checks ownership and dispatches; the codec gets the rest.
local SLOTS = 6
local ALLOWANCE = SLOTS * 500 - 300

local function close(ops, job)
    local handle = job.handle
    job.handle = nil
    local ok, message = ops.close(handle)
    assert(ok ~= false and not message, message or "Cannot close temporary file")
end

local function finish(self, job, message, cancelled)
    local ops = self.ops
    if job.handle then
        local ok, err = pcall(close, ops, job)
        if not ok then
            message = tostring(message or "Save failed") .. "; " .. tostring(err)
        end
    end
    if job.temporary then
        local ok, removed, detail = pcall(ops.remove, job.temporary)
        if not ok or not removed then
            local cleanup = "Cannot remove debrief temporary file: " .. tostring(detail or removed)
            print("[AeroGrid] ERROR " .. cleanup)
            message = message and message .. "; " .. cleanup or cleanup
        end
    end
    job.error, job.cancelled, job.done = message, cancelled, true
    self.finished = self.finished + 1
    job.result, job.encoder, job.verifier, job.next = nil, nil, nil, nil
end

local function codecStep(codec)
    local done, reason, detail = codec:step(ALLOWANCE)
    if done == nil then
        error(reason .. (detail and ": " .. detail or ""), 0)
    end
    return done
end

local function step(self, job)
    local owner, ops = self.owner, self.ops
    local modelOk, filename = pcall(owner.identity, owner)
    if not modelOk or filename ~= job.identity.filename or owner.modelGeneration ~= job.identity.generation then
        return true, "Model changed during debrief save", true
    end
    -- Ownership problems are ordinary failures: the debrief still opens.
    local status, id = owner:debriefOwner()
    if status == "pending" then
        return false, nil, false, 20
    elseif status ~= "owned" then
        return true, id
    elseif job.id and id ~= job.id then
        return true, "Model settings ID changed during debrief save"
    end

    if not job.folder then
        job.id = id
        assert(type(job.layout) == "string" and string.match(job.layout, "^[%w_-]+$"), "Invalid debrief layout name")
        local missing = verifiedFile.missing(ops)
        assert(not missing, "Debrief file operation unavailable: " .. tostring(missing))
        job.folder = assert(sidecar.debriefPath(self.path, id)) .. "/" .. job.layout
        local made, reason = verifiedFile.ensureFolder(job.folder, ops)
        assert(made, reason)
        job.stamp, job.suffix, job.progress = archive.stamp(job.result.started), 1, 5
    elseif not job.filename then
        local path = job.folder .. "/" .. archive.name(job.stamp, job.suffix)
        if ops.stat(path) then
            job.suffix = job.suffix + 1
        else
            job.filename = path
        end
    elseif not self.codec then
        self.codec = assert(self.loadCodec())
    elseif not job.temporary then
        local temporary = job.filename .. ".tmp"
        local handle, reason = ops.open(temporary, "w")
        assert(handle, reason or "Cannot open temporary file for writing")
        job.handle, job.temporary = handle, temporary
        job.encoder = self.codec.encoder(job.result, function(bytes)
            local written, detail = ops.write(job.handle, bytes)
            if detail or not written or type(written) == "number" and written ~= #bytes then
                return nil, detail or "Cannot write temporary file"
            end
            return true
        end)
    elseif job.encoder then
        local encoder = job.encoder
        if codecStep(encoder) then
            close(ops, job)
            job.size, job.progress, job.encoder = encoder.size, 45, nil
        else
            job.progress = 5 + 35 * math.max(0, encoder.tile - 1) // math.max(1, #job.result.tiles)
        end
    elseif not job.verified and not job.verifier then
        local info = ops.stat(job.temporary)
        assert(info and info.size == job.size, "Temporary file size does not match")
        local handle, reason = ops.open(job.temporary, "r")
        assert(handle, reason or "Cannot reopen temporary file for verification")
        job.handle = handle
        job.verifier = self.codec.verifier(function(limit)
            local size = math.min(limit, job.size - job.verifier.size)
            if size == 0 then
                return ""
            end
            local bytes, detail = ops.read(handle, size)
            if detail or type(bytes) ~= "string" or #bytes ~= size then
                return nil, detail or "Cannot read temporary file"
            end
            return bytes
        end)
    elseif job.verifier then
        if codecStep(job.verifier) then
            close(ops, job)
            job.verified, job.verifier, job.progress = true, nil, 75
        else
            job.progress = 45 + 30 * job.verifier.size // job.size
        end
    elseif ops.stat(job.filename) then
        job.filename, job.suffix = nil, job.suffix + 1
    else
        local renamed, reason = ops.rename(job.temporary, job.filename)
        assert(renamed, reason or "Cannot install verified debrief")
        job.temporary = nil
        return true
    end
    return false
end

local function taskStep(task, now, slots)
    local self = task.save
    local job = self.first
    if not job then
        task.due = math.huge
        return 0
    end
    local ok, done, message, cancelled, wait = pcall(step, self, job)
    if not ok or done then
        local nextJob = job.next
        local reason = ok and message or not ok and string.gsub(tostring(done), "^.-%.lua:%d+: ", "", 1) or nil
        finish(self, job, reason, cancelled)
        self.first = nextJob
        if not nextJob then
            self.last = nil
            self.owner:dropTasks()
        end
    end
    task.due = self.first and now + (wait or 0) or math.huge
    return slots, self.first ~= nil and not wait
end

function save.new(owner, path, loadCodec, ops)
    local self = {
        owner = owner,
        path = path,
        loadCodec = loadCodec,
        ops = verifiedFile.operations(ops),
        flights = setmetatable({}, { __mode = "k" }),
        finished = 0,
    }
    self.task = { name = "debrief.save", cost = SLOTS, due = math.huge, save = self, step = taskStep }

    function self:pending()
        return self.first ~= nil
    end

    --- Saves finished so far, so a reader can tell the folder changed.
    function self:saved()
        return self.finished
    end

    function self:submit(layout, result)
        local identity = result.identity
        if not identity or not identity.filename then
            return { done = true, progress = 0, error = "Cannot identify the model for this flight." }
        end
        -- All histories retain the same immutable end event identity. Keep
        -- outcomes for late peer captures, but not after the flight is gone.
        local layouts = self.flights[identity]
        if not layouts then
            layouts = {}
            self.flights[identity] = layouts
        end
        local job = layouts[layout]
        if not job then
            job = { identity = identity, id = identity.archiveId, layout = layout, result = result, progress = 0 }
            layouts[layout] = job
            if self.last then
                self.last.next = job
            else
                self.first, self.task.due = job, 0
                owner:dropTasks()
                owner:wake(self.task)
            end
            self.last = job
        end
        return job
    end
    return self
end

return save

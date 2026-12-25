-- SPDX-License-Identifier: GPL-2.0-only

-- Step a debrief_file codec to completion in memory, counting the Lua
-- instructions of the costliest step.
return function(codec, allowance)
    local function measure(fn)
        local count = 0
        debug.sethook(function()
            count = count + 1
        end, "", 1)
        local a, b, c = fn()
        debug.sethook()
        return count, a, b, c
    end

    local files = {}

    --- The file's bytes and the most instructions any step used.
    function files.encode(result, stepAllowance)
        local chunks = {}
        local job = codec.encoder(result, function(chunk)
            assert(#chunk <= 256)
            chunks[#chunks + 1] = chunk
            return true
        end)
        local worst = 0
        while true do
            local used, done, reason, detail = measure(function()
                return job:step(stepAllowance or allowance)
            end)
            worst = math.max(worst, used)
            assert(done ~= nil, tostring(reason) .. ": " .. tostring(detail))
            if done then
                return table.concat(chunks), worst
            end
        end
    end

    --- The decoded result (or nil, reason and detail) and the most
    --- instructions any step used. readSize shortens first-pass reads;
    --- secondSize shortens the third read after the rewind.
    function files.decode(bytes, readSize, stepAllowance, other, secondSize)
        local offset, rewound, reads = 1, false, 0
        local job = (other or codec).decoder(function(limit)
            local size = limit
            if not rewound then
                size = math.min(readSize or limit, limit)
            else
                reads = reads + 1
                if secondSize and reads == 3 then
                    size = secondSize
                end
            end
            local chunk = string.sub(bytes, offset, offset + size - 1)
            offset = offset + #chunk
            return chunk
        end, function()
            offset, rewound = 1, true
            return true
        end)
        local worst = 0
        while true do
            local used, result, reason, detail = measure(function()
                return job:step(stepAllowance or allowance)
            end)
            worst = math.max(worst, used)
            if result ~= false then
                return result, reason, detail, worst
            end
        end
    end

    return files
end

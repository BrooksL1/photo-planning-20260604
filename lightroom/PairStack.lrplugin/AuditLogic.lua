-- Pure Lua review: suggest corrections without changing stack membership.
local Logic = require 'PairLogic'
local M = {}
local function timestamp(photo, options)
    local time = photo.time
    if type(time) ~= 'number' or time ~= time or math.abs(time) == math.huge then return nil end
    if options.precision == 'second' then return math.floor(time) end
    return time
end
local function eligible(photo, options)
    if photo.virtual then return false, 'Virtual copy (excluded by the matching rules)' end
    if photo.format == 'VIDEO' then return false, 'Video (excluded by the matching rules)' end
    if not timestamp(photo, options) then return false, 'Missing capture timestamp' end
    local matches, _, field = Logic.captureMatches(Logic.captureMetadata(photo.capture), Logic.captureMetadata(photo.capture))
    if not matches then return false, 'Insufficient capture metadata: ' .. field end
    return true
end
local function compare(a, b, options)
    if a.folder ~= b.folder then return false, 'Different folders (Lightroom folder-stack restriction)' end
    if timestamp(a, options) ~= timestamp(b, options) then return false, 'Different capture timestamps' end
    local matches, reason, field = Logic.versionMatches(a,b)
    if not matches then return false, (reason == 'conflict' and 'Conflicting ' or 'Insufficient ') .. field end
    return true
end
local function checkStack(group, options, check)
    local issues, profiles, seen = {}, {}, {}
    local first = group.members[1]
    for _, photo in ipairs(group.members) do
        local ok, reason = eligible(photo, options)
        if not ok then issues[#issues + 1] = { first = photo, reason = reason } end
        if photo.folder ~= first.folder then
            issues[#issues + 1] = { first = first, second = photo, reason = 'Different folders' }
        elseif timestamp(photo, options) ~= timestamp(first, options) then
            issues[#issues + 1] = { first = first, second = photo, reason = 'Different capture timestamps' }
        end
        local key = Logic.versionProfileKey(photo)
        if not seen[key] then profiles[#profiles + 1] = photo; seen[key] = true end
        if not check() then return nil end
    end
    if #issues == 0 then
        for i, a in ipairs(profiles) do
            for j = 1, i - 1 do
                local matches, reason = compare(a, profiles[j], options)
                if not matches then issues[#issues + 1] = { first = a, second = profiles[j], reason = reason } end
                if not check() then return nil end
                if #issues >= 20 then break end
            end
            if #issues >= 20 then break end
        end
    end
    return { group = group, issues = issues, profiles = profiles, valid = #issues == 0 }
end

function M.review(stacks, unstacked, options, checkpoint)
    local result = { checked = {}, problems = {}, joins = {}, unmatched = {}, validCount = 0 }
    for _, group in ipairs(stacks) do
        for _, photo in ipairs(group.members) do Logic.markNameIdentity(photo, options.checkNames) end
    end
    for _, photo in ipairs(unstacked) do Logic.markNameIdentity(photo, options.checkNames) end
    local work = 0
    local function check()
        work = work + 1
        if checkpoint and (work == 1 or work % 100 == 0) and checkpoint() == false then return false end
        return true
    end
    local index = {}
    for _, group in ipairs(stacks) do
        local reviewed = checkStack(group, options, check)
        if not reviewed then return nil end
        result.checked[#result.checked + 1] = reviewed
        if reviewed.valid then
            result.validCount = result.validCount + 1
            local top = group.top
            index[top.folder] = index[top.folder] or {}
            local time = timestamp(top, options)
            index[top.folder][time] = index[top.folder][time] or {}
            table.insert(index[top.folder][time], reviewed)
        else
            result.problems[#result.problems + 1] = reviewed
            -- Suggest compatible subgroups; existing stack flags are ignored
            -- only in these copies used for a read-only matching plan.
            local copies = {}
            for _, photo in ipairs(group.members) do
                local copy = {}
                for key, value in pairs(photo) do copy[key] = value end
                copy.stacked = false
                copies[#copies + 1] = copy
            end
            reviewed.subgroups = Logic.plan(copies, options, checkpoint)
            if not reviewed.subgroups then return nil end
        end
    end
    local joinsByTarget = {}
    for _, photo in ipairs(unstacked) do
        if not check() then return nil end
        local ok, reason = eligible(photo, options)
        local targets = {}
        if ok then
            local bucket = index[photo.folder] and index[photo.folder][timestamp(photo, options)] or {}
            for _, reviewed in ipairs(bucket) do
                local matches = true
                for _, member in ipairs(reviewed.profiles) do
                    if not compare(photo, member, options) then matches = false end
                    if not check() then return nil end
                    if not matches then break end
                end
                if matches then targets[#targets + 1] = reviewed.group end
            end
        end
        table.sort(targets, function(a,b) return a.top.id < b.top.id end)
        if #targets > 0 then
            local join = { photo = photo, targets = targets, ambiguous = #targets > 1 }
            result.joins[#result.joins + 1] = join
            for _, group in ipairs(targets) do
                joinsByTarget[group.top.id] = joinsByTarget[group.top.id] or {}
                table.insert(joinsByTarget[group.top.id], join)
            end
        else
            result.unmatched[#result.unmatched + 1] = { photo = photo, reason = reason or 'No compatible valid stack represented in the selection' }
        end
    end
    -- Candidates can each match the existing stack but conflict with each
    -- other when the existing stack lacks a discriminating field.
    for _, joins in pairs(joinsByTarget) do
        local profiles, byKey = {}, {}
        for _, join in ipairs(joins) do
            local key = Logic.versionProfileKey(join.photo)
            local profile = byKey[key]
            if not profile then profile = { photo = join.photo, joins = {} }; byKey[key] = profile; profiles[#profiles + 1] = profile end
            profile.joins[#profile.joins + 1] = join
            if not check() then return nil end
        end
        for i, a in ipairs(profiles) do
            for j = 1, i - 1 do
                local b = profiles[j]
                if not compare(a.photo, b.photo, options) then a.competing, b.competing = true, true end
                if not check() then return nil end
            end
        end
        for _, profile in ipairs(profiles) do
            if profile.competing then for _, join in ipairs(profile.joins) do join.competing = true end end
        end
    end
    table.sort(result.problems, function(a,b) return a.group.top.id < b.group.top.id end)
    table.sort(result.joins, function(a,b) return a.photo.id < b.photo.id end)
    table.sort(result.unmatched, function(a,b) return a.photo.id < b.photo.id end)
    return result
end

return M

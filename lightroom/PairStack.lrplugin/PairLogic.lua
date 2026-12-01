-- Pure Lua: no Lightroom globals, so pairing/rating rules can be tested separately.
local M = {}

function M.isRaw(photo)
    return photo.format == 'RAW' or photo.format == 'DNG'
end

function M.chooseTop(a, b, options)
    local ar, br = a.rating or 0, b.rating or 0
    if options.higherRated and ar ~= br then
        if ar > br then return a, b else return b, a end
    end
    if M.isRaw(a) ~= M.isRaw(b) then
        if M.isRaw(a) == (options.prefer == 'raw') then return a, b else return b, a end
    end
    -- Stable ordering when both the rating and format preference tie.
    if a.path < b.path or (a.path == b.path and a.id < b.id) then return a, b end
    return b, a
end

function M.lowerRating(topRating, mode, fixedRating)
    if mode == 'keep' then return nil end
    if mode == 'match' then return topRating or 0 end
    assert(mode == 'fixed', 'Unknown rating mode')
    assert(type(fixedRating) == 'number' and fixedRating >= 0 and fixedRating <= 5
        and fixedRating == math.floor(fixedRating), 'Rating must be an integer from 0 to 5')
    return fixedRating
end

-- Use numeric capture values, not localized display strings. Missing data is
-- unknown and cannot provide evidence. This never reads image pixels.
M.captureFields = { 'cameraModel', 'cameraSerialNumber', 'shutterSpeed',
    'aperture', 'isoSpeedRating', 'focalLength' }
local settingFields = { 'shutterSpeed', 'aperture', 'isoSpeedRating', 'focalLength' }
local function textValue(value)
    if type(value) ~= 'string' then return nil end
    value = value:match('^%s*(.-)%s*$'):gsub('%s+', ' '):lower()
    if value == '' or value == 'unknown' or value == 'n/a' or value == 'none'
        or value == '0' or value == 'not available' then return nil end
    return value
end
function M.captureMetadata(values)
    values = values or {}
    local result = {
        cameraModel = textValue(values.cameraModel),
        cameraSerialNumber = textValue(values.cameraSerialNumber),
    }
    for _, key in ipairs(settingFields) do
        local value = values[key]
        if type(value) == 'number' and value > 0 and value < math.huge then
            result[key] = value
        end
    end
    return result
end
local function settingEqual(key, a, b)
    if key == 'isoSpeedRating' then return a == b end
    -- Only accommodate small numeric serialization differences (0.1%).
    return math.abs(a - b) <= math.max(1e-9, math.max(math.abs(a), math.abs(b)) * 0.001)
end
local function enoughMetadata(meta)
    if not meta.cameraModel then return false end
    local count = 0
    for _, key in ipairs(settingFields) do if meta[key] then count = count + 1 end end
    return count >= 3
end
function M.captureMatches(a, b)
    if not a.cameraModel or not b.cameraModel then return false, 'insufficient', 'camera model' end
    if a.cameraModel ~= b.cameraModel then return false, 'conflict', 'camera model' end
    if a.cameraSerialNumber and b.cameraSerialNumber
        and a.cameraSerialNumber ~= b.cameraSerialNumber then return false, 'conflict', 'camera serial number' end
    local count = 0
    for _, key in ipairs(settingFields) do
        if a[key] and b[key] then
            if not settingEqual(key, a[key], b[key]) then return false, 'conflict', key end
            count = count + 1
        end
    end
    if count < 3 then return false, 'insufficient', 'at least 3 shared capture settings' end
    return true
end
local function signature(meta)
    local values = {}
    for _, key in ipairs(M.captureFields) do
        local value = meta[key]
        local text = type(value) == 'number' and string.format('%.17g', value) or value or ''
        values[#values + 1] = #text .. ':' .. text
    end
    return table.concat(values, '|')
end
M.captureProfileKey = signature

-- Optional extra evidence from the user's capture-time naming convention.
-- Only two recognizable prefixes can conflict; a differently named version
-- continues to use the capture metadata checks.
function M.filenameTimestamp(photo)
    local name = photo.name
    if type(name) ~= 'string' and type(photo.path) == 'string' then name = photo.path:match('[^/]+$') end
    if type(name) ~= 'string' then return nil end
    local date, clock, fraction, rest = name:match('^(%d%d%d%d%-%d%d%-%d%d)[ _]+(%d%d%-%d%d%-%d%d)[ _]+(%d%d%d%d)(.*)$')
    if not date or (rest ~= '' and not rest:match('^[ _%.%-%(]')) then return nil end
    local year, month, day = date:match('^(%d+)%-(%d+)%-(%d+)$')
    local hour, minute, second = clock:match('^(%d+)%-(%d+)%-(%d+)$')
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    hour, minute, second = tonumber(hour), tonumber(minute), tonumber(second)
    if year < 1 or month < 1 or month > 12 or hour > 23 or minute > 59 or second > 59 then return nil end
    local days = {31,28,31,30,31,30,31,31,30,31,30,31}
    if year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0) then days[2] = 29 end
    if day < 1 or day > days[month] then return nil end
    return date .. ' ' .. clock .. ' ' .. fraction
end
-- Zero-subsecond check: cameras that record no subseconds give every frame of
-- a burst the same capture time, so file names are the only extra evidence.
function M.hasZeroSubsecond(time)
    if type(time) ~= 'number' or time ~= time or math.abs(time) == math.huge then return false end
    return time - math.floor(time) < 0.0005
end
-- Returns an identity string for names that carry a recognizable frame
-- number or timestamp, or nil when the name gives no evidence. Edit suffixes
-- (-Edit, -Enhanced-NR, _v2, extensions, prefixes such as DSC_/IMG_) are ignored.
function M.nameIdentity(photo)
    local ts = M.filenameTimestamp(photo)
    if ts then return 'time:' .. ts end
    local name = photo.name
    if type(name) ~= 'string' and type(photo.path) == 'string' then name = photo.path:match('[^/]+$') end
    if type(name) ~= 'string' then return nil end
    local stem = name:gsub('%.[^%.]*$', ''):lower()
    local phone = stem:match('%f[%d](%d%d%d%d%d%d%d%d[_%-]%d%d%d%d%d%d)%f[%D]')
    if phone then return 'time:' .. phone:gsub('%-', '_') end
    stem = stem:gsub('%d%d%d%d[%-_%.]%d%d[%-_%.]%d%d', ' ')
    local run = stem:match('%f[%d](%d%d%d+)%f[%D]')
    if not run then return nil end
    return 'frame:' .. (run:gsub('^0+', ''))
end
-- Marks photo.nameKey only for zero-subsecond photos; versionMatches and
-- versionProfileKey use it when present on both photos.
function M.markNameIdentity(photo, enabled)
    photo.nameKey = enabled and M.hasZeroSubsecond(photo.time) and M.nameIdentity(photo) or nil
end
function M.versionMatches(a,b)
    local matches, reason, field = M.captureMatches(M.captureMetadata(a.capture), M.captureMetadata(b.capture))
    if not matches then return false, reason, field end
    local first, second = M.filenameTimestamp(a), M.filenameTimestamp(b)
    if first and second and first ~= second then
        return false, 'conflict', 'filename capture timestamp (date/time/4-digit subsecond)'
    end
    if a.nameKey and b.nameKey and a.nameKey ~= b.nameKey then
        return false, 'conflict', 'file names (zero-subsecond capture time; names suggest different photos: ' .. a.nameKey .. ' / ' .. b.nameKey .. ')'
    end
    return true
end
function M.versionProfileKey(photo)
    local prefix = M.filenameTimestamp(photo) or ''
    local nameKey = photo.nameKey or ''
    return signature(M.captureMetadata(photo.capture)) .. '|filename:' .. #prefix .. ':' .. prefix .. '|name:' .. #nameKey .. ':' .. nameKey
end

local function skipped(stats, key, photo, reason)
    stats[key] = stats[key] + 1
    stats.details[#stats.details + 1] = { photo = photo, reason = reason }
end
local function metadataGroups(photos, stats, checkpoint)
    -- Collapse identical profiles first: thousands of identical versions need
    -- only one profile comparison rather than millions of photo comparisons.
    local nodes, bySignature = {}, {}
    for _, photo in ipairs(photos) do
        local meta = M.captureMetadata(photo.capture)
        if not enoughMetadata(meta) then
            skipped(stats, 'insufficient', photo, 'Insufficient capture metadata: camera model and at least 3 capture settings required')
        else
            local key = M.versionProfileKey(photo)
            local node = bySignature[key]
            if not node then
                node = { photo = photo, photos = {}, neighbors = {}, degree = 1 }
                nodes[#nodes + 1] = node
                bySignature[key] = node
            end
            node.photos[#node.photos + 1] = photo
        end
    end
    local comparisons = 0
    local function check()
        comparisons = comparisons + 1
        if checkpoint and comparisons % 500 == 0 and checkpoint() == false then return false end
        return true
    end
    for i, a in ipairs(nodes) do
        a.neighbors[i] = true
        for j = 1, i - 1 do
            local b = nodes[j]
            local matches, reason, field = M.versionMatches(a.photo, b.photo)
            if matches then
                a.neighbors[j], b.neighbors[i] = true, true
                a.degree, b.degree = a.degree + 1, b.degree + 1
            elseif reason == 'conflict' then
                a.conflict, b.conflict = true, true
                a.conflictField, b.conflictField = field, field
            end
            if not check() then return nil end
        end
    end
    -- Recognize complete components first. All-compatible profiles do not
    -- need a cubic scan of neighbor pairs to prove they have no bridges.
    local visited = {}
    for i in ipairs(nodes) do
        if not visited[i] then
            local component, head = { i }, 1
            visited[i] = true
            while head <= #component do
                for index in pairs(nodes[component[head]].neighbors) do
                    if not visited[index] then visited[index] = true; component[#component + 1] = index end
                    if not check() then return nil end
                end
                head = head + 1
            end
            local complete = true
            for _, index in ipairs(component) do
                if nodes[index].degree ~= #component then complete = false; break end
            end
            for _, index in ipairs(component) do nodes[index].complete = complete end
        end
    end
    -- A missing serial/setting must not bridge two conflicting originals.
    -- Exclude profiles that could attach to mutually incompatible profiles.
    for _, node in ipairs(nodes) do
        if not node.complete then
            local neighbors = {}
            for index in pairs(node.neighbors) do neighbors[#neighbors + 1] = index end
            for i, a in ipairs(neighbors) do
                for j = 1, i - 1 do
                    if not nodes[a].neighbors[neighbors[j]] then node.ambiguous = true end
                    if not check() then return nil end
                end
                if node.ambiguous then break end
            end
        end
    end
    local result, seen = {}, {}
    for i, node in ipairs(nodes) do
        if node.ambiguous then
            for _, photo in ipairs(node.photos) do
                skipped(stats, 'ambiguous', photo, 'Ambiguous matching evidence: could match more than one conflicting original')
            end
        elseif not seen[i] then
            local members, pending, head = {}, { i }, 1
            seen[i] = true
            while head <= #pending do
                local current = nodes[pending[head]]
                for _, photo in ipairs(current.photos) do members[#members + 1] = photo end
                for index in pairs(current.neighbors) do
                    if not seen[index] and not nodes[index].ambiguous then
                        seen[index] = true
                        pending[#pending + 1] = index
                    end
                end
                head = head + 1
            end
            -- Removing ambiguous bridges leaves mutually compatible groups.
            if #members >= 2 then result[#result + 1] = members
            else
                local key = node.conflict and 'conflict' or (#nodes > 1 and 'insufficient' or 'single')
                local reason = key == 'conflict' and ('Conflicting matching evidence (' .. (node.conflictField or 'capture metadata') .. '): no compatible version at this timestamp')
                    or key == 'insufficient' and 'Insufficient shared capture metadata: fewer than 3 shared settings'
                    or 'No matching version at this timestamp'
                skipped(stats, key, members[1], reason)
            end
        end
    end
    return result
end

function M.plan(photos, options, checkpoint)
    local folders, result = {}, {}
    local stats = { unsupported = 0, missingTime = 0, single = 0, stacked = 0,
        insufficient = 0, conflict = 0, ambiguous = 0, details = {} }
    for _, photo in ipairs(photos) do
        if photo.virtual or photo.format == 'VIDEO' then
            stats.unsupported = stats.unsupported + 1
        elseif type(photo.time) ~= 'number' or photo.time ~= photo.time
            or math.abs(photo.time) == math.huge then
            stats.missingTime = stats.missingTime + 1
        else
            local time = photo.time
            if options.precision == 'second' then time = math.floor(time) end
            folders[photo.folder] = folders[photo.folder] or {}
            local groups = folders[photo.folder]
            groups[time] = groups[time] or {}
            table.insert(groups[time], photo)
        end
    end
    for _, groups in pairs(folders) do
        for _, group in pairs(groups) do
            if checkpoint and checkpoint() == false then return nil, stats end
            if #group == 1 then
                stats.single = stats.single + 1
            else
                local alreadyStacked = false
                for _, photo in ipairs(group) do alreadyStacked = alreadyStacked or photo.stacked end
                if alreadyStacked then
                    stats.stacked = stats.stacked + 1
                else
                    local matched = metadataGroups(group, stats, checkpoint)
                    if not matched then return nil, stats end
                    for _, members in ipairs(matched) do
                        table.sort(members, function(a, b)
                            return a ~= b and M.chooseTop(a,b,options) == a
                        end)
                        local rawCount = 0
                        for _, photo in ipairs(members) do if M.isRaw(photo) then rawCount = rawCount + 1 end end
                        result[#result + 1] = { top = members[1], members = members, multipleRaw = rawCount > 1 }
                    end
                end
            end
        end
    end
    table.sort(result, function(a,b)
        if a.top.folder ~= b.top.folder then return a.top.folder < b.top.folder end
        if a.top.time ~= b.top.time then return a.top.time < b.top.time end
        return a.top.id < b.top.id
    end)
    table.sort(stats.details, function(a,b) return a.photo.id < b.photo.id end)
    return result, stats
end

return M

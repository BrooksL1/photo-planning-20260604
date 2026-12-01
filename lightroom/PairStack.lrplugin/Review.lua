local LrBinding = import 'LrBinding'
local LrDialogs = import 'LrDialogs'
local LrColor = import 'LrColor'
local LrPathUtils = import 'LrPathUtils'
local LrPrefs = import 'LrPrefs'
local LrProgressScope = import 'LrProgressScope'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Audit = require 'AuditLogic'
local Logic = require 'PairLogic'
local M = {}

local function settings(context)
    local prefs = LrPrefs.prefsForPlugin()
    local p = LrBinding.makePropertyTable(context)
    p.precision = prefs.groupPrecision or 'exact'
    p.checkNames = prefs.checkZeroSubsecondNames ~= false
    local f, bind = LrView.osFactory(), LrView.bind
    if LrDialogs.presentModalDialog {
        title = 'Stack Helper: review selection', actionVerb = 'Preview',
        contents = f:column {
            bind_to_object = p, spacing = f:control_spacing(),
            f:static_text { title = 'Review complete folder stacks represented in your selection, including hidden members. Find selected unstacked photos that could join those stacks. No catalog-wide search is performed.', width = 620, height_in_lines = 3 },
            f:row {
                f:static_text { title = 'Timestamp matching:', width = 175 },
                f:popup_menu { value = bind 'precision', width = cardWidth, items = {
                    { title = 'Exact capture timestamp', value = 'exact' },
                    { title = 'Same whole second', value = 'second' },
                } },
            },
            f:checkbox { title = 'Check stacks with zero-subsecond capture times by file name (recommend breaking when names suggest different photos)', value = bind 'checkNames' },
            f:static_text { title = 'Names such as DSC_1234 and DSC_1235 are different frames; DSC_1234 and DSC_1234-Edit.tif are the same photo. Names with no recognizable frame number or timestamp give no evidence and never trigger a recommendation.', width = 620, height_in_lines = 3 },
            f:static_text { title = 'Both checks use the current camera, capture-setting, and structured filename rules. Invalid stacks receive review suggestions; joins must match every existing member. Only stacks with break/add recommendations enter the queue. Approve or skip one stack at a time.', width = 620, height_in_lines = 4 },
            f:static_text { title = 'Approve Breaking or Approve Adding changes the displayed stack immediately (macOS, All Photographs or one folder). Browsing makes no changes. Up to six thumbnails are shown together. Ratings stay unchanged.', width = 620, height_in_lines = 3 },
        },
    } ~= 'ok' then return nil end
    prefs.checkZeroSubsecondNames = p.checkNames
    return { precision = p.precision, checkNames = p.checkNames,
        higherRated = prefs.higherRated ~= false, prefer = prefs.prefer or 'raw' }
end

local function collect(catalog, helpers, progress, selection)
    local selected = selection or helpers.selectedPhotos(catalog)
    if #selected == 0 then error('Select stacks and unstacked photos to review first.') end
    local stacks, unstacked, unreadable, seen, looseSeen = {}, {}, {}, {}, {}
    local function record(photo)
        local item = helpers.record(photo)
        item.displayTime = photo:getFormattedMetadata('dateTimeOriginal') or 'unknown'
        local dimensions = photo:getRawMetadata('dimensions')
        item.displayDimensions = type(dimensions) == 'table' and dimensions.width and dimensions.height
            and (tostring(dimensions.width) .. ' x ' .. tostring(dimensions.height))
            or photo:getFormattedMetadata('dimensions') or 'unknown'
        item.displayFileSize = photo:getRawMetadata('fileSize')
        return item
    end
    for i, photo in ipairs(selected) do
        if progress:isCanceled() then return nil end
        if photo:getRawMetadata('isInStackInFolder') then
            local members = helpers.stackMembers(photo)
            if members then
                local top = members[1]
                if not seen[top.localIdentifier] then
                    local group = { members = {} }
                    for _, member in ipairs(members) do group.members[#group.members + 1] = record(member) end
                    group.top = group.members[1]
                    stacks[#stacks + 1] = group
                    seen[top.localIdentifier] = true
                end
            elseif not looseSeen[photo.localIdentifier] then
                unreadable[#unreadable + 1] = record(photo)
                looseSeen[photo.localIdentifier] = true
            end
        elseif not looseSeen[photo.localIdentifier] then
            unstacked[#unstacked + 1] = record(photo)
            looseSeen[photo.localIdentifier] = true
        end
        progress:setPortionComplete(i, #selected)
        if i % 100 == 0 then LrTasks.yield() end
    end
    return stacks, unstacked, unreadable, #selected
end

-- Successful actions change only the approved members/candidates. Keep other
-- SDK snapshots and recheck complete folder/time neighborhoods, including all
-- alternative targets and competing candidates. Failed/partial actions use a
-- full fresh scan instead. Approval guards still read live catalog metadata.
local function bucket(item, options)
    local time = item.time
    if type(time) == 'number' and options.precision == 'second' then time = math.floor(time) end
    return tostring(item.folder) .. '\0' .. tostring(time)
end

function M.updateAnalysis(cache, fresh, changed, options, checkpoint)
    local ids, affected = {}, {}
    local function mark(item)
        ids[item.id] = true
        affected[bucket(item, options)] = true
    end
    for _, item in ipairs(changed) do mark(item) end
    for _, group in ipairs(fresh.stacks) do for _, item in ipairs(group.members) do mark(item) end end
    for _, item in ipairs(fresh.unstacked) do mark(item) end
    for _, item in ipairs(fresh.unreadable) do mark(item) end
    local function touches(group)
        for _, item in ipairs(group.members) do if ids[item.id] then return true end end
        return false
    end
    local stacks, loose, unreadable = {}, {}, {}
    for _, group in ipairs(cache.stacks) do if not touches(group) then stacks[#stacks + 1] = group end end
    for _, group in ipairs(fresh.stacks) do stacks[#stacks + 1] = group end
    for _, item in ipairs(cache.unstacked) do if not ids[item.id] then loose[#loose + 1] = item end end
    for _, item in ipairs(fresh.unstacked) do loose[#loose + 1] = item end
    for _, item in ipairs(cache.unreadable) do if not ids[item.id] then unreadable[#unreadable + 1] = item end end
    for _, item in ipairs(fresh.unreadable) do unreadable[#unreadable + 1] = item end

    -- Invalid stacks may span several timestamps. Include every linked bucket
    -- so removing a stale recommendation never drops another candidate/target.
    local expanded = true
    while expanded do
        expanded = false
        for _, group in ipairs(stacks) do
            local hit = false
            for _, item in ipairs(group.members) do if affected[bucket(item, options)] then hit = true; break end end
            if hit then
                for _, item in ipairs(group.members) do
                    local key = bucket(item, options)
                    if not affected[key] then affected[key], expanded = true, true end
                end
            end
        end
        if checkpoint and checkpoint() == false then return nil end
    end
    local reviewStacks, reviewLoose, targetIds, looseIds = {}, {}, {}, {}
    for _, group in ipairs(stacks) do
        if affected[bucket(group.members[1], options)] then
            reviewStacks[#reviewStacks + 1] = group; targetIds[group.top.id] = true
        end
    end
    for _, item in ipairs(loose) do
        if affected[bucket(item, options)] then reviewLoose[#reviewLoose + 1] = item; looseIds[item.id] = true end
    end
    local updated = Audit.review(reviewStacks, reviewLoose, options, checkpoint)
    if not updated then return nil end
    local result = { checked = {}, problems = {}, joins = {}, unmatched = {}, validCount = 0 }
    for _, reviewed in ipairs(cache.result.checked) do
        if not touches(reviewed.group) and not targetIds[reviewed.group.top.id] then
            result.checked[#result.checked + 1] = reviewed
            if not reviewed.valid then result.problems[#result.problems + 1] = reviewed end
        end
    end
    for _, reviewed in ipairs(updated.checked) do result.checked[#result.checked + 1] = reviewed end
    for _, problem in ipairs(updated.problems) do result.problems[#result.problems + 1] = problem end
    for _, reviewed in ipairs(result.checked) do if reviewed.valid then result.validCount = result.validCount + 1 end end
    for _, join in ipairs(cache.result.joins) do
        if not ids[join.photo.id] and not looseIds[join.photo.id] then result.joins[#result.joins + 1] = join end
    end
    for _, join in ipairs(updated.joins) do result.joins[#result.joins + 1] = join end
    for _, item in ipairs(cache.result.unmatched) do
        if not ids[item.photo.id] and not looseIds[item.photo.id] then result.unmatched[#result.unmatched + 1] = item end
    end
    for _, item in ipairs(updated.unmatched) do result.unmatched[#result.unmatched + 1] = item end
    table.sort(result.problems, function(a,b) return a.group.top.id < b.group.top.id end)
    table.sort(result.joins, function(a,b) return a.photo.id < b.photo.id end)
    table.sort(result.unmatched, function(a,b) return a.photo.id < b.photo.id end)
    return { stacks = stacks, unstacked = loose, unreadable = unreadable, result = result }
end

-- A recommendation keeps its number even when earlier entries leave the queue.
-- New recommendations append; a remaining addition stays at the current target.
local function identity(page)
    return (page.problem and 'break:' or 'add:') .. tostring(page.group.top.id)
end
function M.retainQueue(pages, queue, previous, position)
    queue = queue or { numbers = {}, total = 0 }
    for _, page in ipairs(pages) do
        local key = identity(page)
        if not queue.numbers[key] then queue.total = queue.total + 1; queue.numbers[key] = queue.total end
        page.number, page.total = queue.numbers[key], queue.total
    end
    table.sort(pages, function(a,b) return a.number < b.number end)
    local byKey = {}
    for i, page in ipairs(pages) do byKey[identity(page)] = i; page.total = queue.total end
    if previous and previous[position or 1] then
        local current = byKey[identity(previous[position or 1])]
        if current then return queue, current end
        for i = (position or 1) + 1, #previous do
            local nextPosition = byKey[identity(previous[i])]
            if nextPosition then return queue, nextPosition end
        end
        -- Newly discovered follow-ups precede wrapping to earlier pending items.
        for i, page in ipairs(pages) do
            if page.number > (previous[#previous].total or #previous) then return queue, i end
        end
        for i = 1, (position or 1) - 1 do
            local remaining = byKey[identity(previous[i])]
            if remaining then return queue, remaining end
        end
    end
    return queue, 1
end

-- Organize the analysis by target stack, so all candidate versions can be
-- compared with every existing member without mixing unrelated stacks.
function M.reviewPages(result, unreadable)
    local pages, byTop = {}, {}
    local function add(group, problem)
        local page = { group = group, problem = problem, joins = {}, entries = {} }
        for i, item in ipairs(group.members) do
            page.entries[#page.entries + 1] = { item = item, role = i == 1 and 'Existing stack top' or ('Existing member ' .. i) }
        end
        pages[#pages + 1], byTop[group.top.id] = page, page
        return page
    end
    for _, problem in ipairs(result.problems) do add(problem.group, problem) end
    for _, join in ipairs(result.joins) do
        for _, group in ipairs(join.targets) do
            local page = byTop[group.top.id] or add(group)
            page.joins[#page.joins + 1] = join
            page.entries[#page.entries + 1] = { item = join.photo, role = 'Possible addition', join = join }
        end
    end
    return pages
end

-- Skip signatures track the proposed membership, so a changed target or a
-- remaining candidate after an approval can return as a new recommendation.
function M.pageKey(page)
    local members, candidates = {}, {}
    for _, item in ipairs(page.group.members) do members[#members + 1] = tostring(item.id) end
    for _, join in ipairs(page.joins) do candidates[#candidates + 1] = tostring(join.photo.id) end
    table.sort(members); table.sort(candidates)
    return (page.problem and 'break:' or 'add:') .. table.concat(members, ',') .. '/' .. table.concat(candidates, ',')
end

function M.diagnosis(page)
    if not page then return 'Other', 'No stacks to display.' end
    if page.unreadable then return 'Other', 'Complete stack membership could not be read; no stack action is available.' end
    if page.problem then
        local sizes, included = {}, 0
        for _, subgroup in ipairs(page.problem.subgroups) do
            sizes[#sizes + 1] = tostring(#subgroup.members); included = included + #subgroup.members
        end
        if #sizes == 0 then return 'Recommend Breaking', 'Unstack all ' .. #page.group.members .. ' photos; no compatible subgroup was found.' end
        return 'Recommend Breaking', 'Separate this stack into ' .. #sizes .. ' compatible stacks (' .. table.concat(sizes, ' + ') .. ' photos). '
            .. (#page.group.members - included) .. ' other photos stay unstacked.'
    end
    if #page.joins > 0 then
        for _, join in ipairs(page.joins) do
            if join.ambiguous or join.competing then return 'Recommend Adding', 'Choose one possible addition below. Some candidates need a target choice or conflict with other candidates.' end
        end
        return 'Recommend Adding', 'Add the chosen versions to this stack; keep its current top photo.'
    end
    return 'Other', 'This stack meets the matching rules; no change is recommended.'
end

function M.requestForPage(page, kind, choice)
    if not page or page.unreadable then error('This page has no actionable stack.') end
    if kind == 'break' and page.problem then
        return { kind = kind, group = page.group, subgroups = page.problem.subgroups }
    end
    if kind == 'add' and not page.problem and #page.joins > 0 then
        local candidates = {}
        if choice == -1 then
            for _, join in ipairs(page.joins) do
                if join.ambiguous or join.competing then error('Choose an individual addition when targets or alternatives need review.') end
                candidates[#candidates + 1] = join.photo
            end
        elseif page.joins[choice] then candidates[1] = page.joins[choice].photo end
        if #candidates == 0 then error('Choose a possible addition first.') end
        return { kind = kind, group = page.group, candidates = candidates }
    end
    error('The requested action does not match this diagnosis.')
end

-- Display hints only: no catalog color labels or ratings are written.
function M.cardSummary(item)
    local raw = Logic.isRaw(item)
    local extension = item.path and item.path:match('%.([^./\\]+)$')
    local format = extension and extension:upper() or tostring(item.format or 'unknown')
    local rating = math.max(0, math.min(5, math.floor(tonumber(item.rating) or 0)))
    return {
        raw = raw,
        fileType = (raw and 'RAW' or 'Non-RAW') .. ' · ' .. format,
        stars = rating == 0 and '☆☆☆☆☆ (0/5)' or (string.rep('★', rating) .. string.rep('☆', 5 - rating) .. ' (' .. rating .. '/5)'),
    }
end

-- Predict each resulting family independently. Preserve the real old top,
-- just as the approval helper does; do not mutate the reviewed subgroup plan.
function M.expectedPositions(page, choice)
    local positions = {}
    if not page then return positions end
    local function assign(members, top, prefix)
        local ordered = { top }
        for _, item in ipairs(members) do if item.id ~= top.id then ordered[#ordered + 1] = item end end
        for i, item in ipairs(ordered) do
            local role = i == 1 and 'Top' or (i == #ordered and 'Bottom' or 'Middle')
            positions[item.id] = prefix .. role .. '/' .. i
        end
    end
    if page.problem then
        for _, entry in ipairs(page.entries) do positions[entry.item.id] = 'Expected: Unstacked' end
        for i, subgroup in ipairs(page.problem.subgroups) do
            local top = subgroup.top
            for _, item in ipairs(subgroup.members) do if item.id == page.group.top.id then top = item end end
            assign(subgroup.members, top, 'Expected: Stack ' .. i .. ' · ')
        end
    else
        local members, chosen = {}, {}
        for _, item in ipairs(page.group.members) do members[#members + 1] = item end
        for i, join in ipairs(page.joins) do
            if choice == i or (choice == -1 and not join.ambiguous and not join.competing) then
                members[#members + 1] = join.photo; chosen[join.photo.id] = true
            end
        end
        assign(members, page.group.top, choice == 0 and 'Current: ' or 'Expected: ')
        for _, join in ipairs(page.joins) do
            if not chosen[join.photo.id] then
                positions[join.photo.id] = choice == 0 and 'Expected: Choose addition' or 'Expected: Unstacked (not selected)'
            end
        end
    end
    return positions
end

local function pageDetails(page)
    if page.unreadable then
        return 'UNREADABLE STACK METADATA: incomplete/invalid folder-stack membership metadata. Only the selected photo is shown; the other members could not be read. Not used as a join target.'
    end
    local group, lines = page.group, {}
    if page.problem then
        lines[#lines + 1] = 'RECOMMEND BREAKING'
        for _, issue in ipairs(page.problem.issues) do
            lines[#lines + 1] = 'REASON: ' .. issue.reason .. ': ' .. issue.first.name
                .. (issue.second and (' / ' .. issue.second.name) or '')
        end
        for i, subgroup in ipairs(page.problem.subgroups) do
            local names = {}
            for _, item in ipairs(subgroup.members) do names[#names + 1] = item.name .. ' [ID ' .. tostring(item.id) .. ']' end
            lines[#lines + 1] = 'Compatible subgroup ' .. i .. ': ' .. table.concat(names, ', ')
        end
        lines[#lines + 1] = #page.problem.subgroups > 0
            and 'Members outside those subgroups have no qualifying partner within this stack.'
            or 'No qualifying subgroup found; examine and consider unstacking.'
    else
        lines[#lines + 1] = 'Existing stack meets the matching rules.'
    end
    for _, join in ipairs(page.joins) do
        lines[#lines + 1] = 'POSSIBLE ADDITION: ' .. join.photo.name .. ' matches every existing member.'
        if join.ambiguous then
            local names = {}
            for _, target in ipairs(join.targets) do names[#names + 1] = target.top.name .. ' [ID ' .. tostring(target.top.id) .. ']' end
            lines[#lines + 1] = 'AMBIGUOUS: also appears with other possible targets. Choose one manually: ' .. table.concat(names, '; ')
        end
        if join.competing then
            lines[#lines + 1] = 'ALTERNATIVES: some candidates conflict with each other. Do not join them all together.'
        end
    end
    lines[#lines + 1] = 'TARGET TOP: ' .. group.top.name .. ' [ID ' .. tostring(group.top.id) .. ']'
    lines[#lines + 1] = 'Folder: ' .. group.top.folder
    return table.concat(lines, '\n')
end

local function displayNumber(value)
    return value and string.format('%.6g', value) or 'unknown'
end
local function fileSizeText(bytes)
    if type(bytes) ~= 'number' or bytes ~= bytes or bytes < 0 or bytes == math.huge then return 'unknown' end
    if bytes < 1000 then return string.format('%.0f bytes', bytes) end
    local units, value, unit = { 'KB', 'MB', 'GB', 'TB' }, bytes / 1000, 1
    while value >= 1000 and unit < #units do value, unit = value / 1000, unit + 1 end
    return string.format('%.2f %s', value, units[unit])
end
local function cardMetadata(item)
    local meta, lines = item.capture, {}
    lines[#lines + 1] = 'Pixel dimensions: ' .. tostring(item.displayDimensions or 'unknown')
        .. (item.displayDimensions and item.displayDimensions ~= 'unknown' and ' px' or '')
    lines[#lines + 1] = 'File size: ' .. fileSizeText(item.displayFileSize)
    lines[#lines + 1] = 'Capture: ' .. tostring(item.displayTime or 'unknown')
    if type(item.time) == 'number' then
        local fraction = item.time - math.floor(item.time)
        local text = string.format('%.9f', fraction):gsub('0+$', ''):gsub('%.$', '')
        lines[#lines + 1] = 'Catalog subsecond: ' .. text .. ' s'
    else lines[#lines + 1] = 'Catalog subsecond: unknown' end
    if item.nameKey then lines[#lines + 1] = 'Name identity (zero subsecond): ' .. item.nameKey end
    lines[#lines + 1] = 'Filename time: ' .. (Logic.filenameTimestamp(item) or 'other naming convention')
    lines[#lines + 1] = 'Camera: ' .. (meta.cameraModel or 'unknown')
    local shutter = meta.shutterSpeed and (meta.shutterSpeed < 1
        and ('1/' .. displayNumber(1 / meta.shutterSpeed) .. ' s') or (displayNumber(meta.shutterSpeed) .. ' s')) or 'unknown'
    lines[#lines + 1] = 'Shutter: ' .. shutter .. ' | Aperture: ' .. (meta.aperture and ('f/' .. displayNumber(meta.aperture)) or 'unknown')
    lines[#lines + 1] = 'ISO: ' .. displayNumber(meta.isoSpeedRating) .. ' | Focal: ' .. (meta.focalLength and (displayNumber(meta.focalLength) .. ' mm') or 'unknown')
    lines[#lines + 1] = 'Format: ' .. tostring(item.format or 'unknown') .. ' | Rating: ' .. tostring(item.rating or 0)
    lines[#lines + 1] = 'ID: ' .. tostring(item.id)
    return table.concat(lines, '\n')
end

local function preview(context, pages, summary, actionState, actionNote, notice, position)
    local f, bind, p = LrView.osFactory(), LrView.bind, LrBinding.makePropertyTable(context)
    local rawColor, nonRawColor = LrColor(0.85, 0.12, 0.12), LrColor(0.95, 0.72, 0.05)
    local rawText, nonRawText = rawColor, LrColor(0.55, 0.38, 0.02)
    local rawBackground, nonRawBackground = LrColor(1, 0.93, 0.93), LrColor(1, 0.98, 0.84)
    local reviewWidth, detailWidth, columns, cardWidth = 1160, 1144, 3, 376
    local current, photoPage, perPage = math.min(position or 1, math.max(1, #pages)), 1, 6
    local request, additionChoice = nil, -1
    local choices = {}
    for i, page in ipairs(pages) do
        choices[#choices + 1] = { title = (page.number or i) .. '. ' .. M.diagnosis(page) .. ': ' .. page.group.top.name, value = i }
    end
    local function refresh()
        local page = pages[current]
        p.canPrevious, p.canNext = current > 1, current < #pages
        p.canSkip = page ~= nil
        p.canPreviousPhotos, p.canNextPhotos = false, false
        p.diagnosis, p.operationDescription = M.diagnosis(page)
        local actionAvailable = actionState ~= nil and page ~= nil
            and (actionState.allPhotos or actionState.folder == page.group.top.folder)
        p.canBreak = actionAvailable and page.problem ~= nil
        p.canAdd = actionAvailable and not page.problem and #page.joins > 0 and additionChoice ~= 0
        p.additionVisible = page ~= nil and #page.joins > 0
        local items, automatic = {}, true
        if page then
            for i, join in ipairs(page.joins) do
                items[#items + 1] = { title = join.photo.name, value = i }
                if join.ambiguous or join.competing then automatic = false end
            end
        end
        if #items == 0 then items[1] = { title = 'No possible additions', value = 0 }
        elseif automatic then table.insert(items, 1, { title = 'All ' .. #items .. ' compatible additions', value = -1 })
        else table.insert(items, 1, { title = 'Choose one addition for this target', value = 0 }) end
        p.additionItems = items
        if not page then
            p.heading, p.photoHeading = 'Review complete — no remaining recommendations', ''
            p.operationDescription = 'Close Review to finish. Approved changes remain in the catalog.'
            p.details = notice or 'No stacks in this selection currently need a break or addition.'
        else
            local total = #page.entries
            local first, last = (photoPage - 1) * perPage + 1, math.min(photoPage * perPage, total)
            p.heading = string.format('Recommendation %d of %d — %s', page.number or current, page.total or #pages, p.diagnosis)
            p.photoHeading = string.format('Photos %d–%d of %d', first, last, total)
            p.details = pageDetails(page)
            p.canPreviousPhotos, p.canNextPhotos = photoPage > 1, last < total
        end
        local expected = M.expectedPositions(page, additionChoice)
        for slot = 1, perPage do
            local entry = page and page.entries[(photoPage - 1) * perPage + slot]
            local key = 'card' .. slot
            p[key .. 'Visible'] = entry ~= nil
            p[key .. 'Photo'] = entry and entry.item.photo or (page and page.entries[1].item.photo)
            p[key .. 'Role'] = entry and entry.role or ''
            p[key .. 'Name'] = entry and entry.item.name or ''
            p[key .. 'Metadata'] = entry and cardMetadata(entry.item) or ''
            local badge = entry and M.cardSummary(entry.item)
            p[key .. 'FileType'] = badge and badge.fileType or ''
            p[key .. 'Stars'] = badge and badge.stars or ''
            p[key .. 'Position'] = entry and expected[entry.item.id] or ''
            p[key .. 'Color'] = badge and badge.raw and rawColor or nonRawColor
            p[key .. 'TextColor'] = badge and badge.raw and rawText or nonRawText
            p[key .. 'Background'] = badge and badge.raw and rawBackground or nonRawBackground
        end
    end
    local function chooseDefault()
        additionChoice = -1
        local page = pages[current]
        if not page or #page.joins == 0 then additionChoice = 0
        else for _, join in ipairs(page.joins) do if join.ambiguous or join.competing then additionChoice = 0 end end end
        p.additionChoice = additionChoice
    end
    p.stackChoice = current
    p:addObserver('stackChoice', function(_, _, value)
        if pages[value] then current, photoPage = value, 1; chooseDefault(); refresh() end
    end)
    p:addObserver('additionChoice', function(_, _, value) additionChoice = value; refresh() end)
    chooseDefault(); refresh()
    local contents = { bind_to_object = p, spacing = 6,
        f:static_text { title = summary, width = reviewWidth, height_in_lines = 1 },
        f:row { spacing = f:control_spacing(),
            f:push_button { title = 'Previous Stack', enabled = bind 'canPrevious', action = function() if current > 1 then p.stackChoice = current - 1 end end },
            f:popup_menu { items = choices, value = bind 'stackChoice', width = 844, enabled = #pages > 0 },
            f:push_button { title = 'Next Stack', enabled = bind 'canNext', action = function() if current < #pages then p.stackChoice = current + 1 end end },
        },
        f:static_text { title = bind 'heading', width = reviewWidth, font = '<system/bold>' },
        f:static_text { title = bind 'operationDescription', width = reviewWidth, height_in_lines = 2 },
        f:row { spacing = f:control_spacing(),
            f:push_button { title = 'Approve Breaking', enabled = bind 'canBreak', action = function(button)
                if p.canBreak then request = M.requestForPage(pages[current], 'break'); LrDialogs.stopModalWithResult(button, 'applyStackAction') end
            end },
            f:popup_menu { items = bind 'additionItems', value = bind 'additionChoice', visible = bind 'additionVisible', width = 410 },
            f:push_button { title = 'Approve Adding', enabled = bind 'canAdd', action = function(button)
                if p.canAdd then request = M.requestForPage(pages[current], 'add', additionChoice); LrDialogs.stopModalWithResult(button, 'applyStackAction') end
            end },
            f:push_button { title = 'Skip Stack', enabled = bind 'canSkip', action = function(button)
                if p.canSkip then request = { kind = 'skip', key = M.pageKey(pages[current]) }; LrDialogs.stopModalWithResult(button, 'applyStackAction') end
            end },
        },
        f:scrolled_view { width = reviewWidth, height = 80, horizontal_scroller = false,
            f:column { spacing = 4,
                f:static_text { title = notice or '', visible = notice ~= nil, width = detailWidth, height_in_lines = -1 },
                f:static_text { title = bind 'details', width = detailWidth, height_in_lines = -1 },
            },
        },
    }
    if #pages > 0 then
        local grid = { spacing = 6 }
        for row = 1, math.ceil(perPage / columns) do
            local cards = { spacing = 8 }
            for column = 1, math.min(columns, perPage - (row - 1) * columns) do
                local key = 'card' .. ((row - 1) * columns + column)
                cards[#cards + 1] = f:column { visible = bind(key .. 'Visible'), width = cardWidth, spacing = 2,
                    f:static_text { title = bind(key .. 'Role'), width = cardWidth },
                    f:row { spacing = 4,
                        f:static_text { title = bind(key .. 'FileType'), width = cardWidth - 130, font = '<system/bold>', text_color = bind(key .. 'TextColor') },
                        f:static_text { title = bind(key .. 'Stars'), width = 126, alignment = 'right', font = '<system/bold>' },
                    },
                    f:static_text { title = bind(key .. 'Position'), width = cardWidth, font = '<system/bold>' },
                    f:catalog_photo { photo = bind(key .. 'Photo'), visible = bind(key .. 'Visible'), width = cardWidth - 6, height = 200,
                        frame_width = 3, frame_color = bind(key .. 'Color'), background_color = bind(key .. 'Background') },
                    f:static_text { title = bind(key .. 'Name'), width = cardWidth, height_in_lines = 2, tooltip = bind(key .. 'Name') },
                    f:scrolled_view { width = cardWidth, height = 80, horizontal_scroller = false, visible = bind(key .. 'Visible'),
                        f:static_text { title = bind(key .. 'Metadata'), width = cardWidth - 16, height_in_lines = -1 },
                    },
                }
            end
            grid[#grid + 1] = f:row(cards)
        end
        contents[#contents + 1] = f:scrolled_view { width = reviewWidth, height = 440, horizontal_scroller = false, f:column(grid) }
        contents[#contents + 1] = f:row { spacing = f:control_spacing(),
            f:push_button { title = 'Previous Photos', enabled = bind 'canPreviousPhotos', action = function() if photoPage > 1 then photoPage = photoPage - 1; refresh() end end },
            f:static_text { title = bind 'photoHeading', width = 844, alignment = 'center' },
            f:push_button { title = 'Next Photos', enabled = bind 'canNextPhotos', action = function() local page = pages[current]; if page and photoPage * perPage < #page.entries then photoPage = photoPage + 1; refresh() end end },
        }
    end
    contents[#contents + 1] = f:static_text { title = actionNote or 'Positions preview the proposed order; Lightroom may reorder below Top. Approve acts now; Skip defers.', width = reviewWidth, height_in_lines = 1 }
    local answer = LrDialogs.presentModalDialog { title = 'Stack Helper: stack review', actionVerb = 'Close Review', cancelVerb = 'Close', contents = f:column(contents) }
    return answer == 'applyStackAction' and request or nil, current
end

local function ensureGroup(group, helpers)
    if not helpers.verified(group) then error('A reviewed stack changed after preview. Run the review again.') end
    for _, item in ipairs(group.members) do
        if LrPathUtils.parent(item.photo:getRawMetadata('path')) ~= item.folder then error('A reviewed photo moved after preview. Run the review again.') end
        helpers.ensureCaptureUnchanged(item)
        if item.photo:getRawMetadata('fileFormat') ~= item.format
            or (item.photo:getRawMetadata('isVirtualCopy') or false) ~= (item.virtual or false) then
            error('A reviewed photo type changed after preview. Run the review again.')
        end
    end
end
local function ensureCandidate(item, helpers)
    if item.photo:getRawMetadata('isInStackInFolder') then error('A join candidate was stacked after preview. Run the review again.') end
    if LrPathUtils.parent(item.photo:getRawMetadata('path')) ~= item.folder then error('A join candidate moved after preview. Run the review again.') end
    helpers.ensureCaptureUnchanged(item)
    if item.photo:getRawMetadata('fileFormat') ~= item.format
        or (item.photo:getRawMetadata('isVirtualCopy') or false) ~= (item.virtual or false) then
        error('A join candidate type changed after preview. Run the review again.')
    end
end
local function validateRequest(request, helpers, options)
    ensureGroup(request.group, helpers)
    if request.kind == 'add' then
        for _, item in ipairs(request.candidates) do ensureCandidate(item, helpers) end
        local checked = Audit.review({ request.group }, request.candidates, options)
        if checked.validCount ~= 1 or #checked.joins ~= #request.candidates then error('The chosen additions no longer match every stack member.') end
        for _, join in ipairs(checked.joins) do if join.competing then error('The chosen additions conflict with each other. Choose one at a time.') end end
    elseif request.kind ~= 'break' then error('Unknown review action.') end
end

function M.run(context, catalog, helpers)
    local options = settings(context)
    if not options then return end
    local actionState, actionNote = helpers.reviewActionState(catalog)
    local universe, position, notice, result, unreadable, cache, queue, previous
    local skipped, approved, skipCount, needsScan = {}, 0, 0, true
    while true do
        if needsScan then
            local progress = LrProgressScope { title = 'Stack Helper: reviewing selection', functionContext = context }
            local stacks, unstacked
            stacks, unstacked, unreadable = collect(catalog, helpers, progress, universe)
            if not stacks then progress:done(); return end
            if not universe then
                universe = {}
                local seen = {}
                local function include(item)
                    if not seen[item.id] then universe[#universe + 1] = item.photo; seen[item.id] = true end
                end
                for _, group in ipairs(stacks) do for _, item in ipairs(group.members) do include(item) end end
                for _, item in ipairs(unstacked) do include(item) end
                for _, item in ipairs(unreadable) do include(item) end
            end
            result = Audit.review(stacks, unstacked, options, function()
                if progress:isCanceled() then return false end
                LrTasks.yield()
                return not progress:isCanceled()
            end)
            progress:done()
            if not result then return end
            cache = { stacks = stacks, unstacked = unstacked, unreadable = unreadable, result = result }
        end
        local pages, breaks, additions = {}, 0, 0
        for _, page in ipairs(M.reviewPages(result)) do
            if not skipped[M.pageKey(page)] then
                pages[#pages + 1] = page
                if page.problem then breaks = breaks + 1 else additions = additions + 1 end
            end
        end
        queue, position = M.retainQueue(pages, queue, previous, position)
        previous = pages
        local summary = string.format('Remaining: %d to break, %d to add to (%d stacks). Approved: %d. Skipped: %d.%s',
            breaks, additions, #pages, approved, skipCount, #unreadable > 0 and (' Unreadable: ' .. #unreadable .. '.') or '')
        local request
        request, position = preview(context, pages, summary, actionState, actionNote, notice, position)
        if not request then return end
        if request.kind == 'skip' then
            skipped[request.key], skipCount, needsScan = true, skipCount + 1, false
            notice = 'Stack skipped for this run.'
        else
            needsScan = true
            local actionProgress = LrProgressScope { title = request.kind == 'break' and 'Stack Helper: breaking reviewed stack' or 'Stack Helper: adding reviewed versions', functionContext = context }
            local ok, completed = LrTasks.pcall(function()
                validateRequest(request, helpers, options)
                return helpers.performReviewAction(catalog, request, actionState, actionProgress, function() validateRequest(request, helpers, options) end)
            end)
            actionProgress:done()
            if not ok then
                LrDialogs.message('Stack Helper: review action stopped', tostring(completed) .. '\n\nCompleted changes remain in the catalog. Lightroom Undo can reverse individual actions. The review will refresh from the current catalog.', 'critical')
                notice = 'Action stopped. Review refreshed; inspect the current state before another approval.'
            elseif completed then
                approved = approved + 1
                local changed, photos = {}, {}
                for _, item in ipairs(request.group.members) do changed[#changed + 1] = item; photos[#photos + 1] = item.photo end
                for _, item in ipairs(request.candidates or {}) do changed[#changed + 1] = item; photos[#photos + 1] = item.photo end
                local refreshProgress = LrProgressScope { title = 'Stack Helper: updating affected recommendations', functionContext = context }
                local refreshed, nextCache = LrTasks.pcall(function()
                    local stacks, loose, unknown = collect(catalog, helpers, refreshProgress, photos)
                    if not stacks then return nil end
                    return M.updateAnalysis(cache, { stacks = stacks, unstacked = loose, unreadable = unknown }, changed, options, function()
                        if refreshProgress:isCanceled() then return false end
                        LrTasks.yield()
                        return not refreshProgress:isCanceled()
                    end)
                end)
                refreshProgress:done()
                if refreshed and not nextCache then return end
                if refreshed then
                    cache, result, unreadable, needsScan = nextCache, nextCache.result, nextCache.unreadable, false
                end
                notice = request.kind == 'break' and 'Completed: separated the approved stack and kept compatible version groups together.'
                    or ('Completed: added ' .. #request.candidates .. ' photo(s); the stack top was preserved.')
                notice = notice .. ' Your review position and recommendation numbers were retained.'
            else notice = 'Action canceled. Completed changes remain in the catalog.' end
        end
    end
end

return M

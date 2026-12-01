local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrBinding = import 'LrBinding'
local LrDialogs = import 'LrDialogs'
local LrFunctionContext = import 'LrFunctionContext'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrPrefs = import 'LrPrefs'
local LrProgressScope = import 'LrProgressScope'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Logic = require 'PairLogic'
local M = {}
local running = false

local function same(a, b)
    return a and b and a.localIdentifier == b.localIdentifier
end

local function captureMetadata(photo)
    return Logic.captureMetadata {
        cameraModel = photo:getFormattedMetadata('cameraModel'),
        cameraSerialNumber = photo:getFormattedMetadata('cameraSerialNumber'),
        shutterSpeed = photo:getRawMetadata('shutterSpeed'),
        aperture = photo:getRawMetadata('aperture'),
        isoSpeedRating = photo:getRawMetadata('isoSpeedRating'),
        focalLength = photo:getRawMetadata('focalLength'),
    }
end

local function record(photo)
    local path = photo:getRawMetadata('path')
    return {
        photo = photo, id = photo.localIdentifier, path = path,
        name = LrPathUtils.leafName(path), folder = LrPathUtils.parent(path),
        time = photo:getRawMetadata('dateTimeOriginal'),
        format = photo:getRawMetadata('fileFormat'),
        rating = photo:getRawMetadata('rating') or 0,
        pick = photo:getRawMetadata('pickStatus') or 0,
        virtual = photo:getRawMetadata('isVirtualCopy'),
        stacked = photo:getRawMetadata('isInStackInFolder'),
        capture = captureMetadata(photo),
        filenameTime = Logic.filenameTimestamp { path = path },
    }
end

local function selectedPhotos(catalog)
    -- getTargetPhotos() returns the whole filmstrip if nothing is selected.
    if not catalog:getTargetPhoto() then return {} end
    return catalog:getTargetPhotos()
end

local function stackMembers(photo)
    if not photo:getRawMetadata('isInStackInFolder') then return nil end
    local members = photo:getRawMetadata('stackInFolderMembers') or {}
    if #members < 2 then return nil end
    local ordered, seen = {}, {}
    for _, member in ipairs(members) do
        local position = member:getRawMetadata('stackPositionInFolder')
        if type(position) ~= 'number' or position ~= math.floor(position)
            or position < 1 or position > #members or ordered[position]
            or seen[member.localIdentifier] then return nil end
        ordered[position] = member
        seen[member.localIdentifier] = true
    end
    return ordered
end

local function groupPhotos(group)
    local photos = {}
    for _, item in ipairs(group.members) do photos[#photos + 1] = item.photo end
    return photos
end

local function verified(group)
    local members = stackMembers(group.top.photo)
    if not members or #members ~= #group.members or not same(members[1], group.top.photo) then return false end
    local expected = {}
    for _, item in ipairs(group.members) do expected[item.id] = true end
    for _, member in ipairs(members) do
        if not expected[member.localIdentifier] then return false end
        expected[member.localIdentifier] = nil
    end
    return true
end

local function settings(context, mode)
    local prefs = LrPrefs.prefsForPlugin()
    local p = LrBinding.makePropertyTable(context)
    p.higherRated = prefs.higherRated ~= false
    p.prefer = prefs.prefer or 'raw'
    -- Start the expanded timestamp-group workflow with exact matching.
    p.precision = prefs.groupPrecision or 'exact'
    p.ratingMode = mode == 'rate' and (prefs.existingRatingMode or 'match') or (prefs.ratingMode or 'keep')
    p.fixedRating = prefs.fixedRating or 1
    local f, bind = LrView.osFactory(), LrView.bind
    local rows = { bind_to_object = p, spacing = f:control_spacing() }
    local function label(title) return f:static_text { title = title, width = 175 } end
    local function popup(key, items)
        return f:popup_menu { value = bind(key), items = items, width = 280 }
    end
    rows[#rows + 1] = f:static_text {
        title = mode == 'stack' and 'Find versions using matching timestamps, camera identity, and capture settings. Run directly in All Photographs or one folder.'
            or 'Update every photo below the top in each selected folder stack.',
        width = 500, height_in_lines = 2,
    }
    if mode == 'stack' then
        rows[#rows + 1] = f:checkbox { title = 'Put the highest-rated photo on top', value = bind 'higherRated' }
        rows[#rows + 1] = f:row { label('Otherwise / when tied:'), popup('prefer', {
            { title = 'RAW on top (includes DNG)', value = 'raw' },
            { title = 'Non-RAW on top', value = 'nonraw' },
        }) }
        rows[#rows + 1] = f:row { label('Timestamp matching:'), popup('precision', {
            { title = 'Exact capture timestamp', value = 'exact' },
            { title = 'Same whole second', value = 'second' },
        }) }
    end
    if mode == 'stack' then
        rows[#rows + 1] = f:static_text {
            title = 'Requires the same camera model and at least 3 matching settings: shutter speed, aperture, ISO, focal length. Known camera serials and other present settings must agree. Missing metadata does not count as a match. When both filenames start with your date/time/4-digit subsecond pattern, those values must also agree.',
            width = 500, height_in_lines = 5,
        }
    end
    local ratingItems = {
        { title = 'Match the top photo', value = 'match' },
        { title = 'Set to a specific rating', value = 'fixed' },
    }
    if mode == 'stack' then table.insert(ratingItems, 1, { title = 'Leave unchanged', value = 'keep' }) end
    rows[#rows + 1] = f:row { label('Photos below top:'), popup('ratingMode', ratingItems) }
    local stars = { { title = '0 stars (unrated)', value = 0 } }
    for i = 1, 5 do stars[#stars + 1] = { title = i .. (i == 1 and ' star' or ' stars'), value = i } end
    rows[#rows + 1] = f:row { label('Specific rating:'), popup('fixedRating', stars) }
    rows[#rows + 1] = f:static_text {
        title = mode == 'stack'
            and 'Groups of two or more matching versions become stacks. Lightroom requires members of each stack to share a folder, even in All Photographs. Stacking requires macOS, English menus, and Accessibility permission. Existing stacks are skipped.'
            or 'Selecting any member includes its entire folder stack, even if hidden or unselected. Every photo below the top is included. The top rating is never changed.',
        width = 500, height_in_lines = 4,
    }
    if LrDialogs.presentModalDialog {
        title = 'Stack Helper', contents = f:column(rows), actionVerb = 'Preview',
    } ~= 'ok' then return nil end
    for _, key in ipairs { 'higherRated', 'prefer', 'fixedRating' } do prefs[key] = p[key] end
    if mode == 'stack' then prefs.groupPrecision = p.precision end
    if mode == 'rate' then prefs.existingRatingMode = p.ratingMode else prefs.ratingMode = p.ratingMode end
    return { higherRated = p.higherRated, prefer = p.prefer, precision = p.precision,
        ratingMode = p.ratingMode, fixedRating = p.fixedRating }
end

local function activeSource(catalog)
    local sources = catalog:getActiveSources() or {}
    return #sources == 1 and sources[1] or nil
end

local function folderPath(source)
    -- Built-in sources (All Photographs, Previous Import, etc.) are strings,
    -- not SDK objects. Check the value and method before invoking it.
    local object = type(source) == 'table' or type(source) == 'userdata'
    if not object or type(source.type) ~= 'function' or source:type() ~= 'LrFolder'
        or type(source.getPath) ~= 'function' then
        return nil
    end
    return source:getPath()
end

local function sourceState(catalog)
    local source = activeSource(catalog)
    if type(source) == 'string' and source == catalog.kAllPhotos then
        return { allPhotos = true }
    end
    local folder = folderPath(source)
    if not folder then
        error('Select All Photographs or one folder in the Folders panel, then select the photos and run Stack Helper again. Collections and Previous Import are not supported for stacking.')
    end
    return { folder = folder }
end

local function sourceMatches(catalog, state)
    local source = activeSource(catalog)
    if state.folder then return folderPath(source) == state.folder end
    return type(source) == 'string' and source == catalog.kAllPhotos
end

local function ensureSource(catalog, state)
    if not sourceMatches(catalog, state) then error('The active source changed; stopping. Run Stack Helper again to review your selection.') end
end

local function collect(catalog, mode, options, progress)
    local photos = selectedPhotos(catalog)
    if #photos == 0 then error('Select the photos to process first.') end
    local result, seen = {}, {}
    if mode == 'stack' then
        local state = sourceState(catalog)
        for i, photo in ipairs(photos) do
            if progress:isCanceled() then return nil end
            local item = record(photo)
            if not state.allPhotos and item.folder ~= state.folder then error('Select photos from this folder only; exclude subfolder photos, or use All Photographs.') end
            result[#result + 1] = item
            progress:setPortionComplete(i, #photos)
            if i % 100 == 0 then LrTasks.yield() end
        end
        local plan, stats = Logic.plan(result, options, function()
            if progress:isCanceled() then return false end
            LrTasks.yield()
            return not progress:isCanceled()
        end)
        if not plan then return nil end
        local included = 0
        for _, group in ipairs(plan) do included = included + #group.members end
        return plan, string.format(
            '%d selected photos; %d stacks containing %d photos. Matching: %s + camera/capture settings and structured filename check. Skipped: %d unmatched photos, %d insufficient capture metadata, %d conflicting capture metadata or filename timestamps, %d ambiguous metadata matches, %d already-stacked timestamp groups, %d missing timestamps, %d videos/virtual copies.',
            #photos, #plan, included, options.precision == 'second' and 'same whole second' or 'exact timestamp',
            stats.single, stats.insufficient, stats.conflict, stats.ambiguous, stats.stacked, stats.missingTime, stats.unsupported), state, stats.details
    end
    for i, photo in ipairs(photos) do
        if progress:isCanceled() then return nil end
        local members = stackMembers(photo)
        if members and not seen[members[1].localIdentifier] then
            local group = { members = {} }
            for _, member in ipairs(members) do group.members[#group.members + 1] = record(member) end
            group.top = group.members[1]
            result[#result + 1] = group
            seen[group.top.id] = true
        end
        progress:setPortionComplete(i, #photos)
        if i % 100 == 0 then LrTasks.yield() end
    end
    table.sort(result, function(a, b) return a.top.id < b.top.id end)
    return result, 'Existing folder stacks with two or more photos are included; timestamps are not checked. Selecting any member includes every photo below the top. Duplicate selections are counted once.'
end

local function captureDescription(item)
    local meta = item.capture
    return string.format('Camera: %s; serial: %s; shutter: %s s; aperture: %s; ISO: %s; focal: %s mm; filename time: %s',
        meta.cameraModel or 'unknown', meta.cameraSerialNumber or 'unknown',
        meta.shutterSpeed and string.format('%.6g', meta.shutterSpeed) or 'unknown',
        meta.aperture and string.format('%.6g', meta.aperture) or 'unknown',
        meta.isoSpeedRating and tostring(meta.isoSpeedRating) or 'unknown',
        meta.focalLength and string.format('%.6g', meta.focalLength) or 'unknown',
        Logic.filenameTimestamp(item) or 'not in this naming convention')
end

local function preview(plan, summary, options, mode, skipped)
    local lines = {}
    for i, group in ipairs(plan) do
        local rating = Logic.lowerRating(group.top.rating, options.ratingMode, options.fixedRating)
        lines[#lines + 1] = string.format('%d. %d photos. TOP: %s [%d stars]',
            i, #group.members, group.top.name, group.top.rating)
        if mode == 'stack' then lines[#lines + 1] = '    ' .. captureDescription(group.top) end
        for j = 2, #group.members do
            local item = group.members[j]
            lines[#lines + 1] = string.format('    BELOW TOP: %s [%d stars%s]',
                item.name, item.rating, rating ~= nil and (' -> ' .. rating .. ' stars') or ', unchanged')
            if mode == 'stack' then lines[#lines + 1] = '        ' .. captureDescription(item) end
        end
        if mode == 'stack' then
            lines[#lines + 1] = '    MATCH: timestamp + camera model + at least 3 shared capture settings; no conflicting values; structured filename timestamps agree when both present'
            if group.multipleRaw then
                lines[#lines + 1] = '    REVIEW: multiple RAW files; matching metadata cannot distinguish all burst frames.'
            end
            lines[#lines + 1] = '    FOLDER: ' .. group.top.folder
        end
        lines[#lines + 1] = ''
    end
    if skipped and #skipped > 0 then
        lines[#lines + 1] = 'SKIPPED METADATA / UNMATCHED PROFILES:'
        for i = 1, math.min(#skipped, 50) do
            local entry = skipped[i]
            lines[#lines + 1] = '    ' .. entry.photo.name .. ': ' .. entry.reason
            lines[#lines + 1] = '        ' .. captureDescription(entry.photo)
        end
        if #skipped > 50 then lines[#lines + 1] = string.format('    ... %d more (see counts above)', #skipped - 50) end
    end
    local f = LrView.osFactory()
    return LrDialogs.presentModalDialog {
        title = string.format('Stack Helper: %d stacks', #plan),
        actionVerb = mode == 'stack' and 'Stack Photos' or 'Apply Ratings',
        contents = f:column {
            spacing = f:control_spacing(),
            f:static_text { title = summary, width = 620, height_in_lines = 6 },
            f:edit_field { value = table.concat(lines, '\n'), width = 620, height_in_lines = 18, enabled = false },
            f:static_text { title = mode == 'stack'
                and 'Matched versions are stacked directly in the current view. Review the capture metadata; burst frames can share it. Keep Lightroom in front and do not change selection. Cancel using the progress indicator.'
                or 'Every photo below the top will use the selected rating policy. The top rating is preserved. Review all members above before applying.',
                width = 620, height_in_lines = 3 },
        },
    } == 'ok'
end

local function quoteShell(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function selectionMatches(catalog, group)
    local selection = selectedPhotos(catalog)
    if #selection ~= #group.members or not same(catalog:getTargetPhoto(), group.top.photo) then return false end
    local expected = {}
    for _, item in ipairs(group.members) do expected[item.id] = true end
    for _, photo in ipairs(selection) do
        if not expected[photo.localIdentifier] then return false end
        expected[photo.localIdentifier] = nil
    end
    return true
end

local function selectionFailure(catalog, group)
    local function describe(photo)
        if not photo then return 'none' end
        local path = photo:getRawMetadata('path')
        return (path and LrPathUtils.leafName(path) or 'unknown photo')
            .. ' [ID ' .. tostring(photo.localIdentifier) .. ']'
    end
    local selection, names = selectedPhotos(catalog), {}
    for i = 1, math.min(#selection, 5) do names[#names + 1] = describe(selection[i]) end
    if #selection > 5 then names[#names + 1] = '...' end
    local intended = {}
    for i = 2, math.min(#group.members, 21) do intended[#intended + 1] = describe(group.members[i].photo) end
    if #group.members > 21 then intended[#intended + 1] = '...' end
    error(string.format(
        'Lightroom did not select the expected group after waiting up to 5 seconds. No stacking command was sent for this group.\n\nExpected: %d photos\nExpected TOP: %s\nExpected BELOW TOP: %s\nFolder: %s\nObserved: %d selected photos; active: %s\nSelected: %s\n\nClear Library and filmstrip filters, then retry. If it still fails, share these details.',
        #group.members, describe(group.top.photo), table.concat(intended, ', '), group.top.folder,
        #selection, describe(catalog:getTargetPhoto()), #names > 0 and table.concat(names, ', ') or 'none'))
end

local function selectGroup(catalog, group, state, progress)
    local photos = groupPhotos(group)
    for tick = 1, 50 do
        ensureSource(catalog, state)
        if progress:isCanceled() then return false end
        if (tick - 1) % 5 == 0 then
            -- Include the active photo in the full selection list as well.
            catalog:setSelectedPhotos(group.top.photo, photos)
        end
        LrTasks.sleep(0.1)
        ensureSource(catalog, state)
        if progress:isCanceled() then return false end
        if selectionMatches(catalog, group) then return true end
    end
    selectionFailure(catalog, group)
end

local function ensureCaptureUnchanged(item)
    if Logic.filenameTimestamp { path = item.photo:getRawMetadata('path') } ~= item.filenameTime then
        error('A filename capture timestamp changed after preview. Run Stack Helper again.')
    end
    if item.photo:getRawMetadata('dateTimeOriginal') ~= item.time then
        error('A capture timestamp changed after preview. Run Stack Helper again.')
    end
    local current = captureMetadata(item.photo)
    for _, key in ipairs(Logic.captureFields) do
        if current[key] ~= item.capture[key] then
            error('Capture metadata changed after preview (' .. key .. '). Run Stack Helper again.')
        end
    end
end

local function ensureGroupUnchanged(group)
    for _, item in ipairs(group.members) do
        if item.folder ~= group.top.folder then error('The planned stack spans different folders; stopping.') end
        if LrPathUtils.parent(item.photo:getRawMetadata('path')) ~= item.folder then
            error('A photo moved to a different folder after preview. Run Stack Helper again.')
        end
        if item.photo:getRawMetadata('isInStackInFolder') then
            error('A planned photo was added to a stack after preview; stopping.')
        end
        if (item.photo:getRawMetadata('rating') or 0) ~= item.rating then
            error('A rating changed after preview. Run Stack Helper again.')
        end
        ensureCaptureUnchanged(item)
    end
end

-- Capture the native error instead of replacing every failure with permission
-- guidance. Only read-only readiness probes are retried; clicks never are.
local function runMenuScript(command, checkOnly)
    local outputPath = LrFileUtils.chooseUniqueFileName(LrPathUtils.child(
        LrPathUtils.getStandardFilePath('temp'), 'PairStack-native-command.log'))
    local script = LrPathUtils.child(_PLUGIN.path, 'StackMenu.applescript')
    local shell = '/usr/bin/osascript ' .. quoteShell(script) .. ' > ' .. quoteShell(outputPath)
        .. ' 2>&1 ' .. quoteShell(command) .. (checkOnly and " 'check'" or '')
    local ok, status = LrTasks.pcall(function() return LrTasks.execute(shell) end)
    local readOK, details = LrTasks.pcall(function() return LrFileUtils.readFile(outputPath) end)
    LrTasks.pcall(function() LrFileUtils.delete(outputPath) end)
    if not ok then error(status) end
    details = readOK and type(details) == 'string' and details:match('^%s*(.-)%s*$') or ''
    return status, details
end
local function runNativeCommand(catalog, group, state, progress, command, validate, waitForMenu)
    local function guard()
        ensureSource(catalog, state)
        if progress:isCanceled() then return false end
        validate()
        if not selectionMatches(catalog, group) then selectionFailure(catalog, group) end
        ensureSource(catalog, state)
        return true
    end
    local function failed(status, details, probe)
        local names = {}
        for _, item in ipairs(group.members) do names[#names + 1] = item.name .. ' [ID ' .. tostring(item.id) .. ']' end
        error('Lightroom could not run ' .. command .. '. '
            .. (probe and 'No stacking command was sent because its menu was not ready.' or 'The native helper returned an error; inspect this group before retrying.')
            .. '\n\nNative error (exit ' .. tostring(status) .. '): ' .. (details ~= '' and details or 'No error text was returned.')
            .. '\nPhotos: ' .. table.concat(names, ', ') .. '\nFolder: ' .. group.top.folder
            .. '\n\nKeep Lightroom foreground. Permission or menu-language problems, if present, are identified in the native error above. No rating was changed for this group.')
    end
    if waitForMenu then
        for tick = 1, 21 do
            if not guard() then return false end
            local status, details = runMenuScript(command, true)
            if status == 0 then break end
            -- Disabled/missing menus can briefly lag behind stack metadata.
            -- Permission, foreground, and other errors stop immediately.
            if not details:find('PAIR_STACK_NOT_READY:', 1, true) or tick == 21 then failed(status, details, true) end
            LrTasks.sleep(0.1)
        end
    end
    if not guard() then return false end
    local status, details = runMenuScript(command, false)
    if status ~= 0 then failed(status, details, false) end
    return true
end

local function stack(catalog, group, state, progress, waitForMenu)
    ensureSource(catalog, state)
    if not state.allPhotos and state.folder ~= group.top.folder then error('The group is outside the selected folder; stopping.') end
    ensureGroupUnchanged(group)
    if not selectGroup(catalog, group, state, progress) then return false end
    -- Selection retries yield to Lightroom; recheck the reviewed group afterward.
    ensureGroupUnchanged(group)
    if not selectionMatches(catalog, group) then selectionFailure(catalog, group) end
    ensureSource(catalog, state)
    if not runNativeCommand(catalog, group, state, progress, 'Group into Stack',
        function() ensureGroupUnchanged(group) end, waitForMenu) then return false end
    for _ = 1, 30 do
        ensureSource(catalog, state)
        if verified(group) then return true end
        LrTasks.sleep(0.1)
    end
    error('Lightroom did not report the expected complete stack with the chosen top. Processing stopped before rating this group. Inspect the current selection before retrying.')
end

-- Review actions run after the modal preview closes, so Lightroom's native
-- Library commands can act on a checked selection.
local function nativeReviewCommand(catalog, group, state, progress, command, validate, complete, selectionGroup)
    selectionGroup = selectionGroup or group
    ensureSource(catalog, state)
    if not state.allPhotos and state.folder ~= group.top.folder then error('The reviewed stack is outside the selected folder.') end
    validate()
    if not selectGroup(catalog, selectionGroup, state, progress) then return false end
    validate() -- selection retries can yield; never act on stale membership.
    if not selectionMatches(catalog, selectionGroup) then selectionFailure(catalog, selectionGroup) end
    ensureSource(catalog, state)
    if not runNativeCommand(catalog, selectionGroup, state, progress, command, validate, true) then return false end
    for _ = 1, 30 do
        ensureSource(catalog, state)
        if complete() then return true end
        LrTasks.sleep(0.1)
    end
    error('Lightroom did not verify the expected result of ' .. command .. '. Completed changes remain; inspect the stack before retrying.')
end

local function reviewActionState(catalog)
    if not MAC_ENV then return nil, 'Immediate stack actions require macOS. Thumbnail review remains available.' end
    local ok, state = LrTasks.pcall(function() return sourceState(catalog) end)
    if not ok then return nil, 'Immediate stack actions require All Photographs or one folder. Reopen the review from that view.' end
    return state
end

local function performReviewAction(catalog, request, state, progress, validate)
    if not MAC_ENV or not state then error('Immediate stack actions require macOS and All Photographs or one folder.') end
    ensureSource(catalog, state)
    validate()
    LrApplicationView.switchToModule('library')
    LrApplicationView.showView('grid')
    LrTasks.sleep(0.3)
    validate()
    local group = request.group
    if request.kind == 'add' then
        local combined = { top = group.top, members = {} }
        for _, item in ipairs(group.members) do combined.members[#combined.members + 1] = item end
        for _, item in ipairs(request.candidates) do combined.members[#combined.members + 1] = item end
        -- Lightroom accepts the existing top plus the unstacked additions,
        -- even when the existing members are hidden in a collapsed stack.
        local selection = { top = group.top, members = { group.top } }
        for _, item in ipairs(request.candidates) do selection.members[#selection.members + 1] = item end
        if not nativeReviewCommand(catalog, combined, state, progress, 'Group into Stack', validate,
            function() return verified(combined) end, selection) then return false end
        return true
    elseif request.kind == 'break' then
        if not nativeReviewCommand(catalog, group, state, progress, 'Unstack', validate, function()
            for _, item in ipairs(group.members) do if item.photo:getRawMetadata('isInStackInFolder') then return false end end
            return true
        end, { top = group.top, members = { group.top } }) then return false end
        local created, assigned = {}, {}
        local function verifyRemainder()
            for _, made in ipairs(created) do if not verified(made) then error('A newly separated stack changed; stopping the remaining regrouping.') end end
            for _, item in ipairs(group.members) do
                ensureCaptureUnchanged(item)
                if LrPathUtils.parent(item.photo:getRawMetadata('path')) ~= item.folder
                    or item.photo:getRawMetadata('fileFormat') ~= item.format
                    or (item.photo:getRawMetadata('isVirtualCopy') or false) ~= (item.virtual or false) then
                    error('A reviewed photo moved or changed type; stopping the remaining regrouping.')
                end
                if not assigned[item.id] and item.photo:getRawMetadata('isInStackInFolder') then
                    error('An unstacked reviewed member was added to another stack; stopping the remaining regrouping.')
                end
            end
        end
        for _, subgroup in ipairs(request.subgroups) do
            if progress:isCanceled() then return false end
            verifyRemainder()
            -- Preserve the old top within its compatible subgroup. Other
            -- subgroups use the reviewed top preference, without rating writes.
            for _, item in ipairs(subgroup.members) do if item.id == group.top.id then subgroup.top = item end end
            if not stack(catalog, subgroup, state, progress, true) then return false end
            created[#created + 1] = subgroup
            for _, item in ipairs(subgroup.members) do assigned[item.id] = true end
        end
        verifyRemainder()
        return true
    end
    error('Unknown review action.')
end

-- Move existing members rather than unstacking/recreating the stack. Each
-- intermediate ordering and every original rating are checked independently.
local function performRatingOrder(catalog, proposal, state, progress)
    local Order = require 'OrderLogic'
    local original, expected = proposal.original, proposal.original.members
    local wasCollapsed = original.top.photo:getRawMetadata('stackInFolderIsCollapsed') == true
    local function samePositions(members)
        local actual = stackMembers(members[1].photo)
        if not actual or #actual ~= #members then return false end
        for i, item in ipairs(members) do if not same(actual[i], item.photo) then return false end end
        return true
    end
    local function unchangedRatingsAndFiles()
        for _, item in ipairs(original.members) do
            if (item.photo:getRawMetadata('rating') or 0) ~= item.rating then error('A star rating changed after the rating-order preview; check the stacks again.') end
            if item.photo:getRawMetadata('path') ~= item.path
                or item.photo:getRawMetadata('fileFormat') ~= item.format
                or (item.photo:getRawMetadata('isVirtualCopy') or false) ~= (item.virtual or false) then
                error('A stack photo moved or changed type after the rating-order preview; check again.')
            end
            if item.folder ~= original.top.folder then error('This stack spans different folders; stopped.') end
        end
    end
    local function validate()
        unchangedRatingsAndFiles()
        if not samePositions(expected) then error('Stack membership or order changed after preview; check the stacks again.') end
    end
    ensureSource(catalog, state)
    validate()
    LrApplicationView.switchToModule('library')
    LrApplicationView.showView('grid')
    LrTasks.sleep(0.3)
    validate()
    local function command(name, selected, nextOrder, collapsed)
        local currentGroup = { top = expected[1], members = expected }
        local selection = { top = selected, members = { selected } }
        return nativeReviewCommand(catalog, currentGroup, state, progress, name, validate, function()
            unchangedRatingsAndFiles()
            if not samePositions(nextOrder) then return false end
            return collapsed == nil or (nextOrder[1].photo:getRawMetadata('stackInFolderIsCollapsed') == true) == collapsed
        end, selection)
    end
    if wasCollapsed then
        if not command('Expand Stack', expected[1], expected, false) then return false end
    end
    -- Leave the intended bottom member in place; promote all others in reverse
    -- target order. Moving to top preserves the relative order of other members.
    for i = #proposal.ordered - 1, 1, -1 do
        if progress:isCanceled() then return false end
        validate()
        if expected[1].photo:getRawMetadata('stackInFolderIsCollapsed') == true then error('The stack was collapsed during rating-order processing; stopped.') end
        local item = proposal.ordered[i]
        if expected[1].id ~= item.id then
            local nextOrder = Order.moveToFront(expected, item)
            if not command('Move to Top of Stack', item, nextOrder) then return false end
            expected = nextOrder
        end
    end
    validate()
    if not Order.sameOrder(expected, proposal.ordered) then error('The complete descending rating order could not be verified.') end
    if wasCollapsed then
        if not command('Collapse Stack', expected[1], expected, true) then return false end
    end
    validate()
    return true
end

local function applyRating(catalog, group, options, mode)
    if options.ratingMode == 'keep' then return end
    local status = catalog:withWriteAccessDo('Stack Helper: photos below top rating', function()
        if not verified(group) then error('The stack changed after preview; stopping before changing its rating.') end
        -- Validate every rating before changing any of the lower members.
        for _, item in ipairs(group.members) do
            if mode == 'stack' then ensureCaptureUnchanged(item) end
            if (item.photo:getRawMetadata('rating') or 0) ~= item.rating then
                error('A photo rating changed after preview. Run the command again to review the new ratings.')
            end
        end
        local target = Logic.lowerRating(group.top.rating, options.ratingMode, options.fixedRating)
        for i = 2, #group.members do
            local item = group.members[i]
            if item.rating ~= target then item.photo:setRawMetadata('rating', target) end
        end
    end, { timeout = 10 })
    if status ~= 'executed' then error('Lightroom could not obtain catalog write access; stopped.') end
end

function M.run(mode)
    if running then LrDialogs.message('Stack Helper', 'A Stack Helper operation is already running.'); return end
    running = true
    LrTasks.startAsyncTask(function()
        local completed, stacked = 0, 0
        local ok, err = LrTasks.pcall(function()
            LrFunctionContext.callWithContext('Stack Helper', function(context)
                local catalog = LrApplication.activeCatalog()
                if mode == 'order' then
                    require 'RatingOrder'.run(context, catalog, {
                        selectedPhotos = selectedPhotos, record = record, stackMembers = stackMembers,
                        reviewActionState = reviewActionState, performRatingOrder = performRatingOrder,
                    })
                    return
                end
                if mode == 'lift' or mode == 'flags' then
                    require 'StackTools'.run(mode, context, catalog, {
                        selectedPhotos = selectedPhotos, record = record, stackMembers = stackMembers,
                        verified = verified, reviewActionState = reviewActionState,
                        performRatingOrder = performRatingOrder,
                    })
                    return
                end
                if mode == 'review' then
                    require 'Review'.run(context, catalog, {
                        selectedPhotos = selectedPhotos, record = record, stackMembers = stackMembers,
                        verified = verified, ensureCaptureUnchanged = ensureCaptureUnchanged,
                        reviewActionState = reviewActionState, performReviewAction = performReviewAction,
                    })
                    return
                end
                if mode == 'stack' and not MAC_ENV then error('Automatic stacking currently requires macOS. The existing-stack rating command works on both macOS and Windows.') end
                local options = settings(context, mode)
                if not options then return end
                local scan = LrProgressScope { title = 'Stack Helper: scanning selection', functionContext = context }
                local plan, summary, state, skipped = collect(catalog, mode, options, scan)
                scan:done()
                if not plan then return end
                if #plan == 0 then
                    local details = {}
                    for i = 1, math.min(#(skipped or {}), 10) do
                        local entry = skipped[i]
                        details[#details + 1] = entry.photo.name .. ': ' .. entry.reason
                    end
                    if skipped and #skipped > 10 then details[#details + 1] = string.format('... %d more (see counts above)', #skipped - 10) end
                    LrDialogs.message('Stack Helper', 'No eligible stacks found.\n\n' .. summary
                        .. (#details > 0 and ('\n\n' .. table.concat(details, '\n')) or ''))
                    return
                end
                if not preview(plan, summary, options, mode, skipped) then return end
                if mode == 'stack' then
                    LrApplicationView.switchToModule('library')
                    LrApplicationView.showView('grid')
                    LrTasks.sleep(0.3)
                end
                local progress = LrProgressScope { title = 'Stack Helper: processing stacks', functionContext = context }
                for i, group in ipairs(plan) do
                    if progress:isCanceled() then break end
                    progress:setCaption(string.format('%d / %d: %s', i, #plan, group.top.name))
                    if mode == 'stack' then
                        if not stack(catalog, group, state, progress) then break end
                        stacked = stacked + 1
                    end
                    applyRating(catalog, group, options, mode)
                    completed = completed + 1
                    progress:setPortionComplete(i, #plan)
                    LrTasks.yield()
                end
                local canceled = progress:isCanceled()
                progress:done()
                LrDialogs.message('Stack Helper', string.format('%s %d of %d stacks processed.', canceled and 'Canceled.' or 'Finished.', completed, #plan))
            end)
        end)
        running = false
        if not ok and mode == 'order' then
            LrDialogs.message('Stack Helper: rating order stopped', tostring(err), 'critical')
        elseif not ok and (mode == 'lift' or mode == 'flags') then
            LrDialogs.message('Stack Helper stopped', tostring(err)
                .. '\n\nCompleted changes remain in the catalog. Lightroom Undo can reverse individual actions.', 'critical')
        elseif not ok and mode == 'review' then
            LrDialogs.message('Stack Helper review stopped', tostring(err)
                .. '\n\nCompleted stack changes remain in the catalog. Ratings were not changed by review. Lightroom Undo can reverse individual actions.', 'critical')
        elseif not ok then
            LrDialogs.message('Stack Helper stopped', tostring(err) .. string.format(
                '\n\n%d stacks fully processed; %d new stacks verified this run. Completed changes remain in the catalog. Lightroom Undo can reverse individual actions.', completed, stacked), 'critical')
        end
    end)
end

return M

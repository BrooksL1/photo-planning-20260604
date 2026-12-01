-- Two commands on existing stacks: set ratings ('lift') and move flagged /
-- rejected photos ('flags'). Selecting any member includes its whole stack.
local LrBinding = import 'LrBinding'
local LrDialogs = import 'LrDialogs'
local LrPrefs = import 'LrPrefs'
local LrProgressScope = import 'LrProgressScope'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Order = require 'OrderLogic'
local M = {}

local function scan(catalog, helpers, progress)
    local selected = helpers.selectedPhotos(catalog)
    if #selected == 0 then error('Select stacks first.') end
    local groups, seen, loose = {}, {}, 0
    for i, photo in ipairs(selected) do
        if progress:isCanceled() then return nil end
        if photo:getRawMetadata('isInStackInFolder') then
            local members = helpers.stackMembers(photo)
            if members and not seen[members[1].localIdentifier] then
                seen[members[1].localIdentifier] = true
                local group = { members = {} }
                for _, member in ipairs(members) do group.members[#group.members + 1] = helpers.record(member) end
                group.top = group.members[1]
                groups[#groups + 1] = group
            end
        else loose = loose + 1 end
        progress:setPortionComplete(i, #selected)
        if i % 100 == 0 then LrTasks.yield() end
    end
    table.sort(groups, function(a, b) return a.top.id < b.top.id end)
    return groups, loose
end

local function stars(n) return string.rep('★', n) .. string.rep('☆', 5 - n) end
local function pickLabel(pick) return pick == 1 and 'Flagged' or (pick == -1 and 'Rejected' or 'Unflagged') end

-- Shows a modal with radio choices (key -> label) and a report; returns the
-- chosen key, or nil if canceled.
local function choose(context, title, prefKey, default, choices, intro, report, verb, withFixed)
    local prefs = LrPrefs.prefsForPlugin()
    local f = LrView.osFactory()
    local p = LrBinding.makePropertyTable(context)
    p.choice = prefs[prefKey] or default
    local rows = {}
    for _, c in ipairs(choices) do
        rows[#rows + 1] = f:radio_button { title = c.label, value = LrView.bind { bind_to_object = p, key = 'choice' }, checked_value = c.key }
    end
    if withFixed then
        local fixed = tonumber(prefs.fixedRating)
        p.fixed = (fixed and fixed >= 0 and fixed <= 5 and fixed == math.floor(fixed)) and fixed or 1
        local items = {}
        for n = 0, 5 do items[#items + 1] = { title = string.format('%d star%s', n, n == 1 and '' or 's'), value = n } end
        rows[#rows + 1] = f:row { spacing = f:control_spacing(),
            f:static_text { title = 'Fixed rating (used only by the fixed option):' },
            f:popup_menu { items = items, value = LrView.bind { bind_to_object = p, key = 'fixed' } },
        }
    end
    local result = LrDialogs.presentModalDialog {
        title = title, actionVerb = verb,
        contents = f:column { spacing = f:control_spacing(),
            f:static_text { title = intro, width = 760, height_in_lines = 3 },
            f:column(rows),
            f:static_text { title = report, width = 760, height_in_lines = 2 },
        },
    }
    if result ~= 'ok' then return nil end
    prefs[prefKey] = p.choice
    if withFixed then prefs.fixedRating = p.fixed end
    return p.choice, p.fixed
end

local function preview(title, lines, summary, note, canApply, verb)
    local f = LrView.osFactory()
    return LrDialogs.presentModalDialog {
        title = title, actionVerb = canApply and verb or 'Close Report',
        contents = f:column { spacing = f:control_spacing(),
            f:static_text { title = summary, width = 820, height_in_lines = 3 },
            f:edit_field { value = table.concat(lines, '\n'), width = 820, height_in_lines = 18, enabled = false },
            f:static_text { title = note, width = 820, height_in_lines = 3 },
        },
    } == 'ok' and canApply
end

local function selectGroups(context, catalog, helpers, caption)
    local progress = LrProgressScope { title = caption, functionContext = context }
    local ok, groups, loose = LrTasks.pcall(function() return scan(catalog, helpers, progress) end)
    progress:done()
    if not ok then error(groups) end
    return groups, loose
end

local function runLift(context, catalog, helpers)
    local groups, loose = selectGroups(context, catalog, helpers, 'Stack Helper: checking ratings')
    if not groups then return end
    if #groups == 0 then LrDialogs.message('Stack Helper', 'No stacks in the selection.'); return end
    local mode, fixed = choose(context, 'Stack Helper: set ratings within stacks', 'liftMode', 'top', {
        { key = 'top', label = 'Raise photos below the top to the top photo\'s rating (never lowers)' },
        { key = 'highest', label = 'Raise every photo to the highest rating in its stack (never lowers)' },
        { key = 'match', label = 'Set photos below the top to exactly the top photo\'s rating (can lower)' },
        { key = 'fixed', label = 'Set photos below the top to a fixed star rating (can lower)' },
    }, 'Choose how ratings inside each stack are set. The top photo is never changed except by the highest-rating option. Selecting any member includes its entire stack, including hidden members.',
        string.format('%d stacks selected; %d unstacked photos skipped.', #groups, loose), 'Preview', true)
    if not mode then return end
    local plan, lines, count = {}, {}, 0
    for _, group in ipairs(groups) do
        local changes = Order.ratingChanges(group.members, mode, fixed)
        if #changes > 0 then
            plan[#plan + 1] = { group = group, changes = changes }
            lines[#lines + 1] = string.format('%s (%d photos, top %s)', group.top.name, #group.members, stars(group.top.rating))
            for _, c in ipairs(changes) do
                count = count + 1
                lines[#lines + 1] = string.format('   %s → %s | %s [ID %s]', stars(c.item.rating), stars(c.rating), c.item.name, tostring(c.item.id))
            end
            lines[#lines + 1] = ''
        end
    end
    if #plan == 0 then LrDialogs.message('Stack Helper', string.format('No ratings need changing in %d stacks.', #groups)); return end
    if not preview('Stack Helper: set ratings', lines,
        string.format('%d photos in %d of %d stacks will be changed.', count, #plan, #groups),
        'Apply changes star ratings only. Stack membership and order stay unchanged. Lightroom Undo reverses the changes.', true, 'Apply Ratings') then return end
    local status = catalog:withWriteAccessDo('Stack Helper: set stack ratings', function()
        for _, entry in ipairs(plan) do
            if not helpers.verified(entry.group) then error('A stack changed after preview; nothing further was changed. Run the command again.') end
            for _, item in ipairs(entry.group.members) do
                if (item.photo:getRawMetadata('rating') or 0) ~= item.rating then
                    error('A photo rating changed after preview. Run the command again.')
                end
            end
        end
        for _, entry in ipairs(plan) do
            for _, c in ipairs(entry.changes) do c.item.photo:setRawMetadata('rating', c.rating) end
        end
    end, { timeout = 10 })
    if status ~= 'executed' then error('Lightroom could not obtain catalog write access; nothing was changed.') end
    LrDialogs.message('Stack Helper', string.format('Updated %d photos in %d stacks.', count, #plan))
end

local function runFlags(context, catalog, helpers)
    local groups, loose = selectGroups(context, catalog, helpers, 'Stack Helper: checking flags')
    if not groups then return end
    if #groups == 0 then LrDialogs.message('Stack Helper', 'No stacks in the selection.'); return end
    local mode = choose(context, 'Stack Helper: flags and stack order', 'flagMode', 'both', {
        { key = 'top', label = 'Move flagged photos to the top of the stack' },
        { key = 'bottom', label = 'Move rejected photos to the bottom of the stack' },
        { key = 'both', label = 'Both: flagged to the top, rejected to the bottom' },
    }, 'Photos keep their relative order within each group. Several flagged photos stay together at the top in their current order. Star ratings and flags are not changed. Selecting any member includes its entire stack, including hidden members.',
        string.format('%d stacks selected; %d unstacked photos skipped.', #groups, loose), 'Preview')
    if not mode then return end
    local plan, lines = {}, {}
    for _, group in ipairs(groups) do
        local ordered = Order.byFlag(group.members, mode ~= 'bottom', mode ~= 'top')
        if not Order.sameOrder(group.members, ordered) then
            plan[#plan + 1] = { original = group, ordered = ordered }
            local positions = {}
            for i, item in ipairs(group.members) do positions[item.id] = i end
            lines[#lines + 1] = string.format('Stack %d: %s (%d photos)', #plan, group.top.name, #group.members)
            for i, item in ipairs(ordered) do
                lines[#lines + 1] = string.format('%s → %s | %s | %s (%d/5) | %s [ID %s]',
                    Order.position(positions[item.id], #ordered), Order.position(i, #ordered),
                    pickLabel(item.pick), stars(item.rating), item.rating, item.name, tostring(item.id))
            end
            lines[#lines + 1] = ''
        end
    end
    if #plan == 0 then LrDialogs.message('Stack Helper', string.format('No flag-based moves needed in %d stacks.', #groups)); return end
    local state, note = helpers.reviewActionState(catalog)
    if not preview('Stack Helper: flags and stack order', lines,
        string.format('%d of %d stacks need reordering.', #plan, #groups),
        note or 'Apply moves existing members and verifies every position. Ratings, flags, and membership stay unchanged. Collapsed stacks are expanded for moving, then collapsed again. Keep Lightroom foreground; Undo reverses individual actions.',
        state ~= nil, 'Apply Order') then return end
    local apply = LrProgressScope { title = 'Stack Helper: applying flag order', functionContext = context }
    local completed = 0
    local ok, err = LrTasks.pcall(function()
        for i, proposal in ipairs(plan) do
            if apply:isCanceled() then return end
            apply:setCaption(string.format('%d / %d: %s', i, #plan, proposal.original.top.name))
            if not helpers.performRatingOrder(catalog, proposal, state, apply) then return end
            completed = completed + 1
            apply:setPortionComplete(i, #plan)
            LrTasks.yield()
        end
    end)
    local canceled = apply:isCanceled()
    apply:done()
    if not ok then error(tostring(err) .. string.format('\n\n%d of %d stacks fully verified.', completed, #plan)) end
    LrDialogs.message('Stack Helper', string.format('%s %d of %d stacks reordered and verified.', canceled and 'Canceled.' or 'Finished.', completed, #plan))
end

function M.run(mode, context, catalog, helpers)
    if mode == 'lift' then runLift(context, catalog, helpers) else runFlags(context, catalog, helpers) end
end
return M

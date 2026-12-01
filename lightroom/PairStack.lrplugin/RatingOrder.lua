local LrDialogs = import 'LrDialogs'
local LrProgressScope = import 'LrProgressScope'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Logic = require 'OrderLogic'
local M = {}
local function scan(catalog, helpers, progress)
    local selected = helpers.selectedPhotos(catalog)
    if #selected == 0 then error('Select stacks to check first.') end
    local groups, seen, unreadableSeen = {}, {}, {}
    local loose, unreadable = 0, 0
    for i, photo in ipairs(selected) do
        if progress:isCanceled() then return nil end
        if photo:getRawMetadata('isInStackInFolder') then
            local members = helpers.stackMembers(photo)
            if members then
                local top = members[1]
                if not seen[top.localIdentifier] then
                    local group = { members = {} }
                    for _, member in ipairs(members) do group.members[#group.members + 1] = helpers.record(member) end
                    group.top = group.members[1]
                    groups[#groups + 1] = group; seen[top.localIdentifier] = true
                end
            elseif not unreadableSeen[photo.localIdentifier] then
                unreadable, unreadableSeen[photo.localIdentifier] = unreadable + 1, true
            end
        else loose = loose + 1 end
        progress:setPortionComplete(i, #selected)
        if i % 100 == 0 then LrTasks.yield() end
    end
    table.sort(groups, function(a,b) return a.top.id < b.top.id end)
    local plan, orderedCount = Logic.plan(groups, function()
        LrTasks.yield(); return not progress:isCanceled()
    end)
    if not plan then return nil end
    return plan, string.format('%d stacks checked. %d already in rating order; %d need correction. Skipped: %d unstacked photos, %d selected members with unreadable stack metadata.',
        #groups, orderedCount, #plan, loose, unreadable)
end
local function preview(plan, summary, note, canApply)
    local lines = {}
    for i, proposal in ipairs(plan) do
        local group, positions = proposal.original, {}
        for position, item in ipairs(group.members) do positions[item.id] = position end
        lines[#lines + 1] = string.format('Stack %d: %s (%d photos)', i, group.top.name, #group.members)
        for position, item in ipairs(proposal.ordered) do
            local rating = item.rating or 0
            lines[#lines + 1] = string.format('%s → %s | %s (%d/5) | %s | %s [ID %s]',
                Logic.position(positions[item.id], #group.members), Logic.position(position, #group.members),
                string.rep('★', rating) .. string.rep('☆', 5 - rating), rating,
                item.format or 'unknown', item.name, tostring(item.id))
        end
        lines[#lines + 1] = ''
    end
    local f = LrView.osFactory()
    return LrDialogs.presentModalDialog {
        title = 'Stack Helper: rating order', actionVerb = canApply and 'Apply Rating Order' or 'Close Report',
        contents = f:column { spacing = f:control_spacing(),
            f:static_text { title = summary, width = 820, height_in_lines = 3 },
            f:static_text { title = 'Highest-rated photos go on top; lowest-rated photos go on the bottom. Every position follows descending stars. Equal-rated photos keep their current relative order. Selecting any member includes its entire stack, including hidden members.', width = 820, height_in_lines = 3 },
            f:edit_field { value = table.concat(lines, '\n'), width = 820, height_in_lines = 18, enabled = false },
            f:static_text { title = note or 'Apply corrects only the listed stacks and verifies every resulting position. Ratings and stack membership stay unchanged. Collapsed stacks are expanded for moving members, then collapsed again. Keep Lightroom foreground; Undo reverses individual actions.', width = 820, height_in_lines = 4 },
        },
    } == 'ok' and canApply
end
function M.run(context, catalog, helpers)
    local progress = LrProgressScope { title = 'Stack Helper: checking rating order', functionContext = context }
    local ok, plan, summary = LrTasks.pcall(function() return scan(catalog, helpers, progress) end)
    progress:done()
    if not ok then error(plan) end
    if not plan then return end
    if #plan == 0 then LrDialogs.message('Stack Helper: rating order', 'No rating-order corrections needed.\n\n' .. summary); return end
    local state, note = helpers.reviewActionState(catalog)
    if not preview(plan, summary, note, state ~= nil) then return end
    local apply = LrProgressScope { title = 'Stack Helper: applying rating order', functionContext = context }
    local completed = 0
    local applied, err = LrTasks.pcall(function()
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
    if not applied then
        LrDialogs.message('Stack Helper: rating order stopped', tostring(err) .. string.format('\n\n%d of %d stacks fully verified. Completed moves remain; a stack may be partly reordered or left expanded. Ratings and membership were not intentionally changed. Run this check again to review current order, or use Lightroom Undo for individual actions.', completed, #plan), 'critical')
    else LrDialogs.message('Stack Helper: rating order', string.format('%s %d of %d stacks reordered and verified. Star ratings were preserved.', canceled and 'Canceled.' or 'Finished.', completed, #plan)) end
end
return M

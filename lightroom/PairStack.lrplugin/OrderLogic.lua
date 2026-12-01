-- Rating order is independent of capture matching, file type, and filenames.
local M = {}
function M.sameOrder(a, b)
    if #a ~= #b then return false end
    for i, item in ipairs(a) do if item.id ~= b[i].id then return false end end
    return true
end
function M.sorted(members)
    local copies = {}
    for i, item in ipairs(members) do
        local rating = item.rating or 0
        if type(rating) ~= 'number' or rating < 0 or rating > 5 or rating ~= math.floor(rating) then
            error('Invalid star rating in stack: ' .. tostring(item.name or item.id))
        end
        copies[#copies + 1] = { item = item, position = i, rating = rating }
    end
    table.sort(copies, function(a, b)
        if a.rating ~= b.rating then return a.rating > b.rating end
        return a.position < b.position
    end)
    local ordered = {}
    for _, copy in ipairs(copies) do ordered[#ordered + 1] = copy.item end
    return ordered
end
function M.moveToFront(members, target)
    local result, found = { target }, false
    for _, item in ipairs(members) do
        if item.id == target.id then found = true else result[#result + 1] = item end
    end
    if not found then error('The chosen photo is no longer in this stack.') end
    return result
end
-- Stable partition by flag: pick 1 = flagged, -1 = rejected, anything else neutral.
function M.byFlag(members, flaggedToTop, rejectedToBottom)
    local flagged, middle, rejected = {}, {}, {}
    for _, item in ipairs(members) do
        local pick = item.pick or 0
        if flaggedToTop and pick == 1 then flagged[#flagged + 1] = item
        elseif rejectedToBottom and pick == -1 then rejected[#rejected + 1] = item
        else middle[#middle + 1] = item end
    end
    local ordered = {}
    for _, list in ipairs { flagged, middle, rejected } do
        for _, item in ipairs(list) do ordered[#ordered + 1] = item end
    end
    return ordered
end
-- Rating rules. 'top' and 'highest' only ever raise ratings. 'match' sets every
-- photo below the top to the top's rating and 'fixed' sets them to `fixed`
-- stars; both may lower. 'highest' also includes the top photo.
-- Returns { { item = member, rating = new } ... }.
function M.ratingChanges(members, mode, fixed)
    local topRating = members[1].rating or 0
    local target = topRating
    if mode == 'highest' then
        for _, item in ipairs(members) do target = math.max(target, item.rating or 0) end
    elseif mode == 'fixed' then
        if type(fixed) ~= 'number' or fixed < 0 or fixed > 5 or fixed ~= math.floor(fixed) then
            error('Invalid fixed star rating: ' .. tostring(fixed))
        end
        target = fixed
    end
    local raiseOnly = mode == 'top' or mode == 'highest'
    local changes = {}
    for i, item in ipairs(members) do
        local rating = item.rating or 0
        if (mode == 'highest' or i > 1) and rating ~= target and (not raiseOnly or rating < target) then
            changes[#changes + 1] = { item = item, rating = target }
        end
    end
    return changes
end
M.ratingRaises = M.ratingChanges
function M.plan(groups, checkpoint)
    local plan, orderedCount = {}, 0
    for i, group in ipairs(groups) do
        local ordered = M.sorted(group.members)
        if M.sameOrder(group.members, ordered) then orderedCount = orderedCount + 1
        else plan[#plan + 1] = { original = group, ordered = ordered } end
        if checkpoint and (i == 1 or i % 100 == 0 or i == #groups) and checkpoint() == false then return nil end
    end
    return plan, orderedCount
end
function M.position(index, total)
    return (index == 1 and 'Top' or (index == total and 'Bottom' or 'Middle')) .. '/' .. index
end
return M

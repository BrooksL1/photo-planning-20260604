package.path = 'lightroom/PairStack.lrplugin/?.lua;' .. package.path
local Logic = require 'PairLogic'
local Audit = require 'AuditLogic'
local count = 0
local function test(name, fn)
    fn()
    count = count + 1
    print('PASS ' .. name)
end
local function photo(id, overrides)
    local p = { id = id, path = '/photos/' .. id .. '.jpg', folder = '/photos',
        time = 100, format = 'JPG', rating = 0,
        capture = { cameraModel = 'Test Camera', cameraSerialNumber = 'ABC123',
            shutterSpeed = 1/250, aperture = 5.6, isoSpeedRating = 200, focalLength = 50 } }
    for k, v in pairs(overrides or {}) do p[k] = v end
    return p
end
local function options(overrides)
    local o = { higherRated = true, prefer = 'raw', precision = 'exact' }
    for k, v in pairs(overrides or {}) do o[k] = v end
    return o
end
test('higher rating wins over format preference', function()
    local raw, jpg = photo(1, { format = 'RAW', rating = 2 }), photo(2, { rating = 5 })
    assert(Logic.chooseTop(raw, jpg, options()) == jpg)
end)
test('rating ties use RAW or non-RAW preference, including DNG', function()
    local raw, jpg = photo(1, { format = 'DNG' }), photo(2)
    assert(Logic.chooseTop(raw, jpg, options()) == raw)
    assert(Logic.chooseTop(raw, jpg, options { prefer = 'nonraw' }) == jpg)
end)
test('disabled rating priority uses format even for unequal ratings', function()
    local raw, jpg = photo(1, { format = 'RAW' }), photo(2, { rating = 5 })
    assert(Logic.chooseTop(raw, jpg, options { higherRated = false }) == raw)
end)
test('identical format and rating use stable path order', function()
    local a, b = photo(1), photo(2)
    assert(Logic.chooseTop(b, a, options()) == a)
end)
test('exact matching preserves fractions; whole-second matching is optional', function()
    local photos = { photo(1, { time = 100.1 }), photo(2, { time = 100.9 }) }
    assert(#Logic.plan(photos, options()) == 0)
    assert(#Logic.plan(photos, options { precision = 'second' }) == 1)
end)
test('same timestamp in different folders never pairs', function()
    assert(#Logic.plan({ photo(1), photo(2, { folder = '/other' }) }, options()) == 0)
end)
test('three or more identical timestamps form one complete stack', function()
    local result, stats = Logic.plan({ photo(1), photo(2), photo(3) }, options())
    assert(#result == 1 and #result[1].members == 3 and stats.single == 0)
end)
test('a timestamp group containing any already-stacked member is skipped', function()
    assert(#Logic.plan({ photo(1), photo(2, { stacked = true }) }, options()) == 0)
    local result, stats = Logic.plan({ photo(1), photo(2), photo(3, { stacked = true }) }, options())
    assert(#result == 0 and stats.stacked == 1)
end)
test('videos, virtual copies, and missing capture timestamps are excluded', function()
    local result, stats = Logic.plan({ photo(1, { virtual = true }), photo(2, { format = 'VIDEO' }),
        photo(3, { time = false }), photo(4), photo(5) }, options())
    assert(#result == 1 and stats.unsupported == 2 and stats.missingTime == 1)
end)
test('legacy RAW-pair preference cannot exclude timestamp groups', function()
    local photos = { photo(1), photo(2) }
    assert(#Logic.plan(photos, options()) == 1)
    local result, stats = Logic.plan(photos, options { rawPairOnly = true })
    assert(#result == 1 and #result[1].members == 2)
end)
test('lower rating supports keep, match, and every integer from zero to five', function()
    assert(Logic.lowerRating(5, 'keep', 1) == nil)
    assert(Logic.lowerRating(5, 'match', 1) == 5)
    assert(Logic.lowerRating(nil, 'match', 1) == 0)
    for i = 0, 5 do assert(Logic.lowerRating(3, 'fixed', i) == i) end
    assert(not pcall(Logic.lowerRating, 3, 'fixed', 6))
    assert(not pcall(Logic.lowerRating, 3, 'fixed', 1.5))
end)

-- SDK test double exercises the actual command module, not a second implementation.
local env
local function sdkPhoto(id, rating)
    local p = { localIdentifier = id, data = {
        path = '/photos/' .. id .. '.jpg', rating = rating, fileFormat = 'JPG', dateTimeOriginal = 100,
        cameraModel = 'Test Camera', cameraSerialNumber = 'ABC123',
        shutterSpeed = 1/250, aperture = 5.6, isoSpeedRating = 200, focalLength = 50,
    } }
    function p:getRawMetadata(key)
        if key == 'dimensions' then
            env.reviewReads = env.reviewReads or {}
            env.reviewReads[id] = (env.reviewReads[id] or 0) + 1
        end
        return self.data[key]
    end
    function p:getFormattedMetadata(key) return self.data[key] end
    function p:setRawMetadata(key, value)
        assert(env.inWrite, 'Catalog mutation outside write gate')
        self.data[key] = value
        env.writes = env.writes + 1
    end
    function p:addKeyword(keyword)
        assert(env.inWrite, 'Keyword assignment outside write gate')
        self.data.keywords = self.data.keywords or {}
        for _, existing in ipairs(self.data.keywords) do assert(existing ~= keyword, 'Duplicate keyword assignment') end
        self.data.keywords[#self.data.keywords + 1] = keyword
        env.keywordAdds = (env.keywordAdds or 0) + 1
    end
    return p
end
local unpackValues = table.unpack or unpack
local function makeStack(...)
    local photos = { ... }
    for i, p in ipairs(photos) do
        p.data.isInStackInFolder = true
        p.data.stackInFolderMembers = photos
        p.data.stackPositionInFolder = i
    end
end
local factory = setmetatable({}, { __index = function(_, key)
    if key == 'control_spacing' then return function() return 8 end end
    return function(_, spec) spec._kind = key; return spec end
end })
local catalog = { kAllPhotos = 'catalog' }
function catalog:getTargetPhoto() return env.active end
function catalog:getTargetPhotos() return env.selection end
function catalog:getActiveSources()
    if env.sources then return env.sources end
    return { { type = function() return 'LrFolder' end, getPath = function() return '/photos' end } }
end
function catalog:getFolderByPath()
    error('Stack Helper must not look up folders while stacking in the current view')
end
function catalog:setActiveSources(sources)
    env.sourceChanges[#env.sourceChanges + 1] = sources
    error('Stack Helper must not switch active sources')
end
function catalog:setSelectedPhotos(active, others)
    env.selectionCalls = env.selectionCalls + 1
    if env.ignoreSelectionRequests and env.selectionCalls <= env.ignoreSelectionRequests then return end
    if env.gridReadyAt and env.elapsed < env.gridReadyAt then return end
    if env.rejectSelection then return end
    local selection, seen = {}, {}
    local function add(photo)
        if env.hideCollapsedMembers and photo.data.stackInFolderIsCollapsed and (photo.data.stackPositionInFolder or 0) > 1 then return end
        if not seen[photo.localIdentifier] then
            selection[#selection + 1] = photo
            seen[photo.localIdentifier] = true
        end
    end
    if not env.selectionListOnly then add(active) end
    for _, photo in ipairs(others) do add(photo) end
    if env.hiddenPhoto then
        for i = #selection, 1, -1 do
            if selection[i] == env.hiddenPhoto then table.remove(selection, i) end
        end
    end
    if env.extraPhoto then add(env.extraPhoto) end
    if env.forceWrongActive then active = env.forceWrongActive end
    if env.selectionDelay then
        if not env.pendingSelection then
            env.pendingSelection = { active = active, photos = selection, readyAt = env.elapsed + env.selectionDelay }
        end
        return
    end
    env.active, env.selection = active, selection
end
function catalog:withWriteAccessDo(_, fn)
    if env.abortWrite then return 'aborted' end
    if env.beforeWrite then env.beforeWrite() end
    env.inWrite = true
    fn()
    env.inWrite = false
    return 'executed'
end
function catalog:createKeyword(name, synonyms, includeOnExport, parent, returnExisting)
    assert(env.inWrite and #synonyms == 0 and includeOnExport == false and parent == nil and returnExisting == true)
    env.keywordByName = env.keywordByName or {}
    if env.failKeyword then return false end
    if not env.keywordByName[name] then
        env.keywordCreates = (env.keywordCreates or 0) + 1
        local keyword = { localIdentifier = env.keywordCreates, name = name, includeOnExport = includeOnExport }
        env.keywordByName[name] = keyword
    end
    return env.keywordByName[name]
end
local sdk = {
    LrColor = function(r,g,b) return {r=r,g=g,b=b} end,
    LrApplication = { activeCatalog = function() return catalog end },
    LrApplicationView = { switchToModule = function() end, showView = function() end },
    LrBinding = { makePropertyTable = function()
        local values, observers = {}, {}
        local proxy = {}
        function proxy:addObserver(key, callback) observers[key] = callback end
        return setmetatable(proxy, {
            __index = values,
            __newindex = function(self, key, value)
                local changed = values[key] ~= value
                values[key] = value
                if changed and observers[key] then observers[key](self, key, value) end
            end,
        })
    end },
    LrDialogs = {
        presentModalDialog = function(args)
            env.dialogs = env.dialogs + 1
            if env.dialogs == 2 or args.title == 'Stack Helper: stack review' or args.title == 'Stack Helper: rating order' then
                env.preview = args; env.reviewPreviews = (env.reviewPreviews or 0) + 1
                if env.onPreview then env.onPreview(args) end
            end
            if (env.dialogs == 2 or args.title == 'Stack Helper: rating order') and env.afterPreview then env.afterPreview() end
            if env.modalResult then local result = env.modalResult; env.modalResult = nil; return result end
            return (env.cancelSettings and env.dialogs == 1 or env.cancelPreview and (env.dialogs == 2 or args.title == 'Stack Helper: rating order')) and 'cancel' or 'ok'
        end,
        stopModalWithResult = function(_, result) env.modalResult = result end,
        message = function(title, body) env.messages[#env.messages + 1] = title .. ': ' .. body end,
    },
    LrFileUtils = {
        chooseUniqueFileName = function(path) return path end,
        readFile = function() return env.nativeOutput or '' end,
        delete = function() env.outputCleanups = (env.outputCleanups or 0) + 1 end,
    },
    LrFunctionContext = { callWithContext = function(_, fn) fn({}) end },
    LrPathUtils = {
        getStandardFilePath = function(which) assert(which == 'temp'); return '/temp with spaces' end,
        leafName = function(path) return path:match('[^/]+$') end,
        parent = function(path) return path:match('(.+)/[^/]+$') end,
        child = function(a, b) return a .. '/' .. b end,
    },
    LrPrefs = { prefsForPlugin = function() return env.prefs end },
    LrProgressScope = function(args)
        env.progressTitles = env.progressTitles or {}
        env.progressTitles[#env.progressTitles + 1] = args.title
        return {
        isCanceled = function() return env.canceled or (env.cancelAfter and env.executes >= env.cancelAfter) end, done = function() end,
        setPortionComplete = function() end, setCaption = function() end,
    } end,
    LrTasks = {
        pcall = pcall, startAsyncTask = function(fn) fn() end,
        sleep = function(duration)
            env.elapsed = env.elapsed + duration
            if env.pendingSelection and env.elapsed >= env.pendingSelection.readyAt then
                env.active, env.selection = env.pendingSelection.active, env.pendingSelection.photos
                env.pendingSelection = nil
            end
            if env.onSleep then env.onSleep() end
        end,
        yield = function() if env.onYield then env.onYield() end end,
        execute = function(command)
            env.nativeOutput = ''
            if command:match("'check'$" ) then
                env.probes = (env.probes or 0) + 1
                if env.onProbe then env.onProbe(command) end
                if env.probeError then env.nativeOutput = env.probeError; return 1 end
                if env.menuNeverReady or (env.menuReadyAt and env.elapsed < env.menuReadyAt) then
                    env.nativeOutput = 'PAIR_STACK_NOT_READY: Group into Stack is disabled for the current selection.'; return 1
                end
                return 0
            end
            local sources = catalog:getActiveSources()
            assert(#sources == 1)
            local single = command:match("'Unstack'$") or command:match("'Expand Stack'$") or command:match("'Collapse Stack'$") or command:match("'Move to Top of Stack'$")
            assert(#env.selection >= (single and 1 or 2) and env.active == env.selection[1])
            env.commandSelections = env.commandSelections or {}
            local snapshot = {}
            for _, item in ipairs(env.selection) do snapshot[#snapshot + 1] = item end
            env.commandSelections[#env.commandSelections + 1] = snapshot
            local topFolder = env.selection[1].data.path:match('(.+)/[^/]+$')
            for _, photo in ipairs(env.selection) do
                assert(topFolder == photo.data.path:match('(.+)/[^/]+$'))
            end
            if sources[1] ~= catalog.kAllPhotos then
                assert(type(sources[1]) == 'table' and sources[1]:type() == 'LrFolder')
                assert(sources[1]:getPath() == topFolder)
            end
            env.executes = env.executes + 1
            if env.commandFails or env.failCommandNumber == env.executes then env.nativeOutput = env.commandError or 'Native command failed'; return 1 end
            if command:match("'Expand Stack'$" ) or command:match("'Collapse Stack'$" ) then
                if not env.noToggle then
                    local collapsed = command:match("'Collapse Stack'$" ) ~= nil
                    for _, member in ipairs(env.active.data.stackInFolderMembers or {}) do member.data.stackInFolderIsCollapsed = collapsed end
                end
                if env.afterNative then env.afterNative(command) end
                return 0
            end
            if command:match("'Move to Top of Stack'$" ) then
                if not env.noMove then
                    local members = {env.active}
                    for _, member in ipairs(env.active.data.stackInFolderMembers or {}) do
                        if member ~= env.active then members[#members+1] = member end
                    end
                    if env.wrongMoveOrder and #members > 2 then members[2],members[3] = members[3],members[2] end
                    if env.dropMoveMember then table.remove(members) end
                    makeStack(unpackValues(members))
                end
                if env.afterNative then env.afterNative(command) end
                return 0
            end
            if command:match("'Unstack'$" ) then
                if not env.noUnstack then
                    local members = env.active.data.stackInFolderMembers or {}
                    for _, member in ipairs(members) do
                        member.data.isInStackInFolder = false
                        member.data.stackInFolderIsCollapsed = nil
                        member.data.stackInFolderMembers, member.data.stackPositionInFolder = nil,nil
                    end
                end
                if env.afterNative then env.afterNative(command) end
                return 0
            end
            if not env.noStack then
                local members, seen = {}, {}
                local function include(photo)
                    if not seen[photo.localIdentifier] then
                        seen[photo.localIdentifier] = true
                        if not env.stackOnlyTwo or #members < 2 then members[#members + 1] = photo end
                    end
                end
                for _, photo in ipairs(env.active.data.stackInFolderMembers or {}) do include(photo) end
                for _, photo in ipairs(env.selection) do include(photo) end
                if env.reverseLowerOrder then
                    for i = 2, math.floor((#members + 2) / 2) do
                        local j = #members + 2 - i
                        members[i], members[j] = members[j], members[i]
                    end
                end
                if env.wrongStackMember then members[#members] = env.wrongStackMember end
                makeStack(unpackValues(members))
            end
            if env.afterNative then env.afterNative(command) end
            return 0
        end,
    },
    LrView = { osFactory = function() return factory end, bind = function(key) return key end },
}
_G.import = function(name) assert(sdk[name], name); return sdk[name] end
_G.MAC_ENV = true
_G._PLUGIN = { path = '/plugin with spaces/PairStack.lrplugin' }
local Plugin = require 'Plugin'
local function setup()
    env = { writes = 0, executes = 0, dialogs = 0, selectionCalls = 0, elapsed = 0,
        messages = {}, sourceChanges = {}, prefs = { ratingMode = 'fixed', fixedRating = 1 } }
    local a, b = sdkPhoto(1, 5), sdkPhoto(2, 3)
    env.selection, env.active = { a, b }, a
    return a, b
end
test('stack command selects higher-rated top, verifies stack, then rates lower', function()
    local a, b = setup()
    env.selection, env.active = { b, a }, b
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1)
    assert(a.data.stackPositionInFolder == 1 and a.data.rating == 5 and b.data.rating == 1)
end)
test('preview cancellation makes no changes', function()
    setup(); env.cancelPreview = true
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0)
end)
test('failed menu automation never changes ratings', function()
    setup(); env.commandFails = true
    Plugin.run('stack')
    assert(env.writes == 0 and env.messages[1]:match('stopped'))
end)
test('unverified stack never changes ratings', function()
    setup(); env.noStack = true
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and env.messages[1]:match('stopped'))
end)
test('incorrect selection stops before the menu command', function()
    local a, b = setup(); env.active = b; env.rejectSelection = true
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0)
end)
test('no selection does not process the entire filmstrip', function()
    setup(); env.active = nil
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('Select the photos'))
end)
test('existing pair command finds a hidden partner and preserves actual top', function()
    local a, b = setup(); makeStack(a, b)
    a.data.rating, b.data.rating = 2, 5
    env.selection, env.active = { b }, b
    Plugin.run('rate')
    assert(env.executes == 0 and env.writes == 1 and a.data.rating == 2 and b.data.rating == 2)
end)
test('selecting both members processes the stack once', function()
    local a, b = setup(); makeStack(a, b)
    Plugin.run('rate')
    assert(env.writes == 1 and b.data.rating == 5)
end)
test('rating changes after preview abort before stacking', function()
    local a = setup(); env.afterPreview = function() a.data.rating = 0 end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('stopped'))
end)
test('catalog timeout is reported without writing a rating', function()
    local a, b = setup(); makeStack(a, b); env.abortWrite = true
    Plugin.run('rate')
    assert(env.writes == 0 and env.messages[1]:match('write access'))
end)
test('changed stack after preview is not rated', function()
    local a, b = setup(); makeStack(a, b)
    env.afterPreview = function() a.data.isInStackInFolder = false end
    Plugin.run('rate')
    assert(env.writes == 0 and env.messages[1]:match('stack changed'))
end)
test('rating existing stacks includes all photos below the top in larger stacks', function()
    local a, b = setup(); local c = sdkPhoto(3, 1); makeStack(a, b, c)
    env.selection, env.active = { c }, c
    Plugin.run('rate')
    assert(env.executes == 0 and env.writes == 2 and a.data.rating == 5 and b.data.rating == 5 and c.data.rating == 5)
end)
for _, case in ipairs {
    { name = 'Previous Import string source', sources = { 'previousImport' } },
    { name = 'source without a type method', sources = { {} } },
    { name = 'collection source', sources = { { type = function() return 'LrCollection' end } } },
    { name = 'no active source', sources = {} },
    { name = 'multiple sources', sources = { {}, {} } },
} do
    test(case.name .. ' gives folder guidance without crashing or modifying photos', function()
        setup(); env.sources = case.sources
        Plugin.run('stack')
        assert(env.executes == 0 and env.writes == 0)
        assert(env.messages[1]:match('Select All Photographs or one folder'), env.messages[1])
        assert(not env.messages[1]:match('nil value'), env.messages[1])
    end)
end
test('switching to a catalog-wide source after preview stops before stacking', function()
    setup(); env.afterPreview = function() env.sources = { 'catalog' } end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0)
    assert(env.messages[1]:match('active source changed'), env.messages[1])
end)

test('All Photographs stacks the pair directly without switching sources', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and b.data.rating == 1)
    assert(#env.sourceChanges == 0 and env.sources[1] == catalog.kAllPhotos)
    assert(env.messages[1]:match('Finished'))
end)
test('All Photographs processes separate folders in the same view without cross-folder pairs', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }
    local c, d = sdkPhoto(3, 4), sdkPhoto(4, 2)
    c.data.path, d.data.path = '/other/3.jpg', '/other/4.jpg'
    local unmatched = sdkPhoto(5, 2); unmatched.data.path = '/unmatched/5.jpg'
    env.selection = { a, b, c, d, unmatched }
    Plugin.run('stack')
    assert(env.executes == 2 and env.writes == 2 and b.data.rating == 1 and d.data.rating == 1)
    assert(not unmatched.data.isInStackInFolder)
    assert(#env.sourceChanges == 0 and env.sources[1] == catalog.kAllPhotos)
end)
test('All Photographs preview cancellation never switches sources', function()
    setup(); env.sources = { catalog.kAllPhotos }; env.cancelPreview = true
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and #env.sourceChanges == 0)
end)
test('All Photographs stays active after a menu error without rating the pair', function()
    setup(); env.sources = { catalog.kAllPhotos }; env.commandFails = true
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and env.sources[1] == catalog.kAllPhotos)
    assert(#env.sourceChanges == 0 and env.messages[1]:match('stopped'))
end)
test('All Photographs cancellation between pairs preserves completion and the current source', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.cancelAfter = 1
    local c, d = sdkPhoto(3, 4), sdkPhoto(4, 2)
    c.data.path, d.data.path = '/other/3.jpg', '/other/4.jpg'
    env.selection = { a, b, c, d }
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and not a.data.isInStackInFolder)
    assert(c.data.isInStackInFolder and env.sources[1] == catalog.kAllPhotos)
    assert(#env.sourceChanges == 0 and env.messages[1]:match('Canceled. 1 of 2'))
end)
test('user source changes after All Photographs preview stop before stacking', function()
    setup(); env.sources = { catalog.kAllPhotos }
    env.afterPreview = function() env.sources = { 'previousImport' } end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and #env.sourceChanges == 0)
    assert(env.sources[1] == 'previousImport' and env.messages[1]:match('active source changed'))
end)
test('user source changes while selecting a pair stop before the menu and preserve the new view', function()
    setup(); env.sources = { catalog.kAllPhotos }
    env.onSleep = function()
        if env.selectionCalls > 0 then env.sources = { 'previousImport' } end
    end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.sources[1] == 'previousImport')
    assert(#env.sourceChanges == 0 and env.messages[1]:match('active source changed'))
end)
test('user source changes between pairs preserve completed changes and stop the next pair', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }
    local c, d = sdkPhoto(3, 4), sdkPhoto(4, 2)
    c.data.path, d.data.path = '/other/3.jpg', '/other/4.jpg'
    env.selection = { a, b, c, d }
    env.onYield = function() if env.executes == 1 then env.sources = { 'previousImport' } end end
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and not a.data.isInStackInFolder)
    assert(env.sources[1] == 'previousImport' and #env.sourceChanges == 0)
    assert(env.messages[1]:match('1 stacks fully processed; 1 new stacks verified'))
end)
test('photos moved after preview are rejected before stacking in All Photographs', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }
    env.afterPreview = function() b.data.path = '/other/2.jpg' end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('moved to a different folder'))
end)
test('photos moved during selection retries are rejected before the menu', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.active = b
    env.onSleep = function() if env.selectionCalls > 0 then b.data.path = '/other/2.jpg' end end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('moved to a different folder'))
end)
test('single-folder workflow does not switch sources', function()
    setup(); Plugin.run('stack')
    assert(env.executes == 1 and #env.sourceChanges == 0)
end)
test('single-folder selection still rejects subfolder photos', function()
    local a, b = setup(); b.data.path = '/photos/subfolder/2.jpg'
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('exclude subfolder photos'))
end)
test('explicit full selection list includes the chosen active photo', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.selectionListOnly = true
    Plugin.run('stack')
    assert(env.executes == 1 and a.data.stackPositionInFolder == 1 and b.data.rating == 1)
end)
test('selection requests ignored while All Photographs grid settles are retried', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.gridReadyAt = 1.3; env.active = b
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and env.selectionCalls > 1)
    assert(env.sources[1] == catalog.kAllPhotos)
end)
test('ignored selection requests in an existing folder are retried', function()
    local a, b = setup(); env.ignoreSelectionRequests = 3; env.active = b
    Plugin.run('stack')
    assert(env.selectionCalls == 4 and env.executes == 1 and a.data.stackPositionInFolder == 1)
end)
test('delayed selection updates are verified after more than the old 0.2-second wait', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.selectionDelay = 0.4
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and a.data.stackPositionInFolder == 1)
end)
test('permanently ignored selection fails within a bounded wait with useful diagnostics', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.rejectSelection = true; env.active = b
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.selectionCalls == 10)
    assert(env.elapsed < 6 and env.sources[1] == catalog.kAllPhotos)
    assert(env.messages[1]:match('Expected TOP: 1.jpg') and env.messages[1]:match('Expected BELOW TOP: 2.jpg'))
    assert(env.messages[1]:match('Observed: 2 selected photos; active: 2.jpg'))
end)
test('a hidden member remains a failure and reports the actual one-photo selection', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.hiddenPhoto = b
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.selectionCalls == 10)
    assert(env.messages[1]:match('Observed: 1 selected photos; active: 1.jpg'))
end)
test('an unrelated selected photo is never allowed into a stack', function()
    setup(); env.extraPhoto = sdkPhoto(3, 1)
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0)
    assert(env.messages[1]:match('Observed: 3 selected photos') and env.messages[1]:match('3.jpg'))
end)
test('correct pair with wrong active photo is never stacked', function()
    local a, b = setup(); env.forceWrongActive = b
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0)
    assert(env.messages[1]:match('Observed: 2 selected photos; active: 2.jpg'))
end)
test('cancellation during selection retries returns without invoking the menu', function()
    local a, b = setup(); env.sources = { catalog.kAllPhotos }; env.rejectSelection = true; env.active = b
    env.onSleep = function() if env.selectionCalls >= 2 then env.canceled = true end end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.selectionCalls == 2)
    assert(env.sources[1] == catalog.kAllPhotos and env.messages[1]:match('Canceled. 0 of 1'))
end)
test('rating changes during selection retries abort before stacking', function()
    local a, b = setup(); env.active = b; env.ignoreSelectionRequests = 2
    env.onSleep = function() if env.selectionCalls > 0 then a.data.rating = 0 end end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('rating changed'))
end)
test('new stack membership during selection retries aborts before the menu', function()
    local a, b = setup(); env.active = b; env.ignoreSelectionRequests = 2
    env.onSleep = function() if env.selectionCalls > 0 then a.data.isInStackInFolder = true end end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('added to a stack'))
end)
test('61-photo example yields eight complete timestamp stacks and 30 unmatched photos', function()
    local photos = {}
    for i = 1, 30 do photos[#photos + 1] = photo(i, { time = i }) end
    for group = 1, 8 do
        for i = 1, (group == 8 and 3 or 4) do
            photos[#photos + 1] = photo(#photos + 1, { time = 100 + group })
        end
    end
    local plan, stats = Logic.plan(photos, options())
    local included = 0
    for _, group in ipairs(plan) do included = included + #group.members end
    assert(#plan == 8 and included == 31 and stats.single == 30)
end)
test('one large identical-timestamp group remains one stack with the highest-rated top', function()
    local photos = {}
    for i = 1, 100 do photos[i] = photo(i, { rating = i == 87 and 5 or 0 }) end
    local plan = Logic.plan(photos, options())
    assert(#plan == 1 and #plan[1].members == 100 and plan[1].top.id == 87)
end)
test('group top ranking uses rating then format and is independent of selection order', function()
    local a, b, c = photo(1, { rating = 3 }), photo(2, { rating = 5 }), photo(3, { rating = 5, format = 'DNG' })
    for _, photos in ipairs { { a, b, c }, { c, a, b }, { b, c, a } } do
        local plan = Logic.plan(photos, options())
        assert(plan[1].top == c and #plan[1].members == 3)
    end
end)
local function setupThree()
    local a, b = setup(); local c = sdkPhoto(3, 2)
    env.sources = { catalog.kAllPhotos }
    env.selection, env.active = { c, b, a }, c
    return a, b, c
end
test('three-photo stack selects every member, verifies all, rates all lower photos, and previews all', function()
    local a, b, c = setupThree()
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 2 and #env.selection == 3)
    assert(a.data.stackPositionInFolder == 1 and a.data.rating == 5 and b.data.rating == 1 and c.data.rating == 1)
    assert(#env.sourceChanges == 0 and env.sources[1] == catalog.kAllPhotos)
    local preview = env.preview.contents[2].value
    assert(preview:match('3 photos. TOP: 1.jpg') and preview:match('BELOW TOP: 2.jpg') and preview:match('BELOW TOP: 3.jpg'))
    assert(env.preview.contents[1].title:match('1 stacks containing 3 photos'))
end)
test('legacy whole-second and RAW-pair preferences do not override exact group defaults', function()
    local a, b = setup(); env.prefs.precision = 'second'; env.prefs.rawPairOnly = true
    a.data.dateTimeOriginal, b.data.dateTimeOriginal = 100.1, 100.9
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.prefs.groupPrecision == 'exact')
    assert(env.messages[1]:match('2 unmatched photos') and env.messages[1]:match('exact timestamp'))
end)
test('legacy RAW-pair option does not exclude three JPEGs with one timestamp', function()
    local a, b, c = setupThree(); env.prefs.rawPairOnly = true
    Plugin.run('stack')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 3)
end)
test('leave unchanged preserves every lower-photo rating in a larger stack', function()
    local a, b, c = setupThree(); env.prefs.ratingMode = 'keep'
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and a.data.rating == 5 and b.data.rating == 3 and c.data.rating == 2)
end)
test('match top updates every lower photo in a larger new stack', function()
    local a, b, c = setupThree(); env.prefs.ratingMode = 'match'
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 2 and a.data.rating == 5 and b.data.rating == 5 and c.data.rating == 5)
end)
test('fixed rating can exceed the top without changing the top or stack order', function()
    local a, b, c = setupThree(); a.data.rating, b.data.rating, c.data.rating = 3, 2, 0
    env.prefs.fixedRating = 5
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 2 and a.data.rating == 3 and b.data.rating == 5 and c.data.rating == 5)
    assert(a.data.stackPositionInFolder == 1)
end)
test('native lower-member ordering may differ while complete membership and top are verified', function()
    local a, b, c = setupThree(); env.reverseLowerOrder = true
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 2 and a.data.stackPositionInFolder == 1)
    assert(b.data.stackPositionInFolder == 3 and c.data.stackPositionInFolder == 2)
end)
test('a partial two-photo stack from a three-photo request never changes ratings', function()
    local a, b, c = setupThree(); env.stackOnlyTwo = true
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and not c.data.isInStackInFolder)
    assert(a.data.rating == 5 and b.data.rating == 3 and c.data.rating == 2)
    assert(env.messages[1]:match('expected complete stack'))
end)
test('same-size stack containing an unrelated photo fails verification without rating changes', function()
    local a, b, c = setupThree(); env.wrongStackMember = sdkPhoto(99, 0)
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and env.messages[1]:match('expected complete stack'))
end)
test('same-size selection substituting an unrelated photo is rejected before the menu', function()
    local a, b, c = setupThree(); env.hiddenPhoto = c; env.extraPhoto = sdkPhoto(99, 0)
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('Expected: 3 photos'))
end)
test('a third-member rating changed after preview stops before stacking', function()
    local a, b, c = setupThree(); env.afterPreview = function() c.data.rating = 4 end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('rating changed'))
end)
test('a third-member timestamp changed after preview stops before stacking', function()
    local a, b, c = setupThree(); env.afterPreview = function() c.data.dateTimeOriginal = 101 end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('timestamp changed'))
end)
test('all existing-stack ratings are validated before any lower rating is written', function()
    local a, b, c = setupThree(); makeStack(a, b, c)
    env.prefs.existingRatingMode = 'fixed'; env.prefs.fixedRating = 1
    env.afterPreview = function() c.data.rating = 4 end
    Plugin.run('rate')
    assert(env.executes == 0 and env.writes == 0 and b.data.rating == 3 and c.data.rating == 4)
    assert(env.messages[1]:match('rating changed'))
end)
test('duplicate stack positions after preview stop existing-stack rating', function()
    local a, b, c = setupThree(); makeStack(a, b, c)
    env.afterPreview = function() c.data.stackPositionInFolder = 1 end
    Plugin.run('rate')
    assert(env.writes == 0 and env.messages[1]:match('stack changed'))
end)
-- Capture-metadata matching regressions.
local function capture(overrides)
    local meta = { cameraModel = 'Test Camera', cameraSerialNumber = 'ABC123',
        shutterSpeed = 1/250, aperture = 5.6, isoSpeedRating = 200, focalLength = 50 }
    for key, value in pairs(overrides or {}) do meta[key] = value end
    return meta
end
local function metadataPhoto(id, overrides)
    return photo(id, { capture = capture(overrides) })
end
local function stripCapture(p)
    for _, key in ipairs(Logic.captureFields) do p.data[key] = nil end
end
local function memberIds(plan)
    local result = {}
    for _, group in ipairs(plan) do
        local ids = {}
        for _, item in ipairs(group.members) do ids[#ids + 1] = item.id end
        table.sort(ids)
        result[#result + 1] = table.concat(ids, ',')
    end
    table.sort(result)
    return table.concat(result, ';')
end

test('stripped downloads with identical timestamps do not form stacks', function()
    local photos = {}
    for i = 1, 100 do photos[i] = photo(i, { capture = {} }) end
    local plan, stats = Logic.plan(photos, options())
    assert(#plan == 0 and stats.insufficient == 100 and #stats.details == 100)
end)
test('a stripped fifth version stays out while four metadata-rich versions stack', function()
    local plan, stats = Logic.plan({ photo(1), photo(2), photo(3), photo(4), photo(5, { capture = {} }) }, options())
    assert(#plan == 1 and #plan[1].members == 4 and stats.insufficient == 1)
end)
test('different camera serials split matching timestamp photos into separate stacks', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2),
        metadataPhoto(3, { cameraSerialNumber = 'XYZ999' }), metadataPhoto(4, { cameraSerialNumber = 'XYZ999' }) }, options())
    assert(memberIds(plan) == '1,2;3,4' and stats.conflict == 0)
end)
test('two known conflicting serials never stack together', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { cameraSerialNumber = 'XYZ999' }) }, options())
    assert(#plan == 0 and stats.conflict == 2)
end)
test('camera models must match even when serials and settings agree', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { cameraModel = 'Different Camera' }) }, options())
    assert(#plan == 0 and stats.conflict == 2)
end)
test('missing camera model cannot be replaced by a shared serial', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { cameraModel = false }) }, options())
    assert(#plan == 0 and stats.insufficient == 1 and stats.single == 1)
end)
test('one missing serial is permitted when model and capture settings match', function()
    local plan = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { cameraSerialNumber = false }) }, options())
    assert(#plan == 1 and #plan[1].members == 2)
end)
test('both missing serials are permitted with matching camera model and settings', function()
    local plan = Logic.plan({ metadataPhoto(1, { cameraSerialNumber = false }), metadataPhoto(2, { cameraSerialNumber = false }) }, options())
    assert(#plan == 1)
end)
test('missing serial cannot bridge two cameras and does not block their known pairs', function()
    local photos = { metadataPhoto(1), metadataPhoto(2),
        metadataPhoto(3, { cameraSerialNumber = 'XYZ999' }), metadataPhoto(4, { cameraSerialNumber = 'XYZ999' }),
        metadataPhoto(5, { cameraSerialNumber = false }) }
    local plan, stats = Logic.plan(photos, options())
    assert(memberIds(plan) == '1,2;3,4' and stats.ambiguous == 1 and stats.details[1].photo.id == 5)
    local reverse = {}
    for i = #photos, 1, -1 do reverse[#reverse + 1] = photos[i] end
    local again, otherStats = Logic.plan(reverse, options())
    assert(memberIds(again) == memberIds(plan) and otherStats.ambiguous == 1)
end)
test('three shared settings suffice when the fourth is missing', function()
    for _, key in ipairs { 'shutterSpeed', 'aperture', 'isoSpeedRating', 'focalLength' } do
        assert(#Logic.plan({ metadataPhoto(1), metadataPhoto(2, { [key] = false }) }, options()) == 1)
    end
end)
test('two shared settings are insufficient even with matching serials', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { aperture = false, focalLength = false }) }, options())
    assert(#plan == 0 and stats.insufficient == 1)
end)
test('three settings on each photo are insufficient when only two overlap', function()
    local plan, stats = Logic.plan({ metadataPhoto(1, { aperture = false }), metadataPhoto(2, { focalLength = false }) }, options())
    assert(#plan == 0 and stats.insufficient == 2)
end)
test('each conflicting capture setting blocks a pair despite three other matches', function()
    for key, value in pairs { shutterSpeed = 1/125, aperture = 8, isoSpeedRating = 400, focalLength = 85 } do
        local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2, { [key] = value }) }, options())
        assert(#plan == 0 and stats.conflict == 2, key)
    end
end)
test('conflicting exposure profiles at one timestamp produce separate stacks', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2),
        metadataPhoto(3, { isoSpeedRating = 400 }), metadataPhoto(4, { isoSpeedRating = 400 }) }, options())
    assert(memberIds(plan) == '1,2;3,4' and stats.conflict == 0)
end)
test('missing setting cannot bridge conflicting exposures', function()
    local plan, stats = Logic.plan({ metadataPhoto(1), metadataPhoto(2),
        metadataPhoto(3, { isoSpeedRating = 400 }), metadataPhoto(4, { isoSpeedRating = 400 }),
        metadataPhoto(5, { isoSpeedRating = false }) }, options())
    assert(memberIds(plan) == '1,2;3,4' and stats.ambiguous == 1)
end)
test('small numeric serialization differences match but ISO differences do not', function()
    assert(#Logic.plan({ metadataPhoto(1), metadataPhoto(2, { shutterSpeed = 0.00400001, aperture = 5.60001, focalLength = 50.00001 }) }, options()) == 1)
    assert(#Logic.plan({ metadataPhoto(1), metadataPhoto(2, { isoSpeedRating = 200.00001 }) }, options()) == 0)
end)
test('numeric tolerance cannot chain progressively conflicting captures', function()
    local plan, stats = Logic.plan({ metadataPhoto(1, { focalLength = 50 }),
        metadataPhoto(2, { focalLength = 50 }), metadataPhoto(3, { focalLength = 50.08 }),
        metadataPhoto(4, { focalLength = 50.08 }), metadataPhoto(5, { focalLength = 50.04 }) }, options())
    assert(memberIds(plan) == '1,2;3,4' and stats.ambiguous == 1)
end)
test('unknown placeholders and invalid numeric metadata never provide matching evidence', function()
    local meta = Logic.captureMetadata { cameraModel = ' Unknown ', cameraSerialNumber = ' N/A ',
        shutterSpeed = 0, aperture = -1, isoSpeedRating = math.huge, focalLength = 0/0 }
    for _, key in ipairs(Logic.captureFields) do assert(meta[key] == nil) end
    local plan, stats = Logic.plan({ metadataPhoto(1), photo(2, { capture = meta }) }, options())
    assert(#plan == 0 and stats.insufficient == 1)
end)
test('camera model and serial whitespace and case are normalized', function()
    assert(#Logic.plan({ metadataPhoto(1), metadataPhoto(2, { cameraModel = '  TEST   CAMERA  ', cameraSerialNumber = ' abc123 ' }) }, options()) == 1)
end)
test('renamed recovered cropped resized and denoised versions retain one stack', function()
    local photos = { photo(1, { format = 'RAW', path = '/photos/original.nef' }),
        photo(2, { path = '/photos/original-edit.jpg', dimensions = { width = 1000, height = 600 } }),
        photo(3, { path = '/photos/original-Topaz Denoise.tif', format = 'TIFF' }),
        photo(4, { path = '/photos/recovered-001.jpg', fileSize = 100000 }),
        photo(5, { path = '/photos/completely-different-name.jpg', software = 'Other Software' }) }
    local plan = Logic.plan(photos, options())
    assert(#plan == 1 and #plan[1].members == 5)
end)
test('matching non-RAW versions do not require a RAW anchor', function()
    assert(#Logic.plan({ photo(1), photo(2, { format = 'TIFF' }), photo(3) }, options()) == 1)
end)
test('multiple RAW members are included with a review flag', function()
    local plan = Logic.plan({ photo(1, { format = 'RAW' }), photo(2, { format = 'DNG' }), photo(3) }, options())
    assert(#plan == 1 and plan[1].multipleRaw == true)
end)
test('large identical metadata group compares profiles instead of individual versions', function()
    local photos, checkpoints = {}, 0
    for i = 1, 10000 do photos[i] = photo(i) end
    local plan = Logic.plan(photos, options(), function() checkpoints = checkpoints + 1; return true end)
    assert(#plan == 1 and #plan[1].members == 10000 and checkpoints < 10)
end)
test('metadata planning can be canceled during profile comparisons', function()
    local photos, calls = {}, 0
    for i = 1, 100 do photos[i] = metadataPhoto(i, { cameraSerialNumber = 'serial' .. i }) end
    local plan = Logic.plan(photos, options(), function() calls = calls + 1; return calls < 2 end)
    assert(plan == nil and calls == 2)
end)
test('capture grouping conserves selected photos across matches and skip categories', function()
    local photos = { photo(1), photo(2), photo(3, { capture = {} }),
        metadataPhoto(4, { cameraSerialNumber = 'different' }), photo(5, { time = 200 }) }
    local plan, stats = Logic.plan(photos, options())
    local included = 0
    for _, group in ipairs(plan) do included = included + #group.members end
    assert(included + stats.insufficient + stats.conflict + stats.ambiguous + stats.single == #photos)
end)
test('actual command reads camera strings and numeric capture settings and excludes a stripped member', function()
    local a, b, c = setupThree(); stripCapture(c)
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and not c.data.isInStackInFolder)
    assert(#a.data.stackInFolderMembers == 2)
    local text = env.preview.contents[2].value
    assert(text:match('serial: abc123') and text:match('ISO: 200') and text:match('3.jpg: Insufficient capture metadata'))
    assert(env.preview.contents[1].title:match('1 insufficient capture metadata'))
end)
test('metadata-stripped SDK selection stops with a useful count and no menu action', function()
    local a, b = setup(); stripCapture(a); stripCapture(b)
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('2 insufficient capture metadata'))
end)
test('serial mismatch in actual command stops before menu invocation', function()
    local a, b = setup(); b.data.cameraSerialNumber = 'Different'
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('2 conflicting capture metadata'))
end)
test('capture metadata changed after preview prevents all stacking', function()
    for _, key in ipairs(Logic.captureFields) do
        local a, b = setup()
        env.afterPreview = function() b.data[key] = nil end
        Plugin.run('stack')
        assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('Capture metadata changed'), key)
    end
end)
test('serial change during selection retries prevents the native menu action', function()
    local a, b = setup(); env.ignoreSelectionRequests = 2
    env.onSleep = function() if env.elapsed >= 0.4 then b.data.cameraSerialNumber = 'Different' end end
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('Capture metadata changed'))
end)
test('capture change while catalog write access is obtained leaves all ratings untouched', function()
    local a, b, c = setupThree()
    env.beforeWrite = function() c.data.isoSpeedRating = 400 end
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and b.data.rating == 3 and c.data.rating == 2)
    assert(env.messages[1]:match('Capture metadata changed'))
end)
test('existing-stack ratings remain available for metadata-stripped photos', function()
    local a, b, c = setupThree(); stripCapture(a); stripCapture(b); stripCapture(c)
    makeStack(a,b,c); env.prefs.existingRatingMode = 'fixed'; env.prefs.fixedRating = 1
    Plugin.run('rate')
    assert(env.executes == 0 and env.writes == 2 and b.data.rating == 1 and c.data.rating == 1)
end)
test('preview flags multiple RAW members for burst-frame review', function()
    local a, b = setup(); a.data.fileFormat = 'RAW'; b.data.fileFormat = 'DNG'
    env.cancelPreview = true
    Plugin.run('stack')
    assert(env.preview.contents[2].value:match('REVIEW: multiple RAW files') and env.executes == 0)
end)
test('no-match dialog names metadata-poor photos and explains the skipped reason', function()
    local a,b = setup(); stripCapture(b)
    Plugin.run('stack')
    assert(env.messages[1]:match('2.jpg: Insufficient capture metadata') and env.executes == 0)
end)
test('grouping invariants hold for varied missing fields and conflicting profiles regardless of selection order', function()
    -- Deterministic varied samples exercise interactions among missing serials,
    -- absent settings, conflicts, and numeric-tolerance bridges.
    for sample = 1, 40 do
        local photos = {}
        for i = 1, 18 do
            local code = (i * 7 + sample * 11) % 23
            photos[i] = metadataPhoto(i, {
                cameraSerialNumber = code % 2 == 0 and 'one' or 'two',
                aperture = 5.6,
                isoSpeedRating = code % 4 == 0 and 400 or 200,
                focalLength = 50 + (code % 3) * 0.04,
            })
            local meta = photos[i].capture
            if code % 3 == 0 then meta.cameraSerialNumber = nil end
            if code % 5 == 0 then meta.aperture = nil end
            if code % 7 == 0 then meta.isoSpeedRating = nil end
            if code % 6 == 0 then meta.focalLength = nil end
        end
        local plan, stats = Logic.plan(photos, options())
        local seen, total = {}, stats.insufficient + stats.conflict + stats.ambiguous + stats.single
        for _, group in ipairs(plan) do
            assert(#group.members >= 2)
            for i, a in ipairs(group.members) do
                assert(not seen[a.id]); seen[a.id] = true; total = total + 1
                for j = 1, i - 1 do
                    assert(Logic.captureMatches(Logic.captureMetadata(a.capture), Logic.captureMetadata(group.members[j].capture)))
                end
            end
        end
        assert(total == #photos)
        local reverse = {}
        for i = #photos, 1, -1 do reverse[#reverse + 1] = photos[i] end
        local other, otherStats = Logic.plan(reverse, options())
        assert(memberIds(other) == memberIds(plan))
        assert(otherStats.insufficient == stats.insufficient and otherStats.conflict == stats.conflict
            and otherStats.ambiguous == stats.ambiguous and otherStats.single == stats.single)
    end
end)
test('many compatible unique profiles avoid a cubic ambiguity scan', function()
    local photos, checkpoints = {}, 0
    for i = 1, 200 do photos[i] = metadataPhoto(i, { shutterSpeed = 0.004 + i * 1e-8 }) end
    local plan = Logic.plan(photos, options(), function() checkpoints = checkpoints + 1; return true end)
    assert(#plan == 1 and #plan[1].members == 200 and checkpoints < 200)
end)
-- Stack audit and join suggestions use the same capture matcher.
local function reviewedStack(...)
    local members = { ... }
    return { top = members[1], members = members }
end
test('audit accepts compatible existing stacks without suggesting corrections', function()
    local result = Audit.review({ reviewedStack(photo(1),photo(2),photo(3)) }, {}, options())
    assert(result.validCount == 1 and #result.problems == 0 and #result.joins == 0)
end)
test('audit finds a conflicting lower member even when it matches the top with missing serial', function()
    local a = metadataPhoto(1, { cameraSerialNumber = false })
    local b, c = metadataPhoto(2), metadataPhoto(3, { cameraSerialNumber = 'different' })
    local result = Audit.review({ reviewedStack(a,b,c) }, {}, options())
    assert(#result.problems == 1 and result.problems[1].issues[1].reason:match('serial'))
end)
test('audit identifies different original timestamps and respects whole-second matching', function()
    local group = reviewedStack(photo(1, { time = 100.1 }),photo(2, { time = 100.9 }))
    assert(#Audit.review({ group },{},options()).problems == 1)
    assert(Audit.review({ group },{},options { precision = 'second' }).validCount == 1)
end)
test('audit flags missing capture metadata without declaring unrelated images proven', function()
    local result = Audit.review({ reviewedStack(photo(1),photo(2, { capture = {} })) },{},options())
    assert(#result.problems == 1 and result.problems[1].issues[1].reason:match('Insufficient'))
end)
test('audit flags missing timestamps videos and virtual copies under the current rules', function()
    for _, change in ipairs { {time = false}, { format = 'VIDEO' }, { virtual = true } } do
        assert(#Audit.review({ reviewedStack(photo(1),photo(2,change)) },{},options()).problems == 1)
    end
end)
test('audit flags cross-folder membership and proposes only supported subgroups', function()
    local result = Audit.review({ reviewedStack(photo(1),photo(2, { folder = '/other' })) },{},options())
    assert(#result.problems == 1 and #result.problems[1].subgroups == 0)
end)
test('audit proposes separate compatible subgroups without mutating existing stack records', function()
    local a,b,c,d = photo(1,{stacked=true}),photo(2,{stacked=true}),metadataPhoto(3,{isoSpeedRating=400}),metadataPhoto(4,{isoSpeedRating=400})
    c.stacked,d.stacked = true,true
    local result = Audit.review({reviewedStack(a,b,c,d)},{},options())
    assert(#result.problems == 1 and memberIds(result.problems[1].subgroups) == '1,2;3,4')
    assert(a.stacked and b.stacked and c.stacked and d.stacked)
end)
test('a selected unstacked version can join a compatible reviewed stack', function()
    local group = reviewedStack(photo(1),photo(2))
    local result = Audit.review({group},{photo(3)},options())
    assert(#result.joins == 1 and result.joins[1].targets[1] == group and not result.joins[1].ambiguous)
end)
test('join suggestions require matching every member and exclude invalid target stacks', function()
    local valid = reviewedStack(metadataPhoto(1,{cameraSerialNumber=false}),metadataPhoto(2))
    local result = Audit.review({valid},{metadataPhoto(3,{cameraSerialNumber='different'})},options())
    assert(result.validCount == 1 and #result.joins == 0)
    local invalid = reviewedStack(photo(4),metadataPhoto(5,{isoSpeedRating=400}))
    assert(#Audit.review({invalid},{photo(6)},options()).joins == 0)
end)
test('join suggestions reject stripped metadata videos virtual copies and missing times', function()
    local group = reviewedStack(photo(1),photo(2))
    local result = Audit.review({group},{photo(3,{capture={}}),photo(4,{format='VIDEO'}),photo(5,{virtual=true}),photo(6,{time=false})},options())
    assert(#result.joins == 0 and #result.unmatched == 4)
end)
test('join suggestions respect capture timestamp and folder boundaries', function()
    local group = reviewedStack(photo(1),photo(2))
    local result = Audit.review({group},{photo(3,{time=101}),photo(4,{folder='/other'})},options())
    assert(#result.joins == 0 and #result.unmatched == 2)
end)
test('multiple possible target stacks are explicitly ambiguous', function()
    local group1 = reviewedStack(photo(1),photo(2))
    local group2 = reviewedStack(metadataPhoto(3,{cameraSerialNumber='other'}),metadataPhoto(4,{cameraSerialNumber='other'}))
    local result = Audit.review({group1,group2},{metadataPhoto(5,{cameraSerialNumber=false})},options())
    assert(#result.joins == 1 and #result.joins[1].targets == 2 and result.joins[1].ambiguous)
end)
test('join alternatives that conflict with each other are marked instead of combined', function()
    local group = reviewedStack(metadataPhoto(1,{cameraSerialNumber=false}),metadataPhoto(2,{cameraSerialNumber=false}))
    local result = Audit.review({group},{photo(3),metadataPhoto(4,{cameraSerialNumber='other'})},options())
    assert(#result.joins == 2 and result.joins[1].competing and result.joins[2].competing)
end)
test('compatible join candidates are not falsely flagged as alternatives', function()
    local result = Audit.review({reviewedStack(photo(1),photo(2))},{photo(3),photo(4)},options())
    assert(#result.joins == 2 and not result.joins[1].competing and not result.joins[2].competing)
end)
test('audit and joins are independent of selection order', function()
    local first,second = reviewedStack(photo(1),photo(2)),reviewedStack(photo(3),photo(4))
    local a = Audit.review({first,second},{photo(5),photo(6)},options())
    local b = Audit.review({second,first},{photo(6),photo(5)},options())
    assert(a.joins[1].photo.id == b.joins[1].photo.id and a.joins[1].targets[1].top.id == b.joins[1].targets[1].top.id)
end)
test('large audit groups reuse capture profiles and remain cancelable', function()
    local group,loose = {members={}},{}
    for i = 1, 10000 do group.members[i] = photo(i); loose[i] = photo(i+10000) end
    group.top = group.members[1]
    local result = Audit.review({group},loose,options())
    assert(result.validCount == 1 and #result.joins == 10000)
    local canceled = Audit.review({group},loose,options(),function() return false end)
    assert(canceled == nil)
end)
test('reviewing a collapsed questionable stack includes hidden members without changing anything', function()
    local a,b = setup(); b.data.isoSpeedRating = 400; makeStack(a,b)
    env.selection,env.active,env.sources = {a},a,{catalog.kAllPhotos}
    Plugin.run('review')
    local p = env.preview.contents.bind_to_object
    assert(p.card1Photo == a and p.card2Photo == b and p.diagnosis == 'Recommend Breaking')
    assert(p.details:match('Conflicting isoSpeedRating'))
    assert(not env.keywordAdds and not env.keywordCreates and env.writes == 0 and env.executes == 0)
    assert(env.selectionCalls == 0 and #env.sourceChanges == 0 and #env.selection == 1)
end)
test('selecting multiple members audits their stack once', function()
    local a,b = setup(); b.data.isoSpeedRating = 400; makeStack(a,b)
    Plugin.run('review')
    assert(env.preview.contents[1].title:match('Remaining: 1 to break, 0 to add to %(1 stacks%)'))
end)
test('selecting a lower member shows the actual top and every hidden member', function()
    local a,b,c = setupThree(); c.data.aperture = 8; makeStack(a,b,c)
    env.selection,env.active = {b},b; Plugin.run('review')
    local p = env.preview.contents.bind_to_object
    assert(p.card1Photo == a and p.card2Photo == b and p.card3Photo == c and env.active == b)
end)
test('join preview preserves all membership and shows the actual target top', function()
    local a,b,c = setupThree(); makeStack(a,b); env.selection,env.active = {b,c},b
    Plugin.run('review')
    assert(not c.data.isInStackInFolder and #a.data.stackInFolderMembers == 2 and env.executes == 0 and env.writes == 0)
    assert(env.preview.contents.bind_to_object.details:match('TARGET TOP: 1.jpg'))
    assert(env.preview.contents[1].title:match('0 to break, 1 to add to'))
end)
test('unrepresented catalog stacks are not searched for join matches', function()
    local a,b,c = setupThree(); makeStack(a,b); env.selection,env.active = {c},c
    Plugin.run('review')
    assert(env.preview.contents[1].title:match('Remaining: 0 to break, 0 to add to'))
    assert(env.executes == 0)
end)
test('valid stacks without additions finish with no recommendations', function()
    local a,b = setup(); makeStack(a,b); Plugin.run('review')
    assert(env.preview.actionVerb == 'Close Review' and env.preview.contents.bind_to_object.diagnosis == 'Other')
    assert(not env.keywordCreates and not env.keywordAdds)
end)
test('review preview cancellation makes no catalog changes', function()
    local a,b = setup(); b.data.aperture = 8; makeStack(a,b); env.cancelPreview = true
    Plugin.run('review'); assert(not env.keywordCreates and not env.keywordAdds and env.executes == 0 and env.writes == 0)
end)
test('canceling review settings prevents the analysis preview', function()
    setup(); env.cancelSettings = true; Plugin.run('review'); assert(not env.preview)
end)
test('unreadable membership is counted but never becomes an actionable recommendation', function()
    local a,b = setup(); a.data.isInStackInFolder = true; a.data.stackInFolderMembers = {a,b}
    a.data.stackPositionInFolder,b.data.stackPositionInFolder = 1,1; Plugin.run('review')
    assert(env.preview.contents[1].title:match('Unreadable: 1'))
    assert(not env.preview.contents.bind_to_object.canSkip and env.executes == 0)
end)
test('review empty selection does not process the filmstrip', function()
    setup(); env.active = nil; Plugin.run('review'); assert(env.messages[1]:match('Select stacks'))
end)
test('cancellation during review scan prevents preview and writes', function()
    local a,b = setup(); makeStack(a,b); env.canceled = true; Plugin.run('review')
    assert(not env.preview and not env.keywordCreates and not env.keywordAdds)
end)
test('ambiguous join preview lists every target without merging stacks', function()
    local a,b,c = setupThree(); local d,e = sdkPhoto(4,0),sdkPhoto(5,0)
    d.data.cameraSerialNumber,e.data.cameraSerialNumber = 'other','other'; c.data.cameraSerialNumber = nil
    makeStack(a,b);makeStack(d,e); env.selection,env.active = {a,d,c},a; Plugin.run('review')
    assert(env.preview.contents.bind_to_object.details:match('AMBIGUOUS'))
    assert(not c.data.isInStackInFolder and env.executes == 0 and not env.keywordAdds)
end)
local function namedPhoto(id, fraction, suffix)
    return photo(id, { path = '/photos/2025-11-07 19-12-29 ' .. fraction .. ' Canon EOS R5m2' .. (suffix or '.CR3') })
end

test('filename capture prefix preserves all four subsecond digits', function()
    assert(Logic.filenameTimestamp(namedPhoto(1,'9300')) == '2025-11-07 19-12-29 9300')
    assert(Logic.filenameTimestamp(namedPhoto(1,'0001')) == '2025-11-07 19-12-29 0001')
end)
test('matching structured filenames ignore extensions camera text and appended qualifiers', function()
    local a = namedPhoto(1,'9300')
    for _, suffix in ipairs { '-edit.jpg', '-Topaz Denoise (2).tif', ' recovered 7a.JPEG', ' (1).dng', '_123XYZ.jpg' } do
        assert(#Logic.plan({a,namedPhoto(2,'9300',suffix)},options()) == 1)
    end
    local b = photo(2, {path='/photos/2025-11-07 19-12-29 9300 completely different text.jpg'})
    assert(#Logic.plan({a,b},options()) == 1)
end)
test('different structured subseconds block a match even when Lightroom timestamps agree', function()
    local plan,stats = Logic.plan({namedPhoto(1,'9300'),namedPhoto(2,'9301')},options())
    assert(#plan == 0 and stats.conflict == 2 and stats.details[1].reason:match('filename capture timestamp'))
end)
test('structured filename date and time must agree as well as subsecond', function()
    local a = namedPhoto(1,'9300')
    for _, path in ipairs { '/photos/2025-11-08 19-12-29 9300 Canon.jpg', '/photos/2025-11-07 19-12-30 9300 Canon.jpg' } do
        assert(#Logic.plan({a,photo(2,{path=path})},options()) == 0)
    end
end)
test('a differently named version remains eligible through metadata alone', function()
    assert(#Logic.plan({namedPhoto(1,'9300'),photo(2,{path='/photos/recovered-completely-renamed.jpg'})},options()) == 1)
    assert(#Logic.plan({photo(1),photo(2)},options()) == 1)
end)
test('matching filenames cannot override conflicting or missing metadata', function()
    local a,b = namedPhoto(1,'9300'),namedPhoto(2,'9300')
    b.capture.cameraSerialNumber = 'different'
    assert(#Logic.plan({a,b},options()) == 0)
    b.capture = {}
    assert(#Logic.plan({a,b},options()) == 0)
end)
test('unstructured filename cannot bridge two conflicting structured originals', function()
    local a,b = namedPhoto(1,'9300'),namedPhoto(2,'9300')
    local c,d = namedPhoto(3,'9500'),namedPhoto(4,'9500')
    local result,stats = Logic.plan({a,b,c,d,photo(5)},options())
    assert(memberIds(result) == '1,2;3,4' and stats.ambiguous == 1)
    local reverse = Logic.plan({photo(5),d,c,b,a},options())
    assert(memberIds(reverse) == memberIds(result))
end)
test('structured filename veto remains active with whole-second matching', function()
    local a,b = namedPhoto(1,'9300'),namedPhoto(2,'9500')
    a.time,b.time=100.93,100.95
    assert(#Logic.plan({a,b},options{precision='second'}) == 0)
end)
test('filename parser validates dates times and exactly four fraction digits', function()
    for _, name in ipairs {
        '2025-02-29 19-12-29 9300 Canon.jpg','2025-13-07 19-12-29 9300 Canon.jpg',
        '2025-11-00 19-12-29 9300 Canon.jpg','2025-11-07 24-12-29 9300 Canon.jpg',
        '2025-11-07 19-60-29 9300 Canon.jpg','2025-11-07 19-12-60 9300 Canon.jpg',
        '2025-11-07 19-12-29 930 Canon.jpg','2025-11-07 19-12-29 93000 Canon.jpg',
        'prefix 2025-11-07 19-12-29 9300 Canon.jpg',
    } do assert(Logic.filenameTimestamp{ name=name } == nil,name) end
    assert(Logic.filenameTimestamp{name='2024-02-29 19-12-29 9300 Canon.jpg'})
    assert(Logic.filenameTimestamp{name='2000-02-29 19-12-29 9300 Canon.jpg'})
    assert(not Logic.filenameTimestamp{name='1900-02-29 19-12-29 9300 Canon.jpg'})
end)
test('underscore separators and direct numeric copy suffixes are recognized', function()
    assert(Logic.filenameTimestamp{name='2025-11-07_19-12-29_9300_Canon_2.jpg'} == '2025-11-07 19-12-29 9300')
    assert(Logic.filenameTimestamp{name='2025-11-07 19-12-29 9300 (2).jpg'} == '2025-11-07 19-12-29 9300')
end)
test('audit flags structured timestamp conflicts and suggests correct subgroups', function()
    local result=Audit.review({reviewedStack(namedPhoto(1,'9300'),namedPhoto(2,'9300'),namedPhoto(3,'9500'),namedPhoto(4,'9500'))},{},options())
    assert(#result.problems == 1 and result.problems[1].issues[1].reason:match('filename capture timestamp'))
    assert(memberIds(result.problems[1].subgroups)=='1,2;3,4')
end)
test('join checks every structured member even if the top uses a different naming convention', function()
    local group=reviewedStack(photo(1),namedPhoto(2,'9300'))
    local result=Audit.review({group},{namedPhoto(3,'9500')},options())
    assert(result.validCount == 1 and #result.joins == 0)
    assert(#Audit.review({group},{namedPhoto(3,'9300')},options()).joins == 1)
end)
test('join suggestions still accept renamed candidates when filename evidence is absent', function()
    local group=reviewedStack(namedPhoto(1,'9300'),namedPhoto(2,'9300'))
    assert(#Audit.review({group},{photo(3)},options()).joins == 1)
end)
test('join alternatives include candidates with conflicting filename subseconds', function()
    local result=Audit.review({reviewedStack(photo(1),photo(2))},{namedPhoto(3,'9300'),namedPhoto(4,'9500')},options())
    assert(#result.joins == 2 and result.joins[1].competing and result.joins[2].competing)
end)
test('actual stacking command rejects different structured subseconds before menu invocation', function()
    local a,b=setup()
    a.data.path=namedPhoto(1,'9300').path; b.data.path=namedPhoto(2,'9500').path
    Plugin.run('stack')
    assert(env.executes == 0 and env.writes == 0 and env.messages[1]:match('filename capture timestamp'))
end)
test('actual stacking accepts edited suffixes with matching structured prefixes', function()
    local a,b=setup()
    a.data.path=namedPhoto(1,'9300').path; b.data.path=namedPhoto(2,'9300','-Topaz Denoise (2).jpg').path
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 1 and env.preview.contents[2].value:match('filename time: 2025%-11%-07 19%-12%-29 9300'))
end)
test('structured prefix renaming after preview stops new stacking', function()
    local a,b=setup()
    a.data.path=namedPhoto(1,'9300').path; b.data.path=namedPhoto(2,'9300').path
    env.afterPreview=function() b.data.path=namedPhoto(2,'9500').path end
    Plugin.run('stack')
    assert(env.executes == 0 and env.messages[1]:match('filename capture timestamp changed'))
end)
test('actual review diagnoses a filename timestamp conflict and rejects its join target', function()
    local a,b,c=setupThree(); a.data.path=namedPhoto(1,'9300').path; b.data.path=namedPhoto(2,'9500').path
    makeStack(a,b); Plugin.run('review')
    assert(env.preview.contents.bind_to_object.diagnosis == 'Recommend Breaking' and env.executes == 0)
    assert(env.preview.contents.bind_to_object.details:match('Conflicting filename capture timestamp'))
end)
local Review = require 'Review'
local function findControl(view, title)
    if view.title == title and view.action then return view end
    for _, child in ipairs(view) do
        local found = findControl(child, title)
        if found then return found end
    end
end
local function controlsOfType(view, kind, result)
    result = result or {}
    if view._kind == kind then result[#result + 1] = view end
    for _, child in ipairs(view) do controlsOfType(child, kind, result) end
    return result
end

test('visual queue groups multiple candidates with each target and puts problems first', function()
    local bad = reviewedStack(photo(1), metadataPhoto(2, { isoSpeedRating = 400 }))
    local good = reviewedStack(photo(3),photo(4))
    local other = reviewedStack(photo(5),photo(6))
    local result = Audit.review({good,bad,other},{photo(7),photo(8)},options())
    local pages = Review.reviewPages(result,{})
    assert(#pages == 3 and pages[1].group == bad and pages[1].problem)
    assert(#pages[2].entries == 4 and #pages[3].entries == 4)
    assert(pages[2].entries[3].role == 'Possible addition' and pages[2].entries[4].item.id == 8)
    assert(pages[2].entries[3].join.ambiguous and #pages[2].joins == 2)
end)
test('visual queue excludes valid stacks without joins and unreadable members', function()
    local good = reviewedStack(photo(1),photo(2))
    local unreadable = photo(3)
    local pages = Review.reviewPages(Audit.review({good},{},options()),{unreadable})
    assert(#pages == 0)
end)
test('visual preview binds Lightroom thumbnails for hidden members and join candidate', function()
    local a,b,c = setupThree(); makeStack(a,b)
    b.data.dimensions = {width=6000,height=4000}; b.data.fileSize = 42500000
    env.selection = {a,c}; env.cancelPreview = true
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card1Photo == a and p.card2Photo == b and p.card3Photo == c)
        assert(p.card1Role == 'Existing stack top' and p.card2Role == 'Existing member 2' and p.card3Role == 'Possible addition')
        assert(p.card2Metadata:match('^Pixel dimensions: 6000 x 4000 px\nFile size: 42.50 MB\n'))
        assert(p.card3Metadata:match('ISO: 200') and p.card3Metadata:match('File size: unknown'))
        assert(not p.card2Metadata:match('Serial:'))
        assert(#controlsOfType(dialog.contents,'catalog_photo') == 6 and not p.card4Visible and not p.card5Visible and not p.card6Visible)
    end
    Plugin.run('review')
    assert(not env.keywordAdds and env.selectionCalls == 0 and env.executes == 0)
end)
test('six thumbnails page larger stacks and reset without stale images', function()
    local a,b,c = setupThree(); local d,e,f,g,h = sdkPhoto(4,0),sdkPhoto(5,0),sdkPhoto(6,0),sdkPhoto(7,0),sdkPhoto(8,0)
    makeStack(a,b,c,d,e,f,g,h); b.data.aperture = 8
    local i,j = sdkPhoto(9,0),sdkPhoto(10,0); j.data.isoSpeedRating = 400; makeStack(i,j)
    env.selection = {a,i}; env.cancelPreview = true
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card1Photo == a and p.card6Photo == f and p.card6Visible and p.canNextPhotos)
        findControl(dialog.contents,'Next Photos').action()
        assert(p.card1Photo == g and p.card2Photo == h and not p.card3Visible and not p.card6Visible)
        assert(p.canPreviousPhotos and not p.canNextPhotos and p.photoHeading:match('7–8 of 8'))
        findControl(dialog.contents,'Next Photos').action(); assert(p.card1Photo == g)
        findControl(dialog.contents,'Next Stack').action()
        assert(p.card1Photo == i and p.card2Photo == j and not p.card3Visible)
        assert(not p.canPreviousPhotos and not p.canNextPhotos and p.heading:match('Recommendation 2 of 2'))
        findControl(dialog.contents,'Previous Stack').action()
        assert(p.card1Photo == a and p.card6Visible and not p.canPreviousPhotos)
        findControl(dialog.contents,'Previous Photos').action(); assert(p.card1Photo == a)
    end
    Plugin.run('review'); assert(not env.keywordAdds and #env.messages == 0)
end)
test('ambiguous candidates appear beside each complete target with other-target warnings', function()
    local a,b,c = setupThree(); makeStack(a,b)
    local d,e = sdkPhoto(4,1),sdkPhoto(5,1); makeStack(d,e)
    env.selection = {a,d,c}; env.cancelPreview = true
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card3Photo == c and p.details:match('AMBIGUOUS') and p.details:match('4.jpg'))
        p.stackChoice = 2
        assert(p.card1Photo == d and p.card2Photo == e and p.card3Photo == c and p.details:match('1.jpg'))
    end
    Plugin.run('review'); assert(not env.keywordAdds and env.selectionCalls == 0)
end)
test('empty visual queue has no thumbnail renderer or active navigation', function()
    setup(); env.cancelPreview = true
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.heading == 'Review complete — no remaining recommendations' and p.details:match('No stacks in this selection'))
        assert(not p.canPrevious and not p.canNext and not p.canPreviousPhotos and not p.canNextPhotos)
        assert(#controlsOfType(dialog.contents,'catalog_photo') == 0)
        findControl(dialog.contents,'Next Stack').action()
        assert(not p.canSkip and not p.canBreak and not p.canAdd and not findControl(dialog.contents,'Next Photos'))
    end
    Plugin.run('review'); assert(not env.keywordAdds and #env.messages == 0)
end)
test('visual metadata retains exact filename subsecond and shows missing capture values', function()
    local a,b = setup(); makeStack(a,b)
    a.data.path = namedPhoto(1,'9300').path; b.data.path = namedPhoto(2,'9301').path
    a.data.dateTimeOriginal,b.data.dateTimeOriginal = 100.125,100.125
    b.data.cameraSerialNumber = nil; env.cancelPreview = true
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card1Metadata:match('Catalog subsecond: 0.125 s'))
        assert(p.card1Metadata:match('2025%-11%-07 19%-12%-29 9300') and p.card2Metadata:match('9301'))
        assert(not p.card2Metadata:match('Serial:') and p.card1Metadata:match('Shutter: 1/250 s'))
        assert(p.details:match('Conflicting filename capture timestamp'))
    end
    Plugin.run('review'); assert(not env.keywordAdds and #env.messages == 0)
end)

local function approveOnce(title, before, after)
    env.onPreview = function(dialog)
        if env.reviewPreviews == 1 then
            if before then before(dialog.contents.bind_to_object,dialog) end
            local button = findControl(dialog.contents,title)
            assert(button)
            button.action(button)
        else
            if after then after(dialog.contents.bind_to_object,dialog) end
            env.modalResult = 'cancel'
        end
    end
end
local function brokenFamilies()
    local a,b,c = setupThree(); local d = sdkPhoto(4,2)
    a.data.path,b.data.path = namedPhoto(1,'9300').path,namedPhoto(2,'9300').path
    c.data.path,d.data.path = namedPhoto(3,'9500').path,namedPhoto(4,'9500').path
    makeStack(a,b,c,d); env.selection = {a}; env.sources = {catalog.kAllPhotos}
    return a,b,c,d
end

test('review diagnoses breaking adding and other with concrete proposed behavior', function()
    local invalid = reviewedStack(photo(1),metadataPhoto(2,{isoSpeedRating=400}))
    local valid = reviewedStack(photo(3),photo(4))
    local pages = Review.reviewPages(Audit.review({invalid,valid},{photo(5)},options()),{photo(6)})
    local diagnosis, explanation = Review.diagnosis(pages[1])
    assert(diagnosis == 'Recommend Breaking' and explanation:match('Unstack all 2 photos'))
    assert(Review.diagnosis(pages[2]) == 'Recommend Adding' and Review.diagnosis(nil) == 'Other')
    assert(Review.diagnosis(nil) == 'Other')
end)
test('Approve Breaking immediately separates filename families and reopens updated review', function()
    local a,b,c,d = brokenFamilies()
    approveOnce('Approve Breaking',function(p)
        assert(p.diagnosis == 'Recommend Breaking' and p.canBreak and not p.canAdd)
        assert(p.operationDescription:match('2 compatible stacks %(2 %+ 2 photos%)'))
    end,function(p) assert(p.diagnosis == 'Other' and not p.canBreak) end)
    Plugin.run('review')
    assert(env.executes == 3 and env.reviewPreviews == 2 and not env.keywordAdds and env.writes == 0)
    assert(#a.data.stackInFolderMembers == 2 and a.data.stackInFolderMembers[1] == a)
    assert(#c.data.stackInFolderMembers == 2 and c.data.stackInFolderMembers[1] == c)
    assert(a.data.rating == 5 and b.data.rating == 3 and c.data.rating == 2 and d.data.rating == 2)
end)
test('breaking preserves the existing top even when another compatible member has a higher rating', function()
    local a,b,c,d = brokenFamilies(); a.data.rating,b.data.rating = 1,5
    approveOnce('Approve Breaking'); Plugin.run('review')
    assert(a.data.stackInFolderMembers[1] == a and a.data.rating == 1 and b.data.rating == 5)
end)
test('breaking leaves unmatched members unstacked without losing compatible versions', function()
    local a,b,c = setupThree(); c.data.isoSpeedRating = 400; makeStack(a,b,c)
    approveOnce('Approve Breaking'); Plugin.run('review')
    assert(env.executes == 2 and #a.data.stackInFolderMembers == 2 and not c.data.isInStackInFolder)
    assert(env.reviewPreviews == 2 and not env.keywordAdds)
end)
test('Approve Adding immediately adds a version and preserves target top and all ratings', function()
    local a,b,c = setupThree(); makeStack(a,b); env.sources = {catalog.kAllPhotos}
    c.data.rating = 5
    approveOnce('Approve Adding',function(p)
        assert(p.diagnosis == 'Recommend Adding' and p.canAdd and not p.canBreak and p.additionChoice == -1)
    end,function(p) assert(p.diagnosis == 'Other' and not p.canAdd and not p.canSkip) end)
    Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 3 and c.data.stackInFolderMembers[1] == a)
    assert(c.data.rating == 5 and a.data.rating == 5 and b.data.rating == 3 and env.writes == 0 and not env.keywordAdds)
end)
test('Approve Adding can apply several mutually compatible versions together', function()
    local a,b,c = setupThree(); local d = sdkPhoto(4,0); makeStack(a,b); env.selection = {a,c,d}
    approveOnce('Approve Adding'); Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 4 and d.data.stackInFolderMembers[1] == a)
end)
test('choosing one addition leaves the other candidate unstacked for later approval', function()
    local a,b,c = setupThree(); local d = sdkPhoto(4,0); makeStack(a,b); env.selection = {a,c,d}
    approveOnce('Approve Adding',function(p) p.additionChoice = 1 end)
    Plugin.run('review')
    assert(env.executes == 1 and c.data.isInStackInFolder and not d.data.isInStackInFolder)
    assert(env.preview.contents.bind_to_object.diagnosis == 'Recommend Adding')
end)
test('ambiguous candidate requires choosing its displayed target and cannot be added twice', function()
    local a,b,c = setupThree(); local d,e = sdkPhoto(4,1),sdkPhoto(5,1); makeStack(a,b); makeStack(d,e)
    env.selection = {a,d,c}
    approveOnce('Approve Adding',function(p)
        assert(not p.canAdd and p.additionChoice == 0)
        p.additionChoice = 1; assert(p.canAdd)
    end)
    Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 3 and #d.data.stackInFolderMembers == 2)
    assert(env.preview.contents.bind_to_object.diagnosis == 'Other')
end)
test('conflicting alternatives require an individual choice then reanalysis removes the incompatible alternative', function()
    local a,b,c = setupThree(); local d = sdkPhoto(4,0)
    a.data.cameraSerialNumber,b.data.cameraSerialNumber = nil,nil
    d.data.cameraSerialNumber = 'DIFFERENT'; makeStack(a,b); env.selection = {a,c,d}
    approveOnce('Approve Adding',function(p)
        assert(not p.canAdd and #p.additionItems == 3); p.additionChoice = 1
    end)
    Plugin.run('review')
    assert(c.data.isInStackInFolder and not d.data.isInStackInFolder and env.executes == 1)
    assert(env.preview.contents.bind_to_object.diagnosis == 'Other')
end)
test('immediate review actions are disabled on Windows without blocking metadata preview', function()
    local a,b = setup(); b.data.aperture = 8; makeStack(a,b); _G.MAC_ENV = false
    env.cancelPreview = true; env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.diagnosis == 'Recommend Breaking' and not p.canBreak and not p.canAdd)
        local button = findControl(dialog.contents,'Approve Breaking'); button.action(button)
    end
    Plugin.run('review'); _G.MAC_ENV = true
    assert(env.executes == 0 and a.data.isInStackInFolder and not env.keywordAdds)
end)
test('collection review cannot run immediate folder-stack actions', function()
    local a,b = setup(); b.data.aperture = 8; makeStack(a,b); env.sources = {'collection'}
    env.cancelPreview = true; env.onPreview = function(dialog) assert(not dialog.contents.bind_to_object.canBreak) end
    Plugin.run('review'); assert(env.executes == 0 and a.data.isInStackInFolder)
end)
test('capture changes after approval stop before sending any native command and refresh review', function()
    local a,b,c = setupThree(); makeStack(a,b)
    approveOnce('Approve Adding')
    env.afterPreview = function() c.data.isoSpeedRating = 400 end
    Plugin.run('review')
    assert(env.executes == 0 and not c.data.isInStackInFolder and env.reviewPreviews == 2)
    assert(env.messages[1]:match('Capture metadata changed') and not env.keywordAdds)
end)
test('source changes during selection retries stop before adding approved candidate', function()
    local a,b,c = setupThree(); makeStack(a,b); approveOnce('Approve Adding')
    env.onSleep = function() if env.selectionCalls > 0 then env.sources = {'collection'} end end
    Plugin.run('review')
    assert(env.executes == 0 and not c.data.isInStackInFolder and env.messages[1]:match('active source changed'))
end)
test('candidate unexpectedly joining another stack before native command is rejected', function()
    local a,b,c = setupThree(); makeStack(a,b); approveOnce('Approve Adding')
    env.onSleep = function() if env.selectionCalls > 0 then c.data.isInStackInFolder = true end end
    Plugin.run('review'); assert(env.executes == 0 and env.messages[1]:match('join candidate was stacked'))
end)
test('review unstack command failure preserves original membership and never regroups', function()
    local a,b,c,d = brokenFamilies(); env.commandFails = true; approveOnce('Approve Breaking')
    Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 4 and env.messages[1]:match('could not run Unstack'))
end)
test('unstack verification failure stops before any new stacks', function()
    local a,b,c,d = brokenFamilies(); env.noUnstack = true; approveOnce('Approve Breaking')
    Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 4 and env.messages[1]:match('did not verify'))
end)
test('partial break keeps verified subgroup and refreshes remaining unstacked photos after failure', function()
    local a,b,c,d = brokenFamilies(); env.failCommandNumber = 3; approveOnce('Approve Breaking')
    Plugin.run('review')
    assert(env.executes == 3 and #a.data.stackInFolderMembers == 2 and not c.data.isInStackInFolder and not d.data.isInStackInFolder)
    assert(env.reviewPreviews == 2 and env.messages[1]:match('Completed changes remain'))
end)
test('metadata changing immediately after unstack prevents regrouping and remains reviewable', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterNative = function(command) if command:match("'Unstack'$" ) then b.data.aperture = 8 end end
    Plugin.run('review')
    assert(env.executes == 1 and not a.data.isInStackInFolder and not b.data.isInStackInFolder)
    assert(env.reviewPreviews == 2 and env.messages[1]:match('Capture metadata changed'))
end)
test('incomplete native addition is not reported as completed', function()
    local a,b,c = setupThree(); makeStack(a,b); env.stackOnlyTwo = true; approveOnce('Approve Adding')
    Plugin.run('review')
    assert(env.executes == 1 and not c.data.isInStackInFolder and env.messages[1]:match('did not verify'))
end)
test('request builder rejects all ambiguous alternatives and invalid diagnosis actions', function()
    local group = reviewedStack(photo(1),photo(2))
    local page = {group=group, joins={{photo=photo(3),ambiguous=true}},entries={}}
    assert(not pcall(Review.requestForPage,page,'add',-1))
    assert(not pcall(Review.requestForPage,page,'add',0))
    assert(not pcall(Review.requestForPage,page,'break'))
    assert(Review.requestForPage(page,'add',1).candidates[1].id == 3)
end)

test('refresh retains other original stacks after an action changes Lightroom selection', function()
    local a,b,c,d = brokenFamilies()
    local e,f = sdkPhoto(5,1),sdkPhoto(6,1); f.data.aperture = 8; makeStack(e,f)
    env.selection = {a,e}; approveOnce('Approve Breaking',nil,function(p)
        assert(p.diagnosis == 'Recommend Breaking' and p.card1Photo == e)
    end)
    Plugin.run('review')
    assert(env.executes == 3 and #e.data.stackInFolderMembers == 2 and env.reviewPreviews == 2)
    assert(env.preview.contents[1].title:match('Remaining: 1 to break, 0 to add to') and env.preview.contents[1].title:match('Approved: 1'))
end)
test('cancellation after unstack retains that change and sends no regrouping commands', function()
    local a,b,c,d = brokenFamilies(); env.cancelAfter = 1; approveOnce('Approve Breaking')
    Plugin.run('review')
    assert(env.executes == 1 and not a.data.isInStackInFolder and not b.data.isInStackInFolder and not c.data.isInStackInFolder and not d.data.isInStackInFolder)
    assert(not env.keywordAdds and env.writes == 0)
end)

test('collapsed four-member stack breaks using only its top before regrouping all families', function()
    local a,b,c,d = brokenFamilies(); env.hideCollapsedMembers = true
    for _, item in ipairs {a,b,c,d} do item.data.stackInFolderIsCollapsed = true end
    approveOnce('Approve Breaking'); Plugin.run('review')
    assert(env.executes == 3 and #env.messages == 0)
    assert(#env.commandSelections[1] == 1 and env.commandSelections[1][1] == a)
    assert(#a.data.stackInFolderMembers == 2 and a.data.stackInFolderMembers[2] == b)
    assert(#c.data.stackInFolderMembers == 2 and c.data.stackInFolderMembers[2] == d)
    assert(a.data.rating == 5 and b.data.rating == 3 and c.data.rating == 2 and d.data.rating == 2)
    assert(env.preview.contents[1].title:match('Remaining: 0 to break, 0 to add to') and env.preview.contents[1].title:match('Approved: 1'))
end)
test('collapsed target adds using its top and candidate while retaining hidden existing members', function()
    local a,b,c = setupThree(); makeStack(a,b); env.selection = {a,c}; env.hideCollapsedMembers = true
    a.data.stackInFolderIsCollapsed,b.data.stackInFolderIsCollapsed = true,true
    approveOnce('Approve Adding'); Plugin.run('review')
    assert(env.executes == 1 and #env.messages == 0)
    assert(#env.commandSelections[1] == 2 and env.commandSelections[1][1] == a and env.commandSelections[1][2] == c)
    assert(#a.data.stackInFolderMembers == 3 and a.data.stackInFolderMembers[2] == b and c.data.stackInFolderMembers[1] == a)
end)
test('an unexpected selected photo still prevents top-only Unstack', function()
    local a,b,c,d = brokenFamilies(); env.extraPhoto = sdkPhoto(99,0)
    approveOnce('Approve Breaking'); Plugin.run('review')
    assert(env.executes == 0 and #a.data.stackInFolderMembers == 4 and env.messages[1]:match('Expected: 1 photos'))
end)
test('a changed top prevents approval even when the original photo is selectable', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterPreview = function() makeStack(b,a,c,d) end
    Plugin.run('review'); assert(env.executes == 0 and env.messages[1]:match('reviewed stack changed'))
end)
test('a changed filename subsecond after review approval prevents any native command', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterPreview = function() b.data.path = namedPhoto(2,'9600').path end
    Plugin.run('review'); assert(env.executes == 0 and env.messages[1]:match('filename capture timestamp changed'))
end)
test('skip removes one recommendation immediately without rescanning or changing the catalog', function()
    local a,b,c,d = brokenFamilies(); local e,f = sdkPhoto(5,0),sdkPhoto(6,0); f.data.aperture = 8; makeStack(e,f)
    env.selection = {a,e}; local yields, before = 0
    env.onYield = function() yields = yields + 1 end
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        if env.reviewPreviews == 1 then
            assert(p.card1Photo == a and dialog.contents[1].title:match('Remaining: 2 to break'))
            before = yields
            local button = findControl(dialog.contents,'Skip Stack'); button.action(button)
        else
            assert(p.card1Photo == e and dialog.contents[1].title:match('Remaining: 1 to break') and dialog.contents[1].title:match('Skipped: 1'))
            assert(yields == before)
            env.modalResult = 'cancel'
        end
    end
    Plugin.run('review')
    assert(env.executes == 0 and env.selectionCalls == 0 and env.writes == 0 and not env.keywordAdds)
    assert(#a.data.stackInFolderMembers == 4 and #e.data.stackInFolderMembers == 2)
end)
test('skipping all recommendations completes the queue and a new run includes them again', function()
    local a,b,c,d = brokenFamilies(); local e,f = sdkPhoto(5,0),sdkPhoto(6,0); f.data.aperture = 8; makeStack(e,f)
    env.selection = {a,e}
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        if env.reviewPreviews <= 2 then
            local button = findControl(dialog.contents,'Skip Stack'); button.action(button)
        else
            assert(not p.canSkip and p.diagnosis == 'Other' and dialog.contents[1].title:match('Skipped: 2'))
            env.modalResult = 'cancel'
        end
    end
    Plugin.run('review'); assert(env.executes == 0 and env.reviewPreviews == 3)
    env.dialogs,env.reviewPreviews,env.onPreview = 0,0,nil
    Plugin.run('review')
    assert(env.preview.contents[1].title:match('Remaining: 2 to break') and env.preview.contents[1].title:match('Skipped: 0'))
end)
test('successive approvals advance through pending stacks and finish without a bulk action', function()
    local a,b,c,d = brokenFamilies(); local e,f = sdkPhoto(5,0),sdkPhoto(6,0); f.data.aperture = 8; makeStack(e,f)
    env.selection = {a,e}
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        if env.reviewPreviews <= 2 then
            assert(p.card1Photo == (env.reviewPreviews == 1 and a or e))
            local button = findControl(dialog.contents,'Approve Breaking'); button.action(button)
        else
            assert(p.heading == 'Review complete — no remaining recommendations' and dialog.contents[1].title:match('Approved: 2'))
            env.modalResult = 'ok'
        end
    end
    Plugin.run('review')
    assert(env.executes == 4 and not e.data.isInStackInFolder and not f.data.isInStackInFolder)
    assert(env.reviewPreviews == 3 and env.writes == 0 and not env.keywordCreates and not env.keywordAdds)
end)
test('a remaining individual addition returns with the updated target membership and count', function()
    local a,b,c = setupThree(); local d = sdkPhoto(4,0); makeStack(a,b); env.selection = {a,c,d}
    approveOnce('Approve Adding',function(p) p.additionChoice = 1 end,function(p,dialog)
        assert(p.card1Photo == a and p.card3Photo == c and p.card3Role == 'Existing member 3')
        assert(p.card4Photo == d and p.card4Role == 'Possible addition')
        assert(dialog.contents[1].title:match('Remaining: 0 to break, 1 to add to') and dialog.contents[1].title:match('Approved: 1'))
    end)
    Plugin.run('review'); assert(env.executes == 1 and not d.data.isInStackInFolder)
end)
test('skip identity changes when target membership or candidate list changes', function()
    local group = reviewedStack(photo(1),photo(2))
    local page = {group=group,joins={{photo=photo(3)}}}
    local key = Review.pageKey(page)
    page.joins[#page.joins+1] = {photo=photo(4)}; assert(Review.pageKey(page) ~= key)
    page.joins = {{photo=photo(3)}}; group.members[#group.members+1] = photo(5)
    assert(Review.pageKey(page) ~= key)
end)
local function auditSignature(result)
    local rows = { 'valid:' .. result.validCount }
    for _, problem in ipairs(result.problems) do
        local parts = { 'problem:' .. problem.group.top.id }
        for _, issue in ipairs(problem.issues) do
            parts[#parts + 1] = tostring(issue.first.id) .. ':' .. tostring(issue.second and issue.second.id) .. ':' .. issue.reason
        end
        for _, subgroup in ipairs(problem.subgroups) do
            local ids = {}; for _, item in ipairs(subgroup.members) do ids[#ids + 1] = item.id end
            table.sort(ids); parts[#parts + 1] = 'sub:' .. subgroup.top.id .. ':' .. table.concat(ids, ',')
        end
        rows[#rows + 1] = table.concat(parts, '|')
    end
    for _, join in ipairs(result.joins) do
        local ids = {}; for _, target in ipairs(join.targets) do ids[#ids + 1] = target.top.id end
        rows[#rows + 1] = 'join:' .. join.photo.id .. ':' .. table.concat(ids, ',') .. ':' .. tostring(join.ambiguous) .. ':' .. tostring(join.competing)
    end
    for _, item in ipairs(result.unmatched) do rows[#rows + 1] = 'unmatched:' .. item.photo.id .. ':' .. item.reason end
    table.sort(rows); return table.concat(rows, '\n')
end
local function analysisCache(stacks, loose, o)
    return {stacks=stacks,unstacked=loose,unreadable={},result=Audit.review(stacks,loose,o or options())}
end
test('incremental break analysis agrees with a full audit across exact and whole-second neighborhoods', function()
    for _, precision in ipairs {'exact','second'} do
        for scenario = 1, 20 do
            local o = options {precision=precision}
            local a,b = photo(1),photo(2,{time=scenario % 2 == 0 and 100.5 or 100})
            local c,d = photo(3),photo(4,{capture=photo(4).capture})
            d.capture.cameraSerialNumber = 'other'
            local old = reviewedStack(a,b,c,d)
            local targets = {
                reviewedStack(photo(10),photo(11)),
                reviewedStack(photo(20,{time=101}),photo(21,{time=102})),
                reviewedStack(photo(30,{time=102}),photo(31,{time=102})),
                reviewedStack(photo(40,{folder='/other'}),photo(41,{folder='/other'})),
            }
            local loose = {photo(50),photo(51,{time=100.5}),photo(52,{time=102}),photo(53,{folder='/other'}),photo(54,{time=400})}
            if scenario % 3 == 0 then loose[1].capture.cameraSerialNumber = false end
            local stacks = {old}; for _, group in ipairs(targets) do stacks[#stacks + 1] = group end
            local cache = analysisCache(stacks,loose,o)
            local fresh = {stacks={reviewedStack(a,c)},unstacked={b,d},unreadable={}}
            local nextCache = Review.updateAnalysis(cache,fresh,old.members,o)
            local full = Audit.review(nextCache.stacks,nextCache.unstacked,o)
            assert(auditSignature(nextCache.result) == auditSignature(full))
        end
    end
end)
test('incremental addition removes consumed candidates and recalculates alternatives and ambiguous targets', function()
    local a,b,c,d,e = photo(1),photo(2),photo(3),photo(4),photo(5)
    a.capture.cameraSerialNumber,b.capture.cameraSerialNumber = false,false
    c.capture.cameraSerialNumber,d.capture.cameraSerialNumber = 'A','B'
    local old,other = reviewedStack(a,b),reviewedStack(photo(10),photo(11))
    local cache = analysisCache({old,other},{c,d,e})
    local fresh = {stacks={reviewedStack(a,b,c)},unstacked={},unreadable={}}
    local nextCache = Review.updateAnalysis(cache,fresh,{a,b,c},options())
    assert(auditSignature(nextCache.result) == auditSignature(Audit.review(nextCache.stacks,nextCache.unstacked,options())))
    for _, join in ipairs(nextCache.result.joins) do assert(join.photo.id ~= c.id) end
end)
test('incremental audit includes every bucket linked by a mixed-timestamp invalid stack', function()
    local old = reviewedStack(photo(1),photo(2))
    local linked = reviewedStack(photo(3),photo(4,{time=200}))
    local far = reviewedStack(photo(5,{time=200}),photo(6,{time=300}))
    local untouched = reviewedStack(photo(10,{time=999}),photo(11,{time=999}))
    local cache = analysisCache({old,linked,far,untouched},{photo(20,{time=300})})
    local retained = cache.result.checked[4]
    local nextCache = Review.updateAnalysis(cache,{stacks={},unstacked=old.members,unreadable={}},old.members,options())
    assert(auditSignature(nextCache.result) == auditSignature(Audit.review(nextCache.stacks,nextCache.unstacked,options())))
    assert(nextCache.result.checked[1] == retained)
end)
test('incremental analysis cancellation leaves the old analysis untouched', function()
    local old = reviewedStack(photo(1),photo(2))
    local cache = analysisCache({old},{photo(3)})
    local signature = auditSignature(cache.result)
    assert(not Review.updateAnalysis(cache,{stacks={},unstacked=old.members,unreadable={}},old.members,options(),function() return false end))
    assert(auditSignature(cache.result) == signature and #cache.stacks == 1)
end)
test('approval rereads only changed photos instead of rescanning unrelated stacks', function()
    local a,b,c,d = brokenFamilies()
    local e,f = sdkPhoto(5,0),sdkPhoto(6,0); e.data.dateTimeOriginal,f.data.dateTimeOriginal = 200,200
    f.data.aperture = 8; makeStack(e,f); env.selection = {a,e}
    local reads
    approveOnce('Approve Breaking',function() reads = env.reviewReads[5] end,function(p,dialog)
        assert(env.reviewReads[5] == reads and env.reviewReads[6] == 1)
        assert(p.card1Photo == e and p.heading:match('Recommendation 2 of 2'))
        assert(dialog.title == 'Stack Helper: stack review')
    end)
    Plugin.run('review')
    local scans = 0
    for _, title in ipairs(env.progressTitles) do if title == 'Stack Helper: reviewing selection' then scans = scans + 1 end end
    assert(scans == 1 and #env.messages == 0)
end)
test('a stopped action fully rescans the original selection for partial or external changes', function()
    local a,b,c,d = brokenFamilies()
    local e,f = sdkPhoto(5,0),sdkPhoto(6,0); f.data.aperture = 8; makeStack(e,f); env.selection = {a,e}
    env.failCommandNumber = 3
    approveOnce('Approve Breaking',nil,function() assert(env.reviewReads[5] == 2) end)
    Plugin.run('review')
    assert(#env.messages == 1 and env.messages[1]:match('Completed changes remain'))
end)
test('approving a middle recommendation advances to its original successor with stable numbering', function()
    local a,b,c,d = brokenFamilies()
    local e,f,g,h = sdkPhoto(5,0),sdkPhoto(6,0),sdkPhoto(7,0),sdkPhoto(8,0)
    f.data.aperture,h.data.aperture = 8,8; makeStack(e,f); makeStack(g,h)
    env.selection = {a,e,g}
    approveOnce('Approve Breaking',function(p) p.stackChoice = 2 end,function(p)
        assert(p.card1Photo == g and p.heading:match('Recommendation 3 of 3'))
    end)
    Plugin.run('review')
    assert(env.executes == 1 and #a.data.stackInFolderMembers == 4 and not e.data.isInStackInFolder)
end)
test('skipping a middle recommendation advances to its original successor', function()
    local a,b,c,d = brokenFamilies()
    local e,f,g,h = sdkPhoto(5,0),sdkPhoto(6,0),sdkPhoto(7,0),sdkPhoto(8,0)
    f.data.aperture,h.data.aperture = 8,8; makeStack(e,f); makeStack(g,h)
    env.selection = {a,e,g}
    approveOnce('Skip Stack',function(p) p.stackChoice = 2 end,function(p)
        assert(p.card1Photo == g and p.heading:match('Recommendation 3 of 3'))
    end)
    Plugin.run('review'); assert(env.executes == 0 and #env.messages == 0)
end)
test('a remaining individual addition retains its recommendation number and current target', function()
    local a,b,c,d = brokenFamilies()
    local e,f,g,h = sdkPhoto(5,0),sdkPhoto(6,0),sdkPhoto(7,0),sdkPhoto(8,0)
    e.data.dateTimeOriginal,f.data.dateTimeOriginal,g.data.dateTimeOriginal,h.data.dateTimeOriginal = 200,200,200,200
    makeStack(e,f); env.selection = {a,e,g,h}
    approveOnce('Approve Adding',function(p) p.stackChoice = 2; p.additionChoice = 1 end,function(p)
        assert(p.card1Photo == e and p.heading:match('Recommendation 2 of 2') and p.canAdd)
        assert(p.card4Photo == h)
    end)
    Plugin.run('review'); assert(env.executes == 1 and #env.messages == 0)
end)
test('new additions created by splitting a stack append after previously pending recommendations', function()
    local a,b,c,d = brokenFamilies(); local extra = sdkPhoto(9,0)
    extra.data.path = namedPhoto(9,'9500').path
    local e,f = sdkPhoto(5,0),sdkPhoto(6,0); e.data.dateTimeOriginal,f.data.dateTimeOriginal = 200,200
    f.data.aperture = 8; makeStack(e,f); env.selection = {a,e,extra}
    approveOnce('Approve Breaking',nil,function(p,dialog)
        assert(p.card1Photo == e and p.heading:match('Recommendation 2 of 3'))
        p.stackChoice = 2
        assert(p.card1Photo == c and p.card3Photo == extra and p.heading:match('Recommendation 3 of 3'))
        assert(dialog.contents[1].title:match('1 to break, 1 to add to'))
    end)
    Plugin.run('review'); assert(env.executes == 3 and #env.messages == 0)
end)
test('queue wraps to earlier pending recommendations after the final original item is approved', function()
    local first = {group=reviewedStack(photo(1),photo(2)),problem={},joins={}}
    local middle = {group=reviewedStack(photo(3),photo(4)),problem={},joins={}}
    local last = {group=reviewedStack(photo(5),photo(6)),problem={},joins={}}
    local previous = {first,middle,last}; local queue = Review.retainQueue(previous)
    local pending = {first,middle}; local position
    queue,position = Review.retainQueue(pending,queue,previous,3)
    assert(position == 1 and pending[1].number == 1 and pending[2].number == 2 and queue.total == 3)
end)
test('display name changes while plugin identifier and script registrations stay intact', function()
    local info = dofile('lightroom/PairStack.lrplugin/Info.lua')
    assert(info.LrPluginName == 'Stack Helper' and info.LrToolkitIdentifier == 'com.brooksl.pairstack')
    assert(#info.LrLibraryMenuItems == 5 and #info.LrExportMenuItems == 5)
    for _, menus in ipairs {info.LrLibraryMenuItems,info.LrExportMenuItems} do
        for _, item in ipairs(menus) do
            assert(item.title:match('^Stack Helper:'))
            local script = io.open('lightroom/PairStack.lrplugin/' .. item.file); assert(script); script:close()
        end
    end
end)

test('six-member review renders all six thumbnails on one photo page', function()
    local a,b,c = setupThree(); local d,e,f = sdkPhoto(4,0),sdkPhoto(5,0),sdkPhoto(6,0)
    makeStack(a,b,c,d,e,f); f.data.aperture = 8; env.selection = {a}
    env.onPreview = function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card6Photo == f and p.card6Visible and not p.canNextPhotos and not p.canPreviousPhotos)
        assert(p.photoHeading:match('1–6 of 6'))
    end
    Plugin.run('review'); assert(env.executes == 0)
end)
test('review retains preexisting unrelated metadata without keyword or rating writes', function()
    local a,b,c,d = brokenFamilies(); local keyword = {localIdentifier=500,name='Vacation'}
    a.data.keywords = {keyword}; approveOnce('Approve Breaking'); Plugin.run('review')
    assert(#a.data.keywords == 1 and a.data.keywords[1] == keyword and not env.keywordAdds and not env.keywordCreates and env.writes == 0)
end)

test('regrouping waits for the menu after metadata reports Unstack complete', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterNative = function(command)
        if command:match("'Unstack'$" ) then env.menuReadyAt = env.elapsed + 0.6 end
    end
    Plugin.run('review')
    assert(env.executes == 3 and #env.messages == 0 and env.probes > 3)
    assert(#a.data.stackInFolderMembers == 2 and #c.data.stackInFolderMembers == 2)
    assert(env.outputCleanups == env.probes + env.executes)
end)
test('a permanently disabled regroup menu stops without sending a new stacking click', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterNative = function(command) if command:match("'Unstack'$" ) then env.menuNeverReady = true end end
    Plugin.run('review')
    assert(env.executes == 1 and not a.data.isInStackInFolder and not c.data.isInStackInFolder)
    assert(env.probes == 22 and env.messages[1]:match('PAIR_STACK_NOT_READY') and env.messages[1]:match('No stacking command was sent'))
end)
test('native permission error is reported verbatim and never retried', function()
    local a,b = setup(); env.commandFails = true; env.commandError = 'Not authorized to send Apple events to System Events. (-1743)'
    Plugin.run('stack')
    assert(env.executes == 1 and env.writes == 0 and env.messages[1]:match('Not authorized to send Apple events') and env.messages[1]:match('%-1743'))
    assert(env.messages[1]:match('Photos: 1.jpg') and env.messages[1]:match('Folder: /photos') and env.outputCleanups == 1)
end)
test('foreground error during readiness stops immediately with no native click', function()
    local a,b,c,d = brokenFamilies(); env.probeError = 'Keep Lightroom Classic in the foreground.'; approveOnce('Approve Breaking')
    Plugin.run('review')
    assert(env.executes == 0 and env.probes == 1 and #a.data.stackInFolderMembers == 4)
    assert(env.messages[1]:match('Keep Lightroom Classic in the foreground'))
end)
test('capture change while the regroup menu catches up stops before a click', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterNative = function(command) if command:match("'Unstack'$" ) then env.menuNeverReady = true end end
    env.onSleep = function() if env.executes == 1 and (env.probes or 0) >= 2 then b.data.isoSpeedRating = 400 end end
    Plugin.run('review')
    assert(env.executes == 1 and env.messages[1]:match('Capture metadata changed') and not a.data.isInStackInFolder)
end)
test('changing selection after a successful readiness probe prevents a stacking click', function()
    local a,b,c = setupThree(); makeStack(a,b); approveOnce('Approve Adding')
    env.onProbe = function() env.selection = {a} end
    Plugin.run('review')
    assert(env.executes == 0 and env.messages[1]:match('Expected: 2 photos') and not c.data.isInStackInFolder)
end)
test('canceling during readiness preserves Unstack and sends no regrouping commands', function()
    local a,b,c,d = brokenFamilies(); approveOnce('Approve Breaking')
    env.afterNative = function(command) if command:match("'Unstack'$" ) then env.menuNeverReady = true end end
    env.onSleep = function() if env.executes == 1 and (env.probes or 0) >= 2 then env.canceled = true end end
    Plugin.run('review'); assert(env.executes == 1 and not a.data.isInStackInFolder and #env.messages == 0)
end)
test('an error from the actual click is not retried even after a successful readiness check', function()
    local a,b,c = setupThree(); makeStack(a,b); approveOnce('Approve Adding'); env.commandFails = true
    env.commandError = 'Group into Stack is unavailable.'
    Plugin.run('review'); assert(env.probes == 1 and env.executes == 1 and env.messages[1]:match('Group into Stack is unavailable'))
end)

test('card badges distinguish RAW CR3 and DNG from non-RAW JPEG and TIFF', function()
    assert(Review.cardSummary(photo(1,{format='RAW',path='/photos/file.CR3'})).fileType == 'RAW · CR3')
    assert(Review.cardSummary(photo(2,{format='DNG',path='/photos/file.dng'})).raw)
    assert(Review.cardSummary(photo(3,{format='JPG',path='/photos/file.jpeg'})).fileType == 'Non-RAW · JPEG')
    assert(not Review.cardSummary(photo(4,{format='TIFF',path='/photos/file.tif'})).raw)
end)
test('review badges display filled stars for every rating and an explicit zero', function()
    for rating=0,5 do
        local badge = Review.cardSummary(photo(1,{rating=rating}))
        assert(badge.stars == string.rep('★',rating)..string.rep('☆',5-rating)..' ('..rating..'/5)')
    end
end)
test('four-photo expected positions identify Top two Middle members and Bottom', function()
    local group = reviewedStack(photo(1),photo(2),photo(3),photo(4))
    local positions = Review.expectedPositions({group=group,joins={}},-1)
    assert(positions[1] == 'Expected: Top/1' and positions[2] == 'Expected: Middle/2')
    assert(positions[3] == 'Expected: Middle/3' and positions[4] == 'Expected: Bottom/4')
end)
test('split expected positions restart numbering for each family and preserve actual old top', function()
    local a,b,c,d,e = photo(1),photo(2),photo(3),photo(4),photo(5)
    local old = reviewedStack(a,b,c,d,e)
    local first = {top=b,members={b,a}}; local second = {top=d,members={d,c}}
    local page = {group=old,entries={{item=a},{item=b},{item=c},{item=d},{item=e}},problem={subgroups={first,second}}}
    local positions = Review.expectedPositions(page,0)
    assert(positions[1] == 'Expected: Stack 1 · Top/1' and positions[2] == 'Expected: Stack 1 · Bottom/2')
    assert(positions[4] == 'Expected: Stack 2 · Top/1' and positions[3] == 'Expected: Stack 2 · Bottom/2')
    assert(positions[5] == 'Expected: Unstacked' and first.top == b and first.members[1] == b)
end)
test('addition positions follow chosen candidates and update the previous bottom', function()
    local group = reviewedStack(photo(1),photo(2))
    local page = {group=group,joins={{photo=photo(3)},{photo=photo(4)}}}
    local all = Review.expectedPositions(page,-1)
    assert(all[2] == 'Expected: Middle/2' and all[3] == 'Expected: Middle/3' and all[4] == 'Expected: Bottom/4')
    local single = Review.expectedPositions(page,2)
    assert(single[2] == 'Expected: Middle/2' and single[4] == 'Expected: Bottom/3')
    assert(single[3] == 'Expected: Unstacked (not selected)')
end)
test('ambiguous additions show current positions until an individual choice is made', function()
    local page = {group=reviewedStack(photo(1),photo(2)),joins={{photo=photo(3),ambiguous=true}}}
    local before = Review.expectedPositions(page,0)
    assert(before[1] == 'Current: Top/1' and before[2] == 'Current: Bottom/2' and before[3] == 'Expected: Choose addition')
    local after = Review.expectedPositions(page,1)
    assert(after[1] == 'Expected: Top/1' and after[2] == 'Expected: Middle/2' and after[3] == 'Expected: Bottom/3')
end)
test('thumbnail cards expose star type and position badges and bind red and yellow borders', function()
    local a,b,c = setupThree(); makeStack(a,b); a.data.fileFormat='RAW'; a.data.path='/photos/capture.cr3'; c.data.fileFormat='DNG'
    env.selection={a,c}; env.onPreview=function(dialog)
        local p = dialog.contents.bind_to_object
        assert(p.card1FileType == 'RAW · CR3' and p.card1Stars == '★★★★★ (5/5)')
        assert(p.card2FileType == 'Non-RAW · JPG' and p.card2Stars == '★★★☆☆ (3/5)')
        assert(p.card1Color.r > p.card1Color.g and p.card2Color.g > 0.5 and p.card2Color.b < 0.1)
        assert(p.card1Position == 'Expected: Top/1' and p.card2Position == 'Expected: Middle/2' and p.card3Position == 'Expected: Bottom/3')
        local thumbnails=controlsOfType(dialog.contents,'catalog_photo')
        assert(#thumbnails == 6 and thumbnails[1].frame_width == 3 and thumbnails[1].frame_color == 'card1Color')
        assert(thumbnails[2].background_color == 'card2Background' and not p.card4Visible and p.card4Position == '')
    end
    Plugin.run('review'); assert(env.executes == 0 and env.writes == 0 and not env.keywordAdds)
end)
test('changing the addition picker refreshes card positions without native actions', function()
    local a,b,c = setupThree(); local d=sdkPhoto(4,0); makeStack(a,b); env.selection={a,c,d}
    env.onPreview=function(dialog)
        local p=dialog.contents.bind_to_object
        assert(p.card3Position == 'Expected: Middle/3' and p.card4Position == 'Expected: Bottom/4')
        p.additionChoice=2
        assert(p.card3Position == 'Expected: Unstacked (not selected)' and p.card4Position == 'Expected: Bottom/3')
        assert(p.card1Position == 'Expected: Top/1')
    end
    Plugin.run('review'); assert(env.executes == 0 and env.selectionCalls == 0 and env.writes == 0)
end)
test('photo paging keeps absolute projected positions across all six slots', function()
    local a,b,c=setupThree(); local d,e,f,g=sdkPhoto(4,0),sdkPhoto(5,0),sdkPhoto(6,0),sdkPhoto(7,0)
    b.data.aperture=8; makeStack(a,b,c,d,e,f,g); env.selection={a}
    env.onPreview=function(dialog)
        local p=dialog.contents.bind_to_object
        assert(p.card1Position:match('Top/1') and p.card6Position:match('Middle/5'))
        findControl(dialog.contents,'Next Photos').action()
        assert(p.card1Photo==g and p.card1Position:match('Bottom/6') and p.card2Position=='' and not p.card2Visible)
    end
    Plugin.run('review'); assert(env.executes == 0)
end)

test('wide review grid shows three larger thumbnails across and two filename lines', function()
    local a,b,c=setupThree(); local d,e,f=sdkPhoto(4,0),sdkPhoto(5,0),sdkPhoto(6,0)
    makeStack(a,b,c,d,e,f); b.data.aperture=8; env.selection={a}
    env.onPreview=function(dialog)
        local p=dialog.contents.bind_to_object
        local grid
        for _, view in ipairs(controlsOfType(dialog.contents,'scrolled_view')) do
            if view.height==440 then grid=view end
        end
        assert(grid and grid.width==1160 and #grid[1]==2)
        assert(#grid[1][1]==3 and #grid[1][2]==3)
        assert(grid[1][1][3][1].title=='card3Role' and grid[1][2][1][1].title=='card4Role')
        local card=grid[1][1][1]
        assert(card.width==376 and card[4].height==200 and card[4].width==370)
        assert(card[5].height_in_lines==2 and card[5].tooltip=='card1Name')
        assert(#controlsOfType(dialog.contents,'catalog_photo')==6 and p.card6Visible and not p.canNextPhotos)
    end
    Plugin.run('review'); assert(env.executes==0 and env.writes==0)
end)

local Order = require 'OrderLogic'
local function stackOrderIds(p)
    local result = {}
    for _, member in ipairs(p.data.stackInFolderMembers or {}) do result[#result+1] = member.localIdentifier end
    return table.concat(result,',')
end
test('rating order ranks every member descending and leaves equal-star members stable', function()
    local a,b,c,d,e=photo(1,{rating=2}),photo(2,{rating=5}),photo(3,{rating=2}),photo(4,{rating=0}),photo(5,{rating=5})
    local original={a,b,c,d,e}; local result=Order.sorted(original)
    assert(result[1]==b and result[2]==e and result[3]==a and result[4]==c and result[5]==d)
    assert(original[1]==a and original[5]==e)
end)
test('rating order uses stars without a RAW filename or camera preference', function()
    local a=photo(1,{rating=3,format='JPG',capture={}}); local b=photo(2,{rating=3,format='RAW'})
    assert(Order.sorted({a,b})[1]==a)
    assert(Order.sorted({a,photo(3,{rating=5,format='JPG'})})[1].id==3)
end)
test('equal and unrated stacks need no rating-order correction', function()
    local plan,count=Order.plan({reviewedStack(photo(1),photo(2)),reviewedStack(photo(3,{rating=5}),photo(4,{rating=5}))})
    assert(#plan==0 and count==2)
end)
test('reverse promotions produce exact stable descending order across varied stack sizes', function()
    for sample=1,80 do
        local members={}
        for i=1,(sample%11)+2 do members[i]=photo(i,{rating=(i*7+sample*3)%6}) end
        local desired=Order.sorted(members); local current=members
        for i=#desired-1,1,-1 do current=Order.moveToFront(current,desired[i]) end
        assert(Order.sameOrder(current,desired))
    end
end)
test('rating-order planning supports cancellation and rejects invalid star values', function()
    assert(Order.plan({reviewedStack(photo(1),photo(2))},function() return false end)==nil)
    assert(not pcall(Order.sorted,{photo(1,{rating=6}),photo(2)}))
    assert(not pcall(Order.moveToFront,{photo(1),photo(2)},photo(3)))
end)
test('rating-order command is registered in both Lightroom menu locations and has a real script', function()
    local info=dofile('lightroom/PairStack.lrplugin/Info.lua')
    assert(#info.LrLibraryMenuItems==5 and #info.LrExportMenuItems==5)
    assert(info.LrLibraryMenuItems[3].file=='CheckStackOrder.lua')
    local f=assert(io.open('lightroom/PairStack.lrplugin/CheckStackOrder.lua'));local source=f:read('*a');f:close()
    assert(source:match("run%('order'%)"))
end)
test('fourth tool reports correctly ordered stacks without commands or rating changes', function()
    local a,b=setup();makeStack(a,b);Plugin.run('order')
    assert(env.executes==0 and env.writes==0 and env.messages[1]:match('1 already in rating order'))
end)
test('fourth tool corrects top middle and bottom positions with native promotions', function()
    local a,b,c=setupThree();local d=sdkPhoto(4,0);makeStack(d,b,a,c);env.selection={d}
    Plugin.run('order')
    assert(stackOrderIds(a)=='1,2,3,4' and env.executes==3 and env.writes==0)
    assert(a.data.rating==5 and b.data.rating==3 and c.data.rating==2 and d.data.rating==0)
    assert(env.messages[1]:match('1 of 1 stacks reordered and verified'))
    assert(env.preview.actionVerb=='Apply Rating Order' and env.preview.contents[3].value:match('Middle/3 → Top/1'))
end)
test('collapsed stacks expand for hidden member moves and return to collapsed state', function()
    local a,b,c=setupThree();makeStack(c,b,a);env.selection={c};env.hideCollapsedMembers=true
    for _, p in ipairs{a,b,c} do p.data.stackInFolderIsCollapsed=true end
    Plugin.run('order')
    assert(stackOrderIds(a)=='1,2,3' and env.executes==4)
    assert(a.data.stackInFolderIsCollapsed and b.data.stackInFolderIsCollapsed and c.data.stackInFolderIsCollapsed)
    for _, selection in ipairs(env.commandSelections) do assert(#selection==1) end
    assert(env.writes==0 and #env.messages==1)
end)
test('selecting lower and duplicate members checks each entire stack just once', function()
    local a,b,c=setupThree();makeStack(c,a,b);env.selection={b,a,c};env.cancelPreview=true
    Plugin.run('order')
    assert(env.preview.contents[1].title:match('1 stacks checked') and env.executes==0)
    assert(env.preview.contents[3].value:match('1.jpg') and env.preview.contents[3].value:match('2.jpg') and env.preview.contents[3].value:match('3.jpg'))
end)
test('rating-order correction preserves equal-star relative order and ignores capture metadata', function()
    local a,b,c=setupThree();a.data.rating,b.data.rating,c.data.rating=3,5,3
    stripCapture(a);stripCapture(b);stripCapture(c);makeStack(a,c,b)
    Plugin.run('order');assert(stackOrderIds(b)=='2,1,3' and env.writes==0)
end)
test('rating-order preview cancellation changes neither order nor collapse state', function()
    local a,b=setup();makeStack(b,a);a.data.stackInFolderIsCollapsed,b.data.stackInFolderIsCollapsed=true,true
    env.cancelPreview=true;Plugin.run('order')
    assert(stackOrderIds(b)=='2,1' and b.data.stackInFolderIsCollapsed and env.executes==0 and env.writes==0)
end)
test('unselected catalog stacks are outside the rating-order scope', function()
    local a,b,c=setupThree();makeStack(b,a);env.selection,env.active={c},c;Plugin.run('order')
    assert(env.executes==0 and stackOrderIds(b)=='2,1' and env.messages[1]:match('0 stacks checked'))
end)
test('rating-order empty selection never scans the whole filmstrip', function()
    setup();env.active=nil;Plugin.run('order');assert(env.executes==0 and env.messages[1]:match('Select stacks to check'))
end)
test('unreadable stack positions are counted without sending rating-order commands', function()
    local a,b=setup();makeStack(b,a);a.data.stackPositionInFolder=1;Plugin.run('order')
    assert(env.executes==0 and env.messages[1]:match('selected members with unreadable stack metadata'))
end)
test('All Photographs corrects represented stacks across folders without source switching', function()
    local a,b=setup();makeStack(b,a);local c,d=sdkPhoto(3,4),sdkPhoto(4,1)
    c.data.path,d.data.path='/other/c.jpg','/other/d.jpg';makeStack(d,c)
    env.selection={b,d};env.sources={catalog.kAllPhotos};Plugin.run('order')
    assert(stackOrderIds(a)=='1,2' and stackOrderIds(c)=='3,4' and env.executes==2)
    assert(#env.sourceChanges==0 and env.writes==0 and env.messages[1]:match('2 of 2 stacks'))
end)
test('Windows reports misplaced ratings without trying native correction', function()
    local a,b=setup();makeStack(b,a);_G.MAC_ENV=false;Plugin.run('order');_G.MAC_ENV=true
    assert(env.preview.actionVerb=='Close Report' and env.preview.contents[1].title:match('1 need correction') and env.executes==0)
end)
test('collection rating-order report cannot mutate folder stacks', function()
    local a,b=setup();makeStack(b,a);env.sources={'collection'};Plugin.run('order')
    assert(env.preview.actionVerb=='Close Report' and env.executes==0 and stackOrderIds(b)=='2,1')
end)
test('a star rating changed after preview prevents all ordering commands', function()
    local a,b=setup();makeStack(b,a);env.afterPreview=function() a.data.rating=1 end
    Plugin.run('order');assert(env.executes==0 and env.messages[1]:match('star rating changed'))
end)
test('external order changes after preview prevent all ordering commands', function()
    local a,b,c=setupThree();makeStack(c,b,a);env.afterPreview=function() makeStack(b,c,a) end
    Plugin.run('order');assert(env.executes==0 and env.messages[1]:match('membership or order changed'))
end)
test('moving a photo after preview prevents all ordering commands', function()
    local a,b=setup();makeStack(b,a);env.afterPreview=function() a.data.path='/other/moved.jpg' end
    Plugin.run('order');assert(env.executes==0 and env.messages[1]:match('moved or changed type'))
end)
test('source changes during rating-order selection retries prevent a native click', function()
    local a,b=setup();makeStack(b,a)
    env.onSleep=function() if env.selectionCalls>0 then env.sources={'collection'} end end
    Plugin.run('order');assert(env.executes==0 and env.messages[1]:match('active source changed'))
end)
test('wrong singleton selection prevents any rating-order menu command', function()
    local a,b=setup();makeStack(b,a);env.extraPhoto=sdkPhoto(99,0);Plugin.run('order')
    assert(env.executes==0 and env.messages[1]:match('Expected: 1 photos') and stackOrderIds(b)=='2,1')
end)
test('a move returning success without the requested order is not counted as corrected', function()
    local a,b=setup();makeStack(b,a);env.noMove=true;Plugin.run('order')
    assert(env.executes==1 and stackOrderIds(b)=='2,1' and env.messages[1]:match('did not verify') and env.messages[1]:match('0 of 1 stacks fully verified'))
end)
test('wrong lower-member order fails exact position verification despite a correct new top', function()
    local a,b,c=setupThree();makeStack(c,b,a);env.wrongMoveOrder=true;Plugin.run('order')
    assert(env.executes==1 and env.messages[1]:match('did not verify'))
end)
test('failed Expand verification stops before any rating-order promotions', function()
    local a,b=setup();makeStack(b,a);a.data.stackInFolderIsCollapsed,b.data.stackInFolderIsCollapsed=true,true
    env.noToggle=true;Plugin.run('order')
    assert(env.executes==1 and stackOrderIds(b)=='2,1' and env.messages[1]:match('Expand Stack'))
end)
test('a rating change after a promotion stops further moves and never writes stars', function()
    local a,b,c=setupThree();makeStack(c,b,a)
    env.afterNative=function(command) if command:match("'Move to Top of Stack'$" ) then a.data.rating=1 end end
    Plugin.run('order');assert(env.executes==1 and env.writes==0 and env.messages[1]:match('star rating changed'))
end)
test('cancellation preserves completed moves and membership without issuing later commands', function()
    local a,b,c=setupThree();makeStack(c,b,a);env.cancelAfter=1;Plugin.run('order')
    assert(env.executes==1 and stackOrderIds(b)=='2,3,1' and env.messages[1]:match('Canceled. 0 of 1 stacks'))
    assert(a.data.isInStackInFolder and b.data.isInStackInFolder and c.data.isInStackInFolder and env.writes==0)
end)
test('native order failure retains the native diagnostic and never unstacks', function()
    local a,b=setup();makeStack(b,a);env.commandFails=true;env.commandError='Move to Top of Stack is unavailable.'
    Plugin.run('order');assert(env.executes==1 and stackOrderIds(b)=='2,1' and env.messages[1]:match('Move to Top of Stack is unavailable'))
end)
test('rating-order scan cancellation avoids the report and all native commands', function()
    local a,b=setup();makeStack(b,a);env.canceled=true;Plugin.run('order')
    assert(not env.preview and env.executes==0 and env.writes==0)
end)

-- Raise ratings and flag order (0.12.0)
test('byFlag moves flagged up and rejected down, stably, per option', function()
    local function m(...) local t = {} for i, v in ipairs { ... } do t[i] = { id = i, pick = v } end return t end
    local function ids(l) local r = {} for _, x in ipairs(l) do r[#r+1] = x.id end return table.concat(r, ',') end
    local s = m(0, -1, 1, 0, 1)
    assert(ids(Order.byFlag(s, true, false)) == '3,5,1,2,4')
    assert(ids(Order.byFlag(s, false, true)) == '1,3,4,5,2')
    assert(ids(Order.byFlag(s, true, true)) == '3,5,1,4,2')
    local n = m(0, 0); assert(Order.sameOrder(n, Order.byFlag(n, true, true)))
    assert(Order.sameOrder(m(1, 0, -1), Order.byFlag(m(1, 0, -1), true, true)))
end)
test('ratingRaises never lowers and honors top versus highest modes', function()
    local function m(...) local t = {} for i, v in ipairs { ... } do t[i] = { id = i, rating = v } end return t end
    local function out(c) local r = {} for _, x in ipairs(c) do r[#r+1] = x.item.id .. '>' .. x.rating end return table.concat(r, ' ') end
    assert(out(Order.ratingRaises(m(3, 1, 5, 3), 'top')) == '2>3')
    assert(out(Order.ratingRaises(m(3, 1, 5, 3), 'highest')) == '1>5 2>5 4>5')
    assert(#Order.ratingRaises(m(5, 5, 5), 'highest') == 0 and #Order.ratingRaises(m(2, 4), 'top') == 0)
    assert(out(Order.ratingRaises(m(0, 0, 2), 'highest')) == '1>2 2>2')
end)
test('new commands are registered in both menus with real scripts', function()
    local info = dofile('lightroom/PairStack.lrplugin/Info.lua')
    for _, menu in ipairs { info.LrLibraryMenuItems, info.LrExportMenuItems } do
        assert(menu[4].file == 'RaiseRatings.lua' and menu[5].file == 'FlagOrder.lua' and menu[4].title:match('Set ratings within stacks'))
    end
    for file, mode in pairs { ['RaiseRatings.lua'] = 'lift', ['FlagOrder.lua'] = 'flags' } do
        local f = assert(io.open('lightroom/PairStack.lrplugin/' .. file)); local src = f:read('*a'); f:close()
        assert(src:match("run%('" .. mode .. "'%)"))
    end
end)
test('raise to top rating changes only lower members and preserves order', function()
    local a, b, c = setupThree(); makeStack(a, b, c); env.selection, env.active = { c }, c
    a.data.rating, b.data.rating, c.data.rating = 4, 1, 5; env.prefs.liftMode = 'top'
    Plugin.run('lift')
    assert(a.data.rating == 4 and b.data.rating == 4 and c.data.rating == 5)
    assert(stackOrderIds(a) == '1,2,3' and env.executes == 0 and env.writes == 1)
    assert(env.messages[1]:match('Updated 1 photos in 1 stacks'))
end)
test('raise to highest lifts every member including the top', function()
    local a, b, c = setupThree(); makeStack(a, b, c); env.selection, env.active = { a }, a
    a.data.rating, b.data.rating, c.data.rating = 2, 5, 0; env.prefs.liftMode = 'highest'
    Plugin.run('lift')
    assert(a.data.rating == 5 and b.data.rating == 5 and c.data.rating == 5 and env.writes == 2)
end)
test('raise ratings with nothing to raise or canceled preview writes nothing', function()
    local a, b = setup(); makeStack(a, b); a.data.rating, b.data.rating = 3, 3; env.prefs.liftMode = 'top'
    Plugin.run('lift'); assert(env.writes == 0 and env.messages[1]:match('No ratings need changing'))
    local c, d = setup(); makeStack(c, d); c.data.rating, d.data.rating = 5, 1; env.prefs.liftMode = 'top'; env.cancelPreview = true
    Plugin.run('lift'); assert(env.writes == 0 and d.data.rating == 1)
end)
test('raise ratings stops if a rating changed after preview', function()
    local a, b = setup(); makeStack(a, b); a.data.rating, b.data.rating = 5, 1; env.prefs.liftMode = 'top'
    env.beforeWrite = function() b.data.rating = 2 end
    Plugin.run('lift'); assert(env.writes == 0 and b.data.rating == 2 and env.messages[1]:match('rating changed'))
end)
test('raise ratings skips unstacked photos', function()
    local a, b = setup(); env.prefs.liftMode = 'top'
    Plugin.run('lift'); assert(env.writes == 0 and env.messages[1]:match('No stacks'))
end)
test('flag command moves flagged to top and rejected to bottom with native promotions', function()
    local a, b, c = setupThree(); local d = sdkPhoto(4, 0); makeStack(a, b, c, d); env.selection, env.active = { a }, a
    c.data.pickStatus, a.data.pickStatus = 1, -1; env.prefs.flagMode = 'both'
    Plugin.run('flags')
    assert(stackOrderIds(a) == '3,2,4,1' and env.writes == 0)
    assert(a.data.rating == 5 and b.data.rating == 3 and c.data.rating == 2 and d.data.rating == 0)
    assert(env.messages[1]:match('1 of 1 stacks reordered and verified'))
end)
test('flag command top-only and bottom-only leave the other flag type alone', function()
    local a, b, c = setupThree(); makeStack(a, b, c); env.selection, env.active = { a }, a
    c.data.pickStatus, a.data.pickStatus = 1, -1; env.prefs.flagMode = 'top'
    Plugin.run('flags'); assert(stackOrderIds(a) == '3,1,2')
    local d, e, f = setupThree(); makeStack(d, e, f); env.selection, env.active = { d }, d
    d.data.pickStatus, f.data.pickStatus = -1, 1; env.prefs.flagMode = 'bottom'
    Plugin.run('flags'); assert(stackOrderIds(d) == '2,3,1')
end)
test('flag command with correct order, canceled preview, or no stack runs no commands', function()
    local a, b = setup(); makeStack(a, b); a.data.pickStatus, b.data.pickStatus = 1, -1; env.prefs.flagMode = 'both'
    Plugin.run('flags'); assert(env.executes == 0 and env.messages[1]:match('No flag%-based moves'))
    local c, d = setup(); makeStack(c, d); c.data.pickStatus, d.data.pickStatus = -1, 1; env.prefs.flagMode = 'both'; env.cancelPreview = true
    Plugin.run('flags'); assert(env.executes == 0 and stackOrderIds(c) == '1,2')
end)
test('flag command reports a native failure and never unstacks', function()
    local a, b = setup(); makeStack(a, b); a.data.pickStatus = -1; env.prefs.flagMode = 'bottom'
    env.commandFails = true; env.commandError = 'Move to Top of Stack is unavailable.'
    Plugin.run('flags')
    assert(env.messages[1]:match('stopped') and a.data.isInStackInFolder and b.data.isInStackInFolder)
end)

test('ratingChanges match and fixed modes can lower below-top photos but never the top', function()
    local function m(...) local t = {} for i, v in ipairs { ... } do t[i] = { id = i, rating = v } end return t end
    local function out(c) local r = {} for _, x in ipairs(c) do r[#r+1] = x.item.id .. '>' .. x.rating end return table.concat(r, ' ') end
    assert(out(Order.ratingChanges(m(3, 5, 1, 3), 'match')) == '2>3 3>3')
    assert(out(Order.ratingChanges(m(3, 5, 1), 'fixed', 0)) == '2>0 3>0')
    assert(out(Order.ratingChanges(m(5, 1, 1), 'fixed', 1)) == '')
    assert(out(Order.ratingChanges(m(2, 4), 'fixed', 5)) == '2>5')
    assert(not pcall(Order.ratingChanges, m(2, 4), 'fixed', 6))
    assert(not pcall(Order.ratingChanges, m(2, 4), 'fixed', 1.5))
    assert(not pcall(Order.ratingChanges, m(2, 4), 'fixed', nil))
end)
test('set ratings command: match lowers a higher below-top photo and keeps order', function()
    local a, b, c = setupThree(); makeStack(a, b, c); env.selection, env.active = { b }, b
    a.data.rating, b.data.rating, c.data.rating = 3, 5, 1; env.prefs.liftMode = 'match'
    Plugin.run('lift')
    assert(a.data.rating == 3 and b.data.rating == 3 and c.data.rating == 3 and stackOrderIds(a) == '1,2,3' and env.executes == 0)
    assert(env.messages[1]:match('Updated 2 photos in 1 stacks'))
end)
test('set ratings command: fixed rating applies to all below the top and is remembered', function()
    local a, b, c = setupThree(); makeStack(a, b, c); env.selection, env.active = { a }, a
    a.data.rating, b.data.rating, c.data.rating = 4, 5, 2; env.prefs.liftMode = 'fixed'; env.prefs.fixedRating = 1
    Plugin.run('lift')
    assert(a.data.rating == 4 and b.data.rating == 1 and c.data.rating == 1 and env.prefs.fixedRating == 1)
end)
test('set ratings command: an invalid saved fixed rating falls back to one star', function()
    local a, b = setup(); makeStack(a, b); a.data.rating, b.data.rating = 4, 2
    env.prefs.liftMode = 'fixed'; env.prefs.fixedRating = 99
    Plugin.run('lift'); assert(a.data.rating == 4 and b.data.rating == 1)
end)

test('nameIdentity reads frame numbers and timestamps while ignoring edit suffixes', function()
    local function id(n) return Logic.nameIdentity { name = n } end
    assert(id('DSC_1234.NEF') == 'frame:1234' and id('DSC_1234-Enhanced-NR.dng') == 'frame:1234' and id('_DSC1234.jpg') == 'frame:1234')
    assert(id('2024-05-01_IMG_1234.jpg') == 'frame:1234' and id('IMG_0042 copy.jpg') == 'frame:42')
    assert(id('20240501_123456.jpg') == 'time:20240501_123456' and id('20240501_123456-Edit.jpg') == id('20240501_123456.jpg'))
    assert(id('2024-05-01 12-00-00 0123.jpg') == 'time:2024-05-01 12-00-00 0123')
    assert(id('Beach sunset.jpg') == nil and id('a-12.jpg') == nil)
    assert(Logic.hasZeroSubsecond(100) and not Logic.hasZeroSubsecond(100.3) and not Logic.hasZeroSubsecond(nil))
end)
test('zero-subsecond name check proposes breaking stacks whose names suggest different photos', function()
    local function named(id, name, time) return photo(id, { path = '/photos/' .. name, time = time or 100 }) end
    local a, b, c = named(1, 'DSC_1234.NEF'), named(2, 'DSC_1235.JPG'), named(3, 'DSC_1234-Edit.tif')
    local result = Audit.review({ reviewedStack(a, b, c) }, {}, options { checkNames = true })
    assert(#result.problems == 1 and result.problems[1].issues[1].reason:match('zero%-subsecond'))
    local groups = result.problems[1].subgroups
    assert(#groups == 1 and #groups[1].members == 2 and groups[1].members[1].nameKey == 'frame:1234')
    local ids = {}
    for _, m in ipairs(groups[1].members) do ids[m.id] = true end
    assert(ids[1] and ids[3] and not ids[2])
end)
test('zero-subsecond name check is optional and ignores same names, unknown names, and real subseconds', function()
    local function named(id, name, time) return photo(id, { path = '/photos/' .. name, time = time or 100 }) end
    assert(#Audit.review({ reviewedStack(named(1, 'DSC_1.NEF'), named(2, 'DSC_2.JPG')) }, {}, options()).problems == 0)
    assert(#Audit.review({ reviewedStack(named(1, 'DSC_1234.NEF'), named(2, 'DSC_1234.JPG')) }, {}, options { checkNames = true }).problems == 0)
    assert(#Audit.review({ reviewedStack(named(1, 'DSC_1234.NEF'), named(2, 'Beach sunset.jpg')) }, {}, options { checkNames = true }).problems == 0)
    assert(#Audit.review({ reviewedStack(named(1, 'DSC_1234.NEF', 100.25), named(2, 'DSC_1235.JPG', 100.25)) }, {}, options { checkNames = true }).problems == 0)
end)
test('zero-subsecond name check keeps differently named unstacked photos out of join suggestions', function()
    local function named(id, name) return photo(id, { path = '/photos/' .. name }) end
    local stack = reviewedStack(named(1, 'DSC_1234.NEF'), named(2, 'DSC_1234.JPG'))
    local same, other = named(3, 'DSC_1234-Edit.tif'), named(4, 'DSC_1999.JPG')
    local result = Audit.review({ stack }, { same, other }, options { checkNames = true })
    assert(#result.joins == 1 and result.joins[1].photo == same)
end)
test('review command defaults the name check on, remembers the choice, and offers a break', function()
    local a, b = setup(); a.data.path, b.data.path = '/photos/DSC_1234.NEF', '/photos/DSC_1235.JPG'
    makeStack(a, b); env.selection, env.active = { a }, a
    Plugin.run('review')
    assert(env.prefs.checkZeroSubsecondNames == true)
    assert(env.preview.contents.bind_to_object.diagnosis == 'Recommend Breaking')
end)

print(string.format('\n%d tests passed.', count))

-- Plain Lua tests for IWIN's macro builder. No game client needed:
--   luajit tests/run_tests.lua      (from the repository root)
-- Core.lua stops before touching the game when CreateFrame is missing, so only the pure builder loads.

local ns = {}
local function load(path)
	local chunk = assert(loadfile(path))
	chunk("IWIN", ns)
end
load("Rotations.lua")
load("Core.lua")

local passed, failed = 0, 0
local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passed = passed + 1
	else
		failed = failed + 1
		print("FAIL " .. name .. "\n     " .. tostring(err))
	end
end
local function eq(a, b, msg)
	if a ~= b then error((msg or "") .. " expected [" .. tostring(b) .. "] got [" .. tostring(a) .. "]", 2) end
end
local function has(text, needle)
	if not text:find(needle, 1, true) then error("missing [" .. needle .. "] in:\n" .. text, 2) end
end
local function lacks(text, needle)
	if text:find(needle, 1, true) then error("unexpected [" .. needle .. "] in:\n" .. text, 2) end
end
local function set(list)
	local s = {}
	for _, n in ipairs(list) do s[n] = true end
	return s
end

-- Every spell a spec names, plus its signature: a level 60 character of that spec.
local function everything(spec)
	local s = {}
	for _, l in ipairs(spec.lines) do
		if l.cast then s[(l.cast:gsub("^!", ""))] = true end
		if l.seq then
			for _, n in ipairs(l.seq) do
				if type(n) == "table" then
					for _, alt in ipairs(n) do s[alt] = true end
				else
					s[n] = true
				end
			end
		end
	end
	for _, n in ipairs(spec.sig or {}) do s[n] = true end
	return s
end

local ALL_FORMS = { bear = 1, cat = 3, moonkin = 5 }
local CLASSES = { "WARRIOR", "ROGUE", "HUNTER", "MAGE", "PRIEST", "WARLOCK", "PALADIN", "SHAMAN", "DRUID" }

test("all nine classes have rotations", function()
	for _, c in ipairs(CLASSES) do assert(ns.ROTATIONS[c], c) end
end)

test("every class ends with a catch-all spec", function()
	for _, c in ipairs(CLASSES) do
		local specs = ns.ROTATIONS[c]
		eq(specs[#specs].sig, nil, c)
	end
end)

-- At level 60 with every spell known, every spec must fit the limit with nothing essential cut.
for _, c in ipairs(CLASSES) do
	for _, spec in ipairs(ns.ROTATIONS[c]) do
		test(c .. " " .. spec.spec .. " fits with every spell known", function()
			local r = assert(ns.BuildMacro(c, everything(spec), ALL_FORMS, { spec = spec.spec, target = true }))
			eq(r.spec, spec.spec)
			eq(#r.dropped, 0, "dropped " .. table.concat(r.dropped, " | "))
			assert(#r.steps > 1, "one step cannot hold a priority")
			for _, step in ipairs(r.steps) do
				assert(#step <= ns.MAX_MACRO, #step .. " characters:\n" .. step)
				for line in (step .. "\n"):gmatch("(.-)\n") do
					assert(line:match("^/%a+"), "not a slash command: " .. line)
					lacks(line, "{")
					lacks(line, "  ")
				end
			end
		end)

		-- The bug: one macro of many /casts stops at the first global-cooldown spell that fails, so in
		-- combat nothing after it ran. A step may hold only one global-cooldown spell, and it goes last.
		test(c .. " " .. spec.spec .. " has one global-cooldown spell per step, last", function()
			local r = assert(ns.BuildMacro(c, everything(spec), ALL_FORMS, { spec = spec.spec }))
			local gcd, offgcd = {}, {}
			for _, l in ipairs(r.lines) do
				if l.spell or l.seq then
					if l.offgcd then offgcd[l.text] = true else gcd[l.text] = true end
				end
			end
			local seen = {}
			for _, step in ipairs(r.steps) do
				local stepLines = {}
				for line in (step .. "\n"):gmatch("(.-)\n") do stepLines[#stepLines + 1] = line end
				local last = stepLines[#stepLines]
				assert(gcd[last], "step does not end in a global-cooldown spell:\n" .. step)
				seen[last] = true
				for i = 1, #stepLines - 1 do
					assert(not gcd[stepLines[i]], "two global-cooldown spells in one step:\n" .. step)
				end
				for text in pairs(offgcd) do has(step, text) end
			end
			for text in pairs(gcd) do assert(seen[text], "no step for " .. text) end
		end)
	end
end

test("spec is picked by a known signature spell", function()
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Mortal Strike" })).spec, "Arms")
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Bloodthirst" })).spec, "Fury")
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Shield Slam" })).spec, "Protection")
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike" })).spec, "Leveling")
	eq(ns.BuildMacro("MAGE", set({ "Fireball", "Pyroblast" })).spec, "Fire")
	eq(ns.BuildMacro("PRIEST", set({ "Smite", "Mind Flay" })).spec, "Shadow")
end)

test("the talent tree with the most points picks the spec", function()
	-- The bug report: a level 15 Paladin with 6 points in Protection and no Protection spell yet got Holy.
	local paladin15 = set({ "Seal of Righteousness", "Judgement", "Holy Strike", "Seal of Fury" })
	eq(ns.BuildMacro("PALADIN", paladin15).spec, "Holy")
	eq(ns.BuildMacro("PALADIN", paladin15, {}, { tree = "Protection" }).spec, "Protection")
	eq(ns.BuildMacro("DRUID", set({ "Wrath" }), {}, { tree = "Feral Combat" }).spec, "Feral")
	eq(ns.BuildMacro("DRUID", set({ "Wrath" }), {}, { tree = "Balance" }).spec, "Balance")
	-- A tree with no entry of its own falls back to signature spells.
	eq(ns.BuildMacro("ROGUE", set({ "Sinister Strike" }), {}, { tree = "Assassination" }).spec, "Combat")
	-- A forced spec beats the tree.
	eq(ns.BuildMacro("PALADIN", paladin15, {}, { tree = "Protection", spec = "retribution" }).spec, "Retribution")
end)

test("level 15 Protection Paladin: Seal of Fury, Judgement three times, then Holy Strike", function()
	local known = set({ "Seal of Righteousness", "Judgement", "Holy Strike", "Seal of Fury", "Devotion Aura" })
	local r = ns.BuildMacro("PALADIN", known, {}, { tree = "Protection" })
	eq(r.text, "/startattack\n/castsequence reset=combat Seal of Fury, Judgement, Judgement, Judgement\n/cast Holy Strike")
end)

test("a seal alternative falls back when the first is not learned", function()
	local r = ns.BuildMacro("PALADIN", set({ "Seal of Righteousness", "Judgement" }), {}, { tree = "Protection" })
	has(r.text, "/castsequence reset=combat Seal of Righteousness, Judgement, Judgement, Judgement")
end)

test("a forced spec wins, any case", function()
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Mortal Strike" }), {}, { spec = "fury" }).spec, "Fury")
	eq(ns.BuildMacro("WARRIOR", set({ "Heroic Strike" }), {}, { spec = "nonsense" }).spec, "Leveling")
end)

test("unknown spells are left out", function()
	local r = ns.BuildMacro("WARRIOR", set({ "Heroic Strike" }))
	eq(r.text, "/startattack\n/cast !Heroic Strike")
end)

test("only off-GCD spells known: one step with all of them", function()
	local r = ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Bloodrage" }))
	eq(#r.steps, 1)
	eq(r.steps[1], "/startattack\n/cast [combat] Bloodrage\n/cast !Heroic Strike")
end)

test("Arms steps: attack and off-GCD lines first, then one strike each", function()
	local r = ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Bloodrage", "Charge", "Execute", "Mortal Strike" }))
	local head = "/startattack\n/cast [combat] Bloodrage\n/cast !Heroic Strike\n"
	eq(#r.steps, 3)
	eq(r.steps[1], head .. "/cast [nocombat] Charge")
	eq(r.steps[2], head .. "/cast Execute")
	eq(r.steps[3], head .. "/cast Mortal Strike")
end)

test("on-next-swing attacks carry ! so a second press does not cancel them", function()
	for _, c in ipairs(CLASSES) do
		for _, spec in ipairs(ns.ROTATIONS[c]) do
			for _, l in ipairs(spec.lines) do
				local name = l.cast and l.cast:gsub("^!", "")
				if name == "Heroic Strike" or name == "Maul" or name == "Raptor Strike" then
					eq(l.cast, "!" .. name, c .. " " .. spec.spec)
				end
			end
		end
	end
end)

test("every class can cast something at level 1", function()
	local starters = { WARRIOR = "Heroic Strike", ROGUE = "Sinister Strike", HUNTER = "Raptor Strike",
		MAGE = "Fireball", PRIEST = "Smite", WARLOCK = "Shadow Bolt", PALADIN = "Seal of Righteousness",
		SHAMAN = "Lightning Bolt", DRUID = "Wrath" }
	for class, spell in pairs(starters) do
		local r = ns.BuildMacro(class, set({ spell }))
		has(r.text, spell)
	end
end)

test("a sequence left with one spell becomes a plain cast", function()
	local r = ns.BuildMacro("PRIEST", set({ "Smite" }))
	eq(r.text, "/stopmacro [channeling]\n/cast Smite")
	eq(r.steps[1], r.text)
end)

test("a sequence keeps only known spells, in order", function()
	local r = ns.BuildMacro("PRIEST", set({ "Smite", "Shadow Word: Pain" }))
	has(r.text, "/castsequence reset=target Shadow Word: Pain, Smite, Smite, Smite")
end)

test("a macro with nothing to cast is empty", function()
	eq(ns.BuildMacro("WARRIOR", {}).text, "")
	eq(#ns.BuildMacro("WARRIOR", {}).steps, 0)
	eq(ns.BuildMacro("HUNTER", {}).text, "")
	eq(#ns.BuildMacro("HUNTER", {}).steps, 0)
end)

test("! is kept on the cast but not on the known check", function()
	local r = ns.BuildMacro("HUNTER", set({ "Auto Shot", "Raptor Strike" }))
	has(r.text, "/cast !Auto Shot")
end)

test("unknown class reports a reason", function()
	local r, err = ns.BuildMacro("DEMONHUNTER", {})
	eq(r, nil)
	has(err, "DEMONHUNTER")
end)

test("druid with no forms only gets caster lines", function()
	local r = ns.BuildMacro("DRUID", set({ "Wrath", "Moonfire", "Claw", "Maul" }), {})
	eq(r.text, "/castsequence [noform] reset=target Moonfire, Wrath, Wrath, Wrath")
end)

test("druid form tokens use this character's form indices", function()
	-- No aquatic form yet: cat is the second form.
	local r = ns.BuildMacro("DRUID", set({ "Wrath", "Claw", "Rake", "Maul" }), { bear = 1, cat = 2 })
	has(r.text, "/startattack [form:1/2]")
	has(r.text, "/castsequence [form:2] reset=target Rake, Claw, Claw, Claw")
	has(r.text, "/cast [form:1] !Maul")
	has(r.text, "/cast [noform] Wrath")
end)

test("moonkin form counts as caster", function()
	local r = ns.BuildMacro("DRUID", set({ "Moonkin Form", "Moonfire", "Starfire" }), { bear = 1, cat = 3, moonkin = 5 })
	eq(r.spec, "Balance")
	has(r.text, "/castsequence [noform][form:5] reset=target Moonfire, Starfire, Starfire, Starfire")
end)

test("ResolveCond", function()
	eq(ns.ResolveCond(nil, {}), "")
	eq(ns.ResolveCond("[combat]", {}), "[combat]")
	eq(ns.ResolveCond("[{cat},stealth]", { cat = 3 }), "[form:3,stealth]")
	eq(ns.ResolveCond("[{cat}]", {}), nil)
	eq(ns.ResolveCond("[{feral}]", { cat = 2 }), "[form:2]")
	eq(ns.ResolveCond("[{caster}]", {}), "[noform]")
end)

test("auto-target goes in every step and is cut first when a step is over the limit", function()
	local known = set({ "Heroic Strike", "Execute", "Mortal Strike" })
	local r = ns.BuildMacro("WARRIOR", known, {}, { target = true })
	for _, step in ipairs(r.steps) do has(step, "/targetenemy [noharm][dead]\n/startattack\n") end
	local saved = ns.MAX_MACRO
	ns.MAX_MACRO = 60
	local cut = ns.BuildMacro("WARRIOR", known, {}, { target = true })
	ns.MAX_MACRO = saved
	for _, step in ipairs(cut.steps) do
		assert(#step <= 60, step)
		lacks(step, "/targetenemy")
	end
	eq(cut.dropped[1], "/targetenemy [noharm][dead]")
end)

test("nothing cuttable left over the limit is an error, not a broken macro", function()
	local saved = ns.MAX_MACRO
	ns.MAX_MACRO = 20
	local r, err = ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Mortal Strike", "Execute" }))
	ns.MAX_MACRO = saved
	eq(r, nil)
	has(err, "over 20")
end)

test("off-GCD spells are marked so they never show as next", function()
	local r = ns.BuildMacro("WARRIOR", set({ "Heroic Strike", "Mortal Strike" }))
	for _, l in ipairs(r.lines) do
		if l.spell == "Heroic Strike" then assert(l.offgcd) end
		if l.spell == "Mortal Strike" then assert(not l.offgcd) end
	end
end)

-- Print every level 60 macro, for reading.
if os.getenv("IWIN_PRINT") then
	for _, c in ipairs(CLASSES) do
		for _, spec in ipairs(ns.ROTATIONS[c]) do
			local r = ns.BuildMacro(c, everything(spec), ALL_FORMS, { spec = spec.spec })
			print(("== %s %s, %d steps"):format(c, spec.spec, #r.steps))
			for i, step in ipairs(r.steps) do print(("-- step %d (%d chars)\n%s"):format(i, #step, step)) end
			print()
		end
	end
end

-------------------------------------------------------------------------------
-- In the client: Core.lua and Minimap.lua against a small stub of the WoW API. Widget methods the
-- stub does not define do nothing, so this checks the addon's wiring, not Blizzard's widgets.
-------------------------------------------------------------------------------

local client = {}
do
	local noop = function() end
	local Widget = {}
	Widget.__index = function(_, k)
		local m = rawget(Widget, k)
		if m then return m end
		if type(k) == "string" and k:match("^%u") then return noop end
	end
	local frames = {}
	local function new(parent)
		local w = setmetatable({ _shown = true, _scripts = {}, _events = {}, _parent = parent }, Widget)
		frames[#frames + 1] = w
		return w
	end
	function Widget:SetScript(n, f) self._scripts[n] = f end
	function Widget:RegisterEvent(e) self._events[e] = true end
	function Widget:UnregisterEvent(e) self._events[e] = nil end
	function Widget:Show() self._shown = true end
	function Widget:Hide() self._shown = false end
	function Widget:SetShown(v) self._shown = v and true or false end
	function Widget:IsShown() return self._shown end
	function Widget:SetPoint(...) self._point = { ... } end
	function Widget:SetSize(w, h) self._w, self._h = w, h end
	function Widget:GetWidth() return self._w end
	function Widget:GetHeight() return self._h end
	function Widget:CreateTexture() return new(self) end
	function Widget:CreateFontString() return new(self) end
	function Widget:SetTexture(t) self._texture = t end
	function Widget:SetDesaturated(d) self._desaturated = d end

	CreateFrame = function(_, name, parent)
		local w = new(parent)
		if name then _G[name] = w end
		return w
	end
	UIParent = new()
	Minimap = new()
	Minimap:SetSize(140, 140)
	Minimap.GetCenter = function() return 1000, 700 end
	Minimap.GetEffectiveScale = function() return 1 end
	GameTooltip = new()
	C_Timer = { After = noop }
	client.combat = false
	InCombatLockdown = function() return client.combat end
	SlashCmdList = {}
	client.settings = { categories = {}, checkboxes = {} }
	Settings = {
		VarType = { Boolean = "boolean", String = "string", Number = "number" },
		RegisterVerticalLayoutCategory = function(name)
			return { name = name, GetID = function() return name end }, {}
		end,
		RegisterProxySetting = function(cat, variable, varType, name, default, get, set)
			return { variable = variable, name = name, default = default,
				GetValue = function() return get() end, SetValue = function(_, v) set(v) end }
		end,
		CreateCheckbox = function(cat, setting) table.insert(client.settings.checkboxes, setting) end,
		RegisterAddOnCategory = function(cat) table.insert(client.settings.categories, cat) end,
		OpenToCategory = function(id) client.settings.opened = id end,
	}

	-- Loads the addon fresh with IWIN_DB set to saved, then fires ADDON_LOADED.
	function client.load(saved)
		frames, IWIN_DB, IWINMinimapButton = {}, saved, nil
		client.settings.categories, client.settings.checkboxes, client.settings.opened = {}, {}, nil
		local cns = {}
		local realPrint = print
		print = noop
		for _, f in ipairs({ "Rotations.lua", "Core.lua", "Minimap.lua" }) do
			assert(loadfile(f))("IWIN-forever", cns)
		end
		for _, f in ipairs(frames) do
			if f._events.ADDON_LOADED and f._scripts.OnEvent then f._scripts.OnEvent(f, "ADDON_LOADED", "IWIN-forever") end
		end
		print = realPrint
		return cns
	end
end

-- Width, height and bits per pixel from a TGA header.
local function tga(path)
	local f = assert(io.open(path, "rb"))
	local h = f:read(18)
	f:close()
	return h:byte(13) + h:byte(14) * 256, h:byte(15) + h:byte(16) * 256, h:byte(17)
end

test("the toc's icon is the CurseForge avatar, and both icons are 64x64 32-bit TGAs", function()
	local icon, listed
	for line in io.lines("IWIN-forever.toc") do
		icon = icon or line:match("^## IconTexture: (.+)$")
		if line == "Minimap.lua" then listed = true end
	end
	eq(icon, "Interface\\AddOns\\IWIN-forever\\media\\icon")
	eq(listed, true, "Minimap.lua in the toc")
	for _, name in ipairs({ "icon", "minimap" }) do
		local w, h, bpp = tga("media/" .. name .. ".tga")
		eq(w .. "x" .. h .. "x" .. bpp, "64x64x32", name)
	end
end)

test("the options page has a minimap checkbox that starts off, and no button is made", function()
	client.load(nil)
	eq(#client.settings.categories, 1)
	eq(client.settings.categories[1].name, "IWIN")
	local box = client.settings.checkboxes[1]
	eq(box.name, "Show minimap button")
	eq(box.default, false)
	eq(box:GetValue(), false)
	eq(IWINMinimapButton, nil)
end)

test("ticking the box shows the minimap button; left-click hides and shows the IWIN button", function()
	client.load(nil)
	local box = client.settings.checkboxes[1]
	box:SetValue(true)
	local b = IWINMinimapButton
	eq(b:IsShown(), true)
	eq(IWIN_DB.minimap.show, true, "saved")
	eq(b.icon._texture, "Interface\\AddOns\\IWIN-forever\\media\\minimap")
	local p = b._point
	eq(math.abs(p[4] - math.cos(math.rad(275)) * 75) < 0.01 and math.abs(p[5] - math.sin(math.rad(275)) * 75) < 0.01, true, "at 275 degrees")
	b._scripts.OnClick(b, "LeftButton")
	eq(IWIN_DB.shown, false)
	eq(IWIN_Button:IsShown(), false)
	eq(b.icon._desaturated, true, "grey while hidden")
	client.combat = true
	local realPrint, said = print, nil
	print = function(msg) said = msg end
	b._scripts.OnClick(b, "LeftButton")
	print = realPrint
	eq(said and said:find("Not in combat") ~= nil, true, "says why")
	eq(IWIN_DB.shown, false, "not in combat")
	client.combat = false
	b._scripts.OnClick(b, "LeftButton")
	eq(IWIN_DB.shown, true)
	eq(b.icon._desaturated, false)
	b._scripts.OnClick(b, "RightButton")
	eq(client.settings.opened, "IWIN")
	box:SetValue(false)
	eq(b:IsShown(), false)
end)

test("a saved minimap button comes back at login", function()
	client.load({ minimap = { show = true, angle = 90 } })
	eq(IWINMinimapButton:IsShown(), true)
	eq(math.abs(IWINMinimapButton._point[5] - 75) < 0.01, true)
end)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)

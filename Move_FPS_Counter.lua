-- Move FPS Counter
-- Moves, styles and remembers the game's default FPS counter on every version
-- of the game. One shared implementation; at load the runtime picks the flavor:
--   * modern clients: the FramerateFrame from Blizzard_FramerateFrame
--   * classic clients: the FramerateLabel/FramerateText fontstrings on WorldFrame
-- Once placed, a slow guard timer puts the counter back on its stored spot if
-- a later Blizzard re-anchor or another addon displaces it. The guard is a
-- timer, not a method override: replacing FramerateFrame's ClearAllPoints /
-- SetPoint taints MicroMenu's layout path, and the taint then blocks the
-- protected OverrideActionBar:Show() during action-bar transitions (the Aqir
-- invasion freeze). The guard is the only repeating timer (0.25s, only while
-- placed); everything else is event driven, with no per-frame code outside an
-- active drag. /movefps opens the config window (with a move mode that makes
-- the counter drag-movable), /movefps reset restores the defaults.
--
-- Midnight (12.x) restrictions: nothing this addon touches can become
-- secret-marked (it ingests no unit/combat/aura data -- framerate text only),
-- so every op just attempts, with no restriction checks and no queues. If the
-- engine ever refuses, it errors loudly instead of failing silently. The only
-- guards are crash-safety (nil reads abort geometry) and correctness (the
-- placed-state position guard, the already-there early-outs).

local ADDON_NAME = "Move_FPS_Counter";

-- ingame instructions
local exitColor = "|r";
local colorOrange = "|cFFDF9F1F";
local function MoveFPS_instructions()
	-- commands sit outside the color spans, so they render in the chat's
	-- default white while the surrounding text stays orange
	print(colorOrange .. "Use " .. exitColor .. "/movefps" .. colorOrange .. " to open the configuration window." .. exitColor);
	print(colorOrange .. "Use " .. exitColor .. "/movefps reset" .. colorOrange .. " to restore the defaults." .. exitColor);
end

local ANCHOR_LIST = { "CENTER", "TOP", "TOPRIGHT", "RIGHT", "BOTTOMRIGHT", "BOTTOM", "BOTTOMLEFT", "LEFT", "TOPLEFT" };
-- from a region's center to its anchor point, in half-dimensions
local ANCHOR_DELTAS = {
	CENTER = { 0, 0 },
	TOP = { 0, 1 }, TOPRIGHT = { 1, 1 }, RIGHT = { 1, 0 }, BOTTOMRIGHT = { 1, -1 },
	BOTTOM = { 0, -1 }, BOTTOMLEFT = { -1, -1 }, LEFT = { -1, 0 }, TOPLEFT = { -1, 1 },
};
local STRATAS = { "BACKGROUND", "LOW", "MEDIUM", "HIGH", "DIALOG", "FULLSCREEN", "FULLSCREEN_DIALOG", "TOOLTIP" };
local MAX_STRATA = #STRATAS;
-- the strata picker shows digits, not names: FULLSCREEN_DIALOG would clip
-- against the arrow column, and a digit needs no width. Display-only:
-- db.strata keeps the 1-8 STRATAS index, shown as 2-9.
local function MoveFPS_StrataLabel(i)
	return tostring(i + 1);
end
local MoveFPS_STRATA_LABELS = {};
for i = 1, MAX_STRATA do
	MoveFPS_STRATA_LABELS[i] = MoveFPS_StrataLabel(i);
end

local defaults = {
	x = 0, y = 0;   -- position of the counter's anchor point, in counter units from the screen center
	anchor = "CENTER", -- which part of the counter stays put when the text width fluctuates
	placed = false,    -- false: the game's own placement is left untouched
	decimals = 1,      -- decimal places shown for the framerate, 0-2
	remember = true,   -- remember the counter's shown/hidden state
	toggle = true,     -- the remembered state itself
	showLabel = true,  -- show the "FPS:" prefix before the number
	color = "FFFFFF",  -- RRGGBB hex text color (default stock white)
	win = { x = 0, y = 0 }, -- config window position, relative to screen center
	-- size is backfilled with the game's own default font size at login
};

local MIN_SIZE, MAX_SIZE = 1, 64;
local MAX_COORD = 100000;
local DEFAULT_COLOR = "FFFFFF";

-- config window geometry: initial control column (the layout pass below
-- refines it); label gap; InputBoxTemplate left border cap nudge (~5px);
-- dropdown arrow-column padding; info-icon size and gap
local MoveFPS_CONTROL_X = 104;
local MoveFPS_LABEL_GAP = 12;
local MoveFPS_BOX_NUDGE = 5;
local MoveFPS_DROPDOWN_PAD = 40;
local MoveFPS_ICON_SIZE = 16;
local MoveFPS_ICON_GAP = 6;

-- All shared state is declared HERE, above every function that reads or
-- writes it: Lua upvalues bind at closure creation, so a later `local` would
-- leave earlier functions writing to a same-named global instead.
local db; -- alias for the Move_FPS_Counter SavedVariables table, set on ADDON_LOADED
local MoveFPS_frame;        -- modern clients only: FramerateFrame as a whole
local MoveFPS_label;        -- the "FPS" label fontstring
local MoveFPS_text;         -- the number fontstring
local MoveFPS_regions = {}; -- regions whose anchors we own and keep in place
local MoveFPS_orig = {};    -- [region] = Blizzard's methods and anchors
local MoveFPS_toggle;       -- the flavor's toggle for the counter's visibility
local MoveFPS_guardTimer;   -- slow re-assert timer while the counter is placed
local MoveFPS_strataCarrier; -- classic only: frame that carries the fontstrings' strata
local stockStrata;          -- the game's own counter strata, captured at load
local stockStrataIndex = 3; -- db.strata value matching stockStrata (MEDIUM until captured)
local gameDefaultSize = 12; -- the game's own counter font size, captured at load
local options, dragProxy;   -- config window and its drag preview, created below
local RefreshWindow;        -- assigned with the config window
local counterShownSnapshot;    -- the counter's visibility before configuring
local counterTouchedWhileOpen; -- the player toggled visibility while configuring
local MoveFPS_grabDX, MoveFPS_grabDY; -- cursor offset from the anchor point at grab time
local MoveFPS_stateLoaded = false;    -- flavor resolved + db backfilled
local MoveFPS_initDone = false;       -- one-time login restore finished
local MoveFPS_worldHooked = false;    -- WorldFrame click-away hook installed once
local MoveFPS_dragActive = false;     -- a drag gesture is in flight
local MoveFPS_quietVisibility = false; -- programmatic Show/Hide: don't track as a user toggle
local MoveFPS_labelHidden = false;    -- true while the "FPS:" label is hidden by db.showLabel
local MoveFPS_colorSession = 0;       -- invalidates stale ColorPicker cancel/swatch after reset
local MoveFPS_CancelSettle;           -- assigned below: stop the bounded settle re-measure
local MoveFPS_UpdateDragProxyAnchors; -- assigned below: hug visible counter regions

local function MoveFPS_Round2(v)
	return math.floor(v * 100 + 0.5) / 100;
end

local function MoveFPS_Round1(v)
	return math.floor(v * 10 + 0.5) / 10;
end

-- a cursor or slider reading the client cannot produce (0/0, inf) must never
-- be committed: keep the value already stored
local function MoveFPS_Finite(v)
	return type(v) == "number" and v == v and math.abs(v) ~= math.huge;
end

local function MoveFPS_FiniteOr(value, fallback)
	if MoveFPS_Finite(value) then
		return value;
	end
	return fallback;
end

local function MoveFPS_ValidSize(n)
	return MoveFPS_Finite(n) and n >= MIN_SIZE and n <= MAX_SIZE;
end

local function MoveFPS_ValidCoord(v)
	return MoveFPS_Finite(v) and v >= -MAX_COORD and v <= MAX_COORD;
end

local function MoveFPS_ClampUnit(v)
	if not MoveFPS_Finite(v) then
		return 1;
	end
	if v < 0 then return 0; end
	if v > 1 then return 1; end
	return v;
end

local function MoveFPS_ParseHex(text)
	if type(text) ~= "string" then
		return nil;
	end
	local hex = string.match(text, "^%s*#?(%x%x%x%x%x%x)%s*$");
	if hex then
		return string.upper(hex);
	end
	return nil;
end

local function MoveFPS_NormalizeColor(hex)
	return MoveFPS_ParseHex(hex) or DEFAULT_COLOR;
end

local function MoveFPS_HexToRGB(hex)
	if type(hex) ~= "string" then
		return 1, 1, 1;
	end
	local r, g, b = string.match(hex, "^(%x%x)(%x%x)(%x%x)$");
	if not r then
		return 1, 1, 1;
	end
	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255;
end

local function MoveFPS_RGBToHex(r, g, b)
	return string.format("%02X%02X%02X",
		math.floor(MoveFPS_ClampUnit(r) * 255 + 0.5),
		math.floor(MoveFPS_ClampUnit(g) * 255 + 0.5),
		math.floor(MoveFPS_ClampUnit(b) * 255 + 0.5));
end

-- recursive default backfill; never overwrites an existing value
local function MergeDefaults(t, d)
	for k, v in pairs(d) do
		if type(v) == "table" then
			if type(t[k]) ~= "table" then
				t[k] = {};
			end
			MergeDefaults(t[k], v);
		elseif t[k] == nil then
			t[k] = v;
		end
	end
end

-- upgrade older tables: they stored the coords of the counter's anchor point,
-- which is still what x/y mean today; only the anchor point used to be fixed
-- (the old vanilla flavor hardcoded its RIGHT point, the others stored one).
-- Returns true when the table predates v2 (no placed field was ever written),
-- so the caller can greet the upgrading player
local function MoveFPS_BackfillLegacy(dbt)
	local hadPlaced = dbt.placed ~= nil;
	if not hadPlaced then
		-- v1's slash parser accepted arbitrarily large coordinates; only a
		-- stored position that is nonzero AND within the valid range counts
		-- as configured, so garbage falls back to the game's placement
		local x = MoveFPS_Round2(tonumber(dbt.x) or 0);
		local y = MoveFPS_Round2(tonumber(dbt.y) or 0);
		dbt.placed = (MoveFPS_ValidCoord(x) and x ~= 0) or (MoveFPS_ValidCoord(y) and y ~= 0);
	end
	if dbt.anchor == nil then
		if not hadPlaced and dbt.placed then
			dbt.anchor = "RIGHT"; -- old vanilla flavor placement
		else
			dbt.anchor = "CENTER";
		end
	end
	return not hadPlaced;
end

local function MoveFPS_Sanitize(dbt)
	dbt.x = MoveFPS_Round2(tonumber(dbt.x) or 0);
	dbt.y = MoveFPS_Round2(tonumber(dbt.y) or 0);
	if not MoveFPS_ValidCoord(dbt.x) then dbt.x = 0; end
	if not MoveFPS_ValidCoord(dbt.y) then dbt.y = 0; end
	if not ANCHOR_DELTAS[dbt.anchor] then dbt.anchor = "CENTER"; end
	if dbt.strata ~= nil then
		dbt.strata = math.floor(tonumber(dbt.strata) or 0);
		if not MoveFPS_Finite(dbt.strata) or dbt.strata < 1 or dbt.strata > MAX_STRATA then
			dbt.strata = nil; -- unknown: backfilled with the game's own strata below
		end
	end
	dbt.size = MoveFPS_Round1(tonumber(dbt.size) or gameDefaultSize);
	if not MoveFPS_ValidSize(dbt.size) then dbt.size = gameDefaultSize; end
	dbt.decimals = math.floor(tonumber(dbt.decimals) or 1);
	if not MoveFPS_Finite(dbt.decimals) or dbt.decimals < 0 or dbt.decimals > 2 then dbt.decimals = 1; end
	dbt.placed = dbt.placed and true or false;
	dbt.remember = dbt.remember and true or false;
	dbt.toggle = dbt.toggle and true or false;
	dbt.showLabel = dbt.showLabel and true or false;
	dbt.color = MoveFPS_NormalizeColor(dbt.color);
	if type(dbt.win) ~= "table" then
		dbt.win = {};
	end
	dbt.win.x = MoveFPS_Round2(tonumber(dbt.win.x) or 0);
	dbt.win.y = MoveFPS_Round2(tonumber(dbt.win.y) or 0);
	if not MoveFPS_ValidCoord(dbt.win.x) then dbt.win.x = 0; end
	if not MoveFPS_ValidCoord(dbt.win.y) then dbt.win.y = 0; end
end

-- ----------------------------------------------------------------------------
-- core: placement, size, visibility
-- ----------------------------------------------------------------------------

local function MoveFPS_ApplyAnchor(region, point, relativeTo, relativePoint, x, y)
	local orig = MoveFPS_orig[region];
	orig.clear(region);
	orig.setPoint(region, point, relativeTo, relativePoint, x, y);
end

-- The full anchor set a region has right now. A stock frame can carry more
-- than one point (stretched layouts, another addon's anchors): restoring only
-- the first would resize or move it, so every point is kept.
local function MoveFPS_CurrentPoints(region)
	local points = {};
	local count = region.GetNumPoints and region:GetNumPoints() or 1;
	for i = 1, count do
		local ok, point, relativeTo, relativePoint, x, y = pcall(region.GetPoint, region, i);
		if ok and point then
			points[#points + 1] = { point, relativeTo, relativePoint, x, y };
		end
	end
	return points;
end

local function MoveFPS_RestorePoints(region, points)
	local orig = MoveFPS_orig[region];
	orig.clear(region);
	for _, p in ipairs(points) do
		orig.setPoint(region, p[1], p[2], p[3], p[4], p[5]);
	end
end

-- The region that carries the counter's anchor: FramerateFrame on modern
-- clients, FramerateLabel on classic while the "FPS:" label is shown, or
-- FramerateText on classic when the label is hidden.
local function MoveFPS_AnchorRegion()
	if MoveFPS_frame then
		return MoveFPS_frame;
	end
	if db and not db.showLabel then
		return MoveFPS_text;
	end
	return MoveFPS_label;
end

-- Only a counter the player placed gets anchored; an unplaced one must keep
-- behaving exactly like stock (including every later Blizzard re-anchor).
local function MoveFPS_ApplyPosition()
	if not db.placed then
		return;
	end
	if MoveFPS_frame then
		MoveFPS_ApplyAnchor(MoveFPS_frame, db.anchor, UIParent, "CENTER", db.x, db.y);
	elseif db.showLabel then
		MoveFPS_ApplyAnchor(MoveFPS_label, db.anchor, UIParent, "CENTER", db.x, db.y);
		MoveFPS_ApplyAnchor(MoveFPS_text, "LEFT", MoveFPS_label, "RIGHT", 0, 0);
	else
		MoveFPS_ApplyAnchor(MoveFPS_text, db.anchor, UIParent, "CENTER", db.x, db.y);
	end
end

-- Hands the counter's anchors back to the game. Used by /movefps reset (only
-- when the player had placed it) and once at load on classic, where the
-- strata carrier reparent must leave the stock counter exactly where the game
-- put it. Never called afterwards on an unplaced counter, so Blizzard's own
-- re-anchoring keeps applying while the counter has never been moved.
local function MoveFPS_RestoreStockAnchors()
	for _, region in ipairs(MoveFPS_regions) do
		local points = MoveFPS_orig[region].points;
		if points and #points > 0 then
			MoveFPS_RestorePoints(region, points);
		end
	end
end

-- Position guard: never replace Blizzard's frame methods. Overriding
-- FramerateFrame's ClearAllPoints/SetPoint taints MicroMenu's layout path
-- (MicroMenu:ResetMicroMenuPosition -> MicroMenu:Layout ->
-- FramerateFrame:UpdatePosition, which calls those methods), and the tainted
-- path then blocks the protected OverrideActionBar:Show() a few calls later in
-- ValidateActionBarTransition. That is the Aqir invasion action-bar freeze:
-- only the main bar remains and the override bar loops its slide animation.
-- Re-assert the stored point from a slow timer instead, so no Blizzard code
-- ever reads an addon-owned method.
local MOVE_GUARD_INTERVAL = 0.25;

local function MoveFPS_RegionOnPoint(region, point, relativeTo, relativePoint, x, y)
	if not region then
		return false;
	end
	local count = region.GetNumPoints and region:GetNumPoints() or 0;
	if count ~= 1 then
		return false;
	end
	local gotPoint, gotRelativeTo, gotRelativePoint, gotX, gotY = region:GetPoint(1);
	if gotPoint ~= point or gotRelativeTo ~= relativeTo or gotRelativePoint ~= relativePoint then
		return false;
	end
	return math.abs((gotX or 0) - x) <= 0.01 and math.abs((gotY or 0) - y) <= 0.01;
end

local function MoveFPS_PositionIsCurrent()
	if MoveFPS_frame then
		return MoveFPS_RegionOnPoint(MoveFPS_frame, db.anchor, UIParent, "CENTER", db.x, db.y);
	elseif not db.showLabel then
		return MoveFPS_RegionOnPoint(MoveFPS_text, db.anchor, UIParent, "CENTER", db.x, db.y);
	end
	return MoveFPS_RegionOnPoint(MoveFPS_label, db.anchor, UIParent, "CENTER", db.x, db.y)
		and MoveFPS_RegionOnPoint(MoveFPS_text, "LEFT", MoveFPS_label, "RIGHT", 0, 0);
end

local function MoveFPS_GuardTick()
	MoveFPS_guardTimer = nil;
	if not (db and db.placed) then
		return;
	end
	if not MoveFPS_PositionIsCurrent() then
		MoveFPS_ApplyPosition();
	end
	if C_Timer and C_Timer.NewTimer then
		MoveFPS_guardTimer = C_Timer.NewTimer(MOVE_GUARD_INTERVAL, MoveFPS_GuardTick);
	end
end

local function MoveFPS_StartGuard()
	if MoveFPS_guardTimer or not (db and db.placed) then
		return;
	end
	if C_Timer and C_Timer.NewTimer then
		MoveFPS_guardTimer = C_Timer.NewTimer(MOVE_GUARD_INTERVAL, MoveFPS_GuardTick);
	end
end

local function MoveFPS_StopGuard()
	if MoveFPS_guardTimer then
		MoveFPS_guardTimer:Cancel();
		MoveFPS_guardTimer = nil;
	end
end

-- places the counter at the stored spot from now on (any input path)
local function MoveFPS_Place()
	db.placed = true;
	if MoveFPS_CancelSettle then
		MoveFPS_CancelSettle(); -- the user's own spot wins over the settle re-measure
	end
	MoveFPS_ApplyPosition();
	MoveFPS_StartGuard();
end

local function MoveFPS_ApplyTextSize(region)
	if not (region and region.GetFont) then
		return;
	end
	local font, _, flags = region:GetFont();
	if font then
		region:SetFont(font, db.size, flags);
	end
end

local function MoveFPS_ApplySize()
	MoveFPS_ApplyTextSize(MoveFPS_label);
	MoveFPS_ApplyTextSize(MoveFPS_text);
end

local function MoveFPS_ApplyColor()
	if not db then
		return;
	end
	local r, g, b = MoveFPS_HexToRGB(db.color);
	if MoveFPS_label and MoveFPS_label.SetTextColor then
		MoveFPS_label:SetTextColor(r, g, b);
	end
	if MoveFPS_text and MoveFPS_text.SetTextColor then
		MoveFPS_text:SetTextColor(r, g, b);
	end
end

local function MoveFPS_SetColor(hex)
	if not db then
		return;
	end
	local norm = MoveFPS_ParseHex(hex);
	if not norm then
		return;
	end
	db.color = norm;
	MoveFPS_ApplyColor();
	if RefreshWindow then
		RefreshWindow();
	end
end

-- Modern clients size FramerateFrame from its fontstrings in Blizzard's
-- ResizeLayoutMixin, which normally runs on the frame's next OnUpdate. A
-- reset measures immediately after restoring the stock font size, so force
-- that layout first: otherwise the measurement uses the previous size and the
-- stored spot is half a size change away from where the counter really is.
-- Classic counters are plain fontstrings (no layout frame), so there is
-- nothing to force there.
local function MoveFPS_Relayout()
	if MoveFPS_frame and MoveFPS_frame.Layout then
		MoveFPS_frame:Layout();
	end
end

-- The counter's frame strata. Modern clients own a frame, so it is set on the
-- counter itself; classic counters are two plain fontstrings, which have no
-- strata of their own, so a carrier frame (parented to WorldFrame, still
-- unscaled) holds them and carries the strata. The game's own strata is the
-- default and is re-asserted by reset.
local function MoveFPS_ApplyStrata()
	if not db then
		return;
	end
	local target = MoveFPS_strataCarrier or MoveFPS_frame;
	local want = STRATAS[db.strata or 0] or stockStrata;
	if not (target and want) then
		return;
	end
	-- already there: leave the frame's own strata (and its inheritance) alone
	if target:GetFrameStrata() ~= want then
		target:SetFrameStrata(want);
	end
end

local function MoveFPS_SetStrata(strata)
	if not db then
		return;
	end
	db.strata = strata;
	MoveFPS_ApplyStrata();
	if RefreshWindow then
		RefreshWindow();
	end
end

local function MoveFPS_CounterShown()
	if MoveFPS_frame then
		return MoveFPS_frame:IsShown();
	end
	return MoveFPS_text:IsShown();
end

-- Show or hide the "FPS:" label prefix. On modern clients, re-anchors
-- FramerateText to FramerateFrame's TOPLEFT while hidden so ResizeLayoutFrame
-- shrinks tightly to the number with no leading gap. On classic, hides
-- FramerateLabel (and only re-shows it when the counter itself is shown).
local function MoveFPS_ApplyLabel()
	if not (db and MoveFPS_label and MoveFPS_text) then
		return;
	end
	local wantHide = not db.showLabel;
	if MoveFPS_frame then
		if wantHide then
			MoveFPS_label:Hide();
			if not MoveFPS_labelHidden then
				MoveFPS_text:ClearAllPoints();
				MoveFPS_text:SetPoint("TOPLEFT", MoveFPS_frame, "TOPLEFT", 0, 0);
				MoveFPS_labelHidden = true;
			end
		elseif MoveFPS_labelHidden then
			MoveFPS_label:Show();
			MoveFPS_text:ClearAllPoints();
			MoveFPS_text:SetPoint("LEFT", MoveFPS_label, "RIGHT", 0, 0);
			MoveFPS_labelHidden = false;
		end
	else
		if wantHide then
			MoveFPS_label:Hide();
			MoveFPS_labelHidden = true;
		elseif MoveFPS_labelHidden then
			if MoveFPS_CounterShown() then
				MoveFPS_label:Show();
			end
			MoveFPS_labelHidden = false;
		end
	end
	if dragProxy and MoveFPS_UpdateDragProxyAnchors then
		MoveFPS_UpdateDragProxyAnchors();
	end
end

-- The visibility as the player left it: the config window's preview
-- force-show is not the player's state, but their own toggle while
-- configuring is.
local function MoveFPS_PlayerVisibility()
	if options and options:IsShown() and not counterTouchedWhileOpen and counterShownSnapshot ~= nil then
		return counterShownSnapshot;
	end
	return MoveFPS_CounterShown();
end

-- programmatic Show/Hide (preview force-show and its undo): quiet, so the
-- visibility hooks never mistake it for the player's own toggle
local function MoveFPS_SetCounterShownQuietly(shown)
	MoveFPS_quietVisibility = true;
	if MoveFPS_frame then
		if shown then MoveFPS_frame:Show(); else MoveFPS_frame:Hide(); end
	else
		-- ToggleFramerate normally resets the throttle timer; the game's
		-- OnUpdate must never read it as nil
		if WorldFrame then
			WorldFrame.fpsTime = 0;
		end
		if shown then
			if not db or db.showLabel then
				MoveFPS_label:Show();
			else
				MoveFPS_label:Hide();
			end
			MoveFPS_text:Show();
		else
			MoveFPS_label:Hide();
			MoveFPS_text:Hide();
		end
	end
	MoveFPS_quietVisibility = false;
end

local function MoveFPS_OnToggled()
	if not db or MoveFPS_quietVisibility then
		return;
	end
	-- Classic's ToggleFramerate always calls FramerateLabel:Show() when
	-- showing the counter; keep the label hidden if the user turned it off.
	if not MoveFPS_frame and not db.showLabel and MoveFPS_label then
		MoveFPS_label:Hide();
	end
	if db.remember then
		-- store what the toggle actually did (never a blind flip: the config
		-- window's preview force-show would desync a flip counter)
		db.toggle = MoveFPS_CounterShown();
	end
	if options and options:IsShown() then
		-- the player changed visibility themselves while configuring
		counterTouchedWhileOpen = true;
	end
end

-- ----------------------------------------------------------------------------
-- coordinates
-- ----------------------------------------------------------------------------

-- the region's db.anchor point, read from its own rect (rect units)
local function MoveFPS_RectAnchorPoint(region)
	local left, right = region:GetLeft(), region:GetRight();
	local top, bottom = region:GetTop(), region:GetBottom();
	if not (left and right and top and bottom) then
		return nil, nil;
	end
	local delta = ANCHOR_DELTAS[db.anchor] or ANCHOR_DELTAS.CENTER;
	return (left + right) / 2 + delta[1] * (right - left) / 2,
		(top + bottom) / 2 + delta[2] * (top - bottom) / 2;
end

-- The counter's anchor point in stored units: the SetPoint offset from
-- UIParent's center that would put it exactly where it sits now. The counter
-- lives on WorldFrame on every flavor (scale 1, outside UIParent), so its
-- offsets are scale-1 units -- the cursor's own -- and are never divided by
-- UIParent's scale.
-- Rect reads cannot be converted with a fixed factor: for a region parented
-- outside UIParent each client flavor reports Get* values with its own scale
-- and origin. So the mapping is measured instead of assumed: pin the region
-- to two known UIParent spots, read the rect back, and solve the per-axis
-- affine mapping (scale and origin, so even a flipped or offset convention
-- cancels). Everything runs inside the calling handler and the region's own
-- point(s) are restored before returning, so nothing renders mid-measure.
-- The anchored region is the label on classic (the number hangs off its
-- right edge), so its own rect is what the anchor point is measured on.
local function MoveFPS_MeasuredAnchor()
	local region = MoveFPS_AnchorRegion();
	local gx, gy = MoveFPS_RectAnchorPoint(region);
	if gx == nil or gy == nil then
		return nil, nil;
	end
	local CAL = 100;
	local saved = MoveFPS_CurrentPoints(region);
	MoveFPS_ApplyAnchor(region, "CENTER", UIParent, "CENTER", 0, 0);
	local k1x, k1y = region:GetCenter();
	MoveFPS_ApplyAnchor(region, "CENTER", UIParent, "CENTER", CAL, CAL);
	local k2x, k2y = region:GetCenter();
	MoveFPS_RestorePoints(region, saved); -- exactly where it was when we started
	if k1x == nil or k1y == nil or k2x == nil or k2y == nil then
		return nil, nil;
	end
	local sx = (k2x - k1x) / CAL;
	local sy = (k2y - k1y) / CAL;
	if math.abs(sx) < 1e-8 then sx = 1; end
	if math.abs(sy) < 1e-8 then sy = 1; end
	-- read = read(offset 0) + slope * offset, solved per axis
	local x, y = (gx - k1x) / sx, (gy - k1y) / sy;
	if not (MoveFPS_Finite(x) and MoveFPS_Finite(y)) then
		return nil, nil; -- nonsensical geometry: no box beats a wrong box
	end
	return x, y;
end

-- with the counter sitting on its game placement, remember that spot as real
-- center-relative coordinates so the x/y boxes tell the truth before the
-- first move. Rounded: raw float32 layout reads would overflow the boxes.
local function MoveFPS_StoreGamePlacement()
	local x, y = MoveFPS_MeasuredAnchor();
	if x == nil or y == nil then
		return false; -- unreadable: no box beats a wrong box
	end
	db.x, db.y = MoveFPS_Round2(x), MoveFPS_Round2(y);
	return true;
end

-- Login lays the counter out from its first rendered text, AFTER ADDON_LOADED.
-- The store above therefore measures whatever size the frame still has at load
-- (the XML placeholder on modern clients), and the spot the player actually
-- sees once the text renders differs by the half-width the layout adds. This
-- bounded re-measure follows the same product rule -- the boxes tell the truth
-- before the first move -- by waiting for the text to render and the frame's
-- width to hold steady for one step, then storing that settled spot once.
-- It only READS geometry: MoveFPS_MeasuredAnchor restores the region's own
-- point(s), so the counter never moves. One C_Timer per attempt, never
-- per-frame Lua; it stops on the user's first placement, on logout, or after
-- SETTLE_ATTEMPTS (about a second). Nothing is marked placed: only a real user
-- placement (drag/commit) may do that.
local SETTLE_STEP = 0.05;
local SETTLE_ATTEMPTS = 20;
local MoveFPS_settleTimer;  -- the pending attempt (cancellable)
local MoveFPS_settleLeft;   -- attempts left in this window
local MoveFPS_settleWidth;  -- last width read: settle = two equal reads

function MoveFPS_CancelSettle()
	if MoveFPS_settleTimer then
		MoveFPS_settleTimer:Cancel();
		MoveFPS_settleTimer = nil;
	end
	MoveFPS_settleLeft = nil;
	MoveFPS_settleWidth = nil;
end

-- true when the settled spot has been stored and the window stopped; false
-- while the counter is still rendering or resizing
local function MoveFPS_TryStoreSettled()
	if not (db and not db.placed and MoveFPS_text) then
		return false;
	end
	local text = MoveFPS_text:GetText();
	if text == nil or text == "" then
		return false; -- the number has not been rendered yet
	end
	local region = MoveFPS_AnchorRegion();
	local width = region and region.GetWidth and region:GetWidth();
	if not (MoveFPS_Finite(width) and width > 0) then
		return false;
	end
	if MoveFPS_settleWidth == nil then
		MoveFPS_settleWidth = width; -- first sighting: confirm it survives one step
		return false;
	end
	if math.abs(width - MoveFPS_settleWidth) > 0.01 then
		MoveFPS_settleWidth = width; -- still laying out: restart the confirmation
		return false;
	end
	local oldX, oldY = db.x, db.y;
	if MoveFPS_StoreGamePlacement() and (db.x ~= oldX or db.y ~= oldY) then
		-- the boxes may be open right now: they must never keep the placeholder
		if options and options:IsShown() and RefreshWindow then
			RefreshWindow();
		end
	end
	MoveFPS_CancelSettle();
	return true;
end

-- (Re)start the bounded settle window. Safe to call repeatedly: opening the
-- options window starts a fresh window (its preview may be what shows a
-- counter that was hidden through login); once db.placed is true it only
-- cancels.
local function MoveFPS_RefreshGamePlacement()
	if not (db and not db.placed) then
		MoveFPS_CancelSettle();
		return;
	end
	if not C_Timer or not C_Timer.NewTimer then
		return; -- no timer surface: keep the ADDON_LOADED fallback
	end
	MoveFPS_CancelSettle();
	MoveFPS_settleLeft = SETTLE_ATTEMPTS;
	local function Step()
		MoveFPS_settleTimer = nil;
		if not (db and not db.placed) then
			MoveFPS_CancelSettle();
			return;
		end
		if MoveFPS_TryStoreSettled() then
			return;
		end
		MoveFPS_settleLeft = MoveFPS_settleLeft - 1;
		if MoveFPS_settleLeft <= 0 then
			MoveFPS_CancelSettle(); -- never rendered (hidden all session): give up
			return;
		end
		MoveFPS_settleTimer = C_Timer.NewTimer(SETTLE_STEP, Step);
	end
	Step(); -- take the first sample now; wait a step only if not settled
end

-- Switching the anchor keeps the counter exactly where it is on screen: a
-- placed counter re-expresses its stored spot for the new anchor point (the
-- region's own size is in offset units, no measuring needed), an unplaced
-- one re-measures the game's spot so the boxes stay truthful.
local function MoveFPS_SetAnchor(anchor)
	if anchor == db.anchor or not ANCHOR_DELTAS[anchor] then
		return;
	end
	local old, new = ANCHOR_DELTAS[db.anchor], ANCHOR_DELTAS[anchor];
	db.anchor = anchor;
	if db.placed then
		local region = MoveFPS_AnchorRegion();
		local w, h = region:GetWidth(), region:GetHeight();
		if MoveFPS_Finite(w) and MoveFPS_Finite(h) then
			local dx, dy = (new[1] - old[1]) * w / 2, (new[2] - old[2]) * h / 2;
			local wasX, wasY = db.x, db.y;
			-- a switch at the coordinate limit must not store a spot the
			-- loader would treat as damaged: stay inside the range the
			-- input boxes accept
			db.x = math.max(-MAX_COORD, math.min(MAX_COORD, MoveFPS_Round2(db.x + dx)));
			db.y = math.max(-MAX_COORD, math.min(MAX_COORD, MoveFPS_Round2(db.y + dy)));
			if MoveFPS_dragActive then
				-- the grab is relative to the anchor point: shift it along by
				-- the distance the anchor point actually moved
				MoveFPS_grabDX, MoveFPS_grabDY = MoveFPS_grabDX - (db.x - wasX), MoveFPS_grabDY - (db.y - wasY);
			end
		end
		MoveFPS_ApplyPosition();
	else
		MoveFPS_StoreGamePlacement();
	end
	if RefreshWindow then
		RefreshWindow();
	end
end

local function MoveFPS_SetShowLabel(show)
	if not db then
		return;
	end
	db.showLabel = show and true or false;
	MoveFPS_ApplyLabel();
	if db.placed then
		MoveFPS_ApplyPosition();
	end
	MoveFPS_Relayout();
	if not db.placed then
		MoveFPS_StoreGamePlacement();
	end
	if RefreshWindow then
		RefreshWindow();
	end
end

-- ----------------------------------------------------------------------------
-- drag
-- ----------------------------------------------------------------------------

local function MoveFPS_EndDrag()
	MoveFPS_dragActive = false;
	if dragProxy then
		dragProxy:SetScript("OnUpdate", nil);
	end
end

-- real-time drag: the counter follows the cursor frame by frame. The math is
-- cursor-driven, never read back from the square: the square is anchored to
-- the counter it moves, so reading it would feed the counter's own movement
-- into the next update and run away. The OnUpdate script only exists while a
-- drag is active and is removed on release
local function MoveFPS_DragUpdate()
	if not (db and MoveFPS_dragActive) then
		return;
	end
	local cx, cy = GetCursorPosition(); -- the counter's own units (see MoveFPS_MeasuredAnchor)
	if not (MoveFPS_Finite(cx) and MoveFPS_Finite(cy)) then
		MoveFPS_EndDrag(); -- db keeps the last good spot
		return;
	end
	db.x = math.max(-MAX_COORD, math.min(MAX_COORD, MoveFPS_FiniteOr(MoveFPS_Round2(cx - MoveFPS_grabDX), db.x)));
	db.y = math.max(-MAX_COORD, math.min(MAX_COORD, MoveFPS_FiniteOr(MoveFPS_Round2(cy - MoveFPS_grabDY), db.y)));
	MoveFPS_Place();
	if RefreshWindow then
		RefreshWindow(); -- the x/y boxes update live while dragging
	end
end

local function MoveFPS_SetShown(region, shown)
	if shown then
		region:Show();
	else
		region:Hide();
	end
end

local function MoveFPS_SetMoveMode(on)
	if not dragProxy then
		return;
	end
	MoveFPS_SetShown(dragProxy, on);
	MoveFPS_SetShown(dragProxy.square, on);
	if not on then
		MoveFPS_EndDrag();
	end
	if options and options.moveBtn then
		options.moveBtn:SetText(on and "stop moving" or "move counter");
	end
end

MoveFPS_UpdateDragProxyAnchors = function()
	if not dragProxy then
		return;
	end
	for _, region in ipairs({ dragProxy.square, dragProxy }) do
		region:ClearAllPoints();
		if MoveFPS_frame then
			region:SetPoint("TOPLEFT", MoveFPS_frame, "TOPLEFT", 0, 0);
			region:SetPoint("BOTTOMRIGHT", MoveFPS_frame, "BOTTOMRIGHT", 0, 0);
		elseif db and not db.showLabel then
			region:SetPoint("TOPLEFT", MoveFPS_text, "TOPLEFT", 0, 0);
			region:SetPoint("BOTTOMRIGHT", MoveFPS_text, "BOTTOMRIGHT", 0, 0);
		else
			region:SetPoint("LEFT", MoveFPS_label, "LEFT", 0, 0);
			region:SetPoint("RIGHT", MoveFPS_text, "RIGHT", 0, 0);
			region:SetPoint("TOP", MoveFPS_label, "TOP", 0, 0);
			region:SetPoint("BOTTOM", MoveFPS_label, "BOTTOM", 0, 0);
		end
	end
end;

local function MoveFPS_BuildDragProxy()
	if dragProxy then
		return;
	end
	if not (MoveFPS_frame or MoveFPS_label) then
		return; -- unknown client layout: the counter is inert, nothing to drag
	end
	-- The green move-mode square must render BELOW the counter's text while
	-- still receiving the drag, so it is a BACKGROUND-layer texture inside
	-- the counter's own frame hierarchy (a frame's background layer draws
	-- under its artwork fontstrings), and the drag input is a fully
	-- transparent frame stacked above the text: the text stays readable while
	-- the invisible frame catches the mouse. Both hug the counter's exact
	-- visual rectangle through relative anchors, so they follow every counter
	-- move, label toggle and size change on their own. On classic the carrier
	-- is that hierarchy: sharing it also makes the overlay follow the
	-- elevated strata the picker sets.
	local parent = MoveFPS_strataCarrier or MoveFPS_frame or WorldFrame;
	local square = parent:CreateTexture(nil, "BACKGROUND");
	square:SetColorTexture(0, 1, 0, 0.5);
	local proxy = CreateFrame("Frame", "Move_FPS_CounterDragProxy", parent);
	proxy.square = square;
	dragProxy = proxy;
	MoveFPS_UpdateDragProxyAnchors();
	dragProxy:Hide();
	square:Hide();
	dragProxy:EnableMouse(true);
	-- No StartMoving anywhere: the built-in mover would fight the square's
	-- counter-relative anchors. The square is ONLY ever counter-anchored and
	-- the counter is ONLY ever cursor-driven: a single control loop.
	-- The grab starts on the press itself (no drag threshold), so the counter
	-- follows from the first pixel of movement.
	dragProxy:SetScript("OnMouseDown", function(self, button)
		if button ~= "LeftButton" or not db then
			return;
		end
		local cx, cy = GetCursorPosition(); -- the counter's own units
		if not (MoveFPS_Finite(cx) and MoveFPS_Finite(cy)) then
			return; -- cursor unreadable: refuse the grab without touching anything
		end
		-- capture where the cursor grabbed the counter relative to its anchor
		-- point. A placed counter needs no measuring: db already IS the anchor
		-- point's position, so the grab is exact whatever the ui scale. The
		-- first grab measures the game's spot once, so the counter is
		-- re-anchored exactly where it sits and only follows the cursor.
		local ax, ay = db.x, db.y;
		if not db.placed then
			ax, ay = MoveFPS_MeasuredAnchor();
			if ax == nil or ay == nil then
				return; -- unmeasurable: no grab beats a displacing grab
			end
		end
		MoveFPS_grabDX, MoveFPS_grabDY = cx - ax, cy - ay;
		MoveFPS_dragActive = true;
		self:SetScript("OnUpdate", MoveFPS_DragUpdate);
	end);
	dragProxy:SetScript("OnMouseUp", function(_, button)
		if button ~= "LeftButton" then
			return;
		end
		MoveFPS_DragUpdate(); -- exact final position (drag still active)
		MoveFPS_EndDrag();
	end);
	dragProxy:SetScript("OnHide", MoveFPS_EndDrag);
end

-- ----------------------------------------------------------------------------
-- config window, built inside a pcall: even if a widget template is missing
-- in some client flavor, the counter keeps working. A partial build simply
-- never assigns RefreshWindow (or the OnShow/OnHide scripts), and every
-- RefreshWindow call site is nil-guarded
-- ----------------------------------------------------------------------------

local MoveFPS_EDIT_BOX_KEYS = { "xBox", "yBox", "sizeBox", "colorBox" };

local function MoveFPS_ReleaseFocus()
	if not options then
		return;
	end
	for _, key in ipairs(MoveFPS_EDIT_BOX_KEYS) do
		local box = options[key];
		if box then
			box:ClearFocus();
		end
	end
end

local function MoveFPS_PlaceWindow()
	if options then
		options:ClearAllPoints();
		options:SetPoint("CENTER", UIParent, "CENTER", db.win.x, db.win.y);
		if RefreshWindow then
			RefreshWindow();
		end
	end
end

local function MoveFPS_MakeLabel(parent, text, fontObject, point, relativeTo, relPoint, x, y)
	local fs = parent:CreateFontString(nil, "OVERLAY");
	fs:SetFontObject(fontObject);
	fs:SetText(text);
	fs:SetPoint(point, relativeTo, relPoint, x, y);
	return fs;
end

-- Info icons: the spellbook's hi-res "i" (Interface\Common\Help-I,
-- present in the game data of every flavor), stretched full-canvas to 16px.
-- Deliberately a mouse-enabled Frame, not a Button: buttons press/highlight on
-- hover while this one does nothing on click. One icon sits between each row's
-- label and its control (labels are FontStrings, which never receive mouse
-- events). InputBox rows absorb the 5px border-cap nudge in the icon's offset
-- so every icon and label edge stays aligned.
local function MoveFPS_BuildInfoIcons()
	if not (options and options.xBox and options.xLabel
		and options.sizeBox and options.sizeLabel
		and options.decimals and options.decimalsLabel
		and options.anchorBtn and options.anchorBtn.MoveFPS_label
		and options.strataBtn and options.strataBtn.MoveFPS_label
		and options.colorSwatch and options.colorLabel
		and options.showLabel and options.showLabelLabel
		and options.remember and options.rememberLabel) then
		return;
	end
	if options.sizeLabel.MoveFPS_icon then
		return; -- built once
	end
	local rows = {
		{ control = options.xBox, label = options.xLabel,
			dx = -(MoveFPS_ICON_GAP + MoveFPS_BOX_NUDGE),
			tip = "Set the counter's X and Y coordinates from screen center.\nType exact values, or drag it in move mode." },
		{ control = options.sizeBox, label = options.sizeLabel,
			dx = -(MoveFPS_ICON_GAP + MoveFPS_BOX_NUDGE),
			tip = "Change the counter's text size.\nDefaults to the game's own font size." },
		{ control = options.decimals, label = options.decimalsLabel,
			dx = -MoveFPS_ICON_GAP,
			tip = "Choose how many decimal places the framerate shows (0, 1 or 2)." },
		{ control = options.anchorBtn, label = options.anchorBtn.MoveFPS_label,
			dx = -MoveFPS_ICON_GAP,
			tip = "Choose which part of the counter stays put when its width changes." },
		{ control = options.strataBtn, label = options.strataBtn.MoveFPS_label,
			dx = -MoveFPS_ICON_GAP,
			tip = "Selects the overlay preference (strata) of the FPS counter.\n2 = lowest\n9 = highest" },
		{ control = options.colorSwatch, label = options.colorLabel,
			dx = -MoveFPS_ICON_GAP,
			tip = "Set the color of the FPS text.\nClick the swatch for the color picker, or enter an RRGGBB hex code." },
		{ control = options.showLabel, label = options.showLabelLabel,
			dx = -MoveFPS_ICON_GAP,
			tip = "Show or hide the 'FPS:' prefix before the number." },
		{ control = options.remember, label = options.rememberLabel,
			dx = -MoveFPS_ICON_GAP,
			tip = "Remember whether the counter is shown or hidden between sessions." },
	};
	for _, row in ipairs(rows) do
		local icon = CreateFrame("Frame", nil, options);
		icon:SetSize(MoveFPS_ICON_SIZE, MoveFPS_ICON_SIZE);
		icon:SetPoint("RIGHT", row.control, "LEFT", row.dx, 0);
		icon:EnableMouse(true);
		local art = icon:CreateTexture(nil, "ARTWORK");
		art:SetAllPoints();
		art:SetTexture("Interface\\Common\\Help-I");
		row.label:ClearAllPoints();
		row.label:SetPoint("RIGHT", icon, "LEFT", -MoveFPS_ICON_GAP, 0);
		icon:SetScript("OnEnter", function(self)
			if GameTooltip then
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
				GameTooltip:SetText(row.tip);
				GameTooltip:Show();
			end
		end);
		icon:SetScript("OnLeave", function()
			if GameTooltip then
				GameTooltip:Hide();
			end
		end);
		row.label.MoveFPS_icon = icon;
	end
end

-- Enter applies the typed value; Escape or clicking away discards it. Either
-- way the box then shows the stored value again (formatted, so invalid input
-- visibly reverts). Passes raw text to onEnter so numeric and hex boxes share
-- one builder.
local function MoveFPS_MakeEditBox(parent, width, maxLetters, point, relativeTo, relPoint, x, y, onEnter)
	local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate");
	box:SetSize(width, 28);
	box:SetPoint(point, relativeTo, relPoint, x, y);
	-- the compact font is load-bearing for the coordinate boxes: the Large
	-- font makes "-100.00" (the first 7-glyph value) wider than the box's
	-- visible text area, and the EditBox's scroll/caret handling then clips
	-- and misplaces the digits. At this size even "-99999.99" fits.
	box:SetFontObject("GameFontHighlight");
	if box.SetTextInsets then
		-- left/right insets stay SYMMETRIC: SetJustifyH("CENTER") centers
		-- the text field, so any asymmetry visibly shifts the typed text off
		-- the box's middle; equal vertical insets center it vertically
		box:SetTextInsets(10, 10, 6, 6);
	end
	box:SetAutoFocus(false);
	box:SetMaxLetters(maxLetters);
	box:SetJustifyH("CENTER");
	local function Revert()
		if RefreshWindow then
			RefreshWindow();
		end
	end
	box:SetScript("OnEscapePressed", function(self)
		self:ClearFocus();
		Revert();
	end);
	box:SetScript("OnEnterPressed", function(self)
		-- read before ClearFocus: losing focus reverts the text
		local text = self:GetText();
		if db then
			onEnter(text);
		end
		self:ClearFocus();
		Revert();
	end);
	box:SetScript("OnEditFocusLost", Revert);
	return box;
end

local function MoveFPS_BuildOptionsWindow()
	if options then
		return;
	end
	options = CreateFrame("Frame", "Move_FPS_CounterOptions", UIParent, "BackdropTemplate");
	options:SetFrameStrata("HIGH");
	options:SetSize(320, 304);
	options:SetMovable(true);
	options:EnableMouse(true);
	options:SetClampedToScreen(true);
	-- the window moves from the press itself (no drag threshold)
	options:SetScript("OnMouseUp", function(self, button)
		if button ~= "LeftButton" or not self.moving then
			return;
		end
		self.moving = false;
		self:StopMovingOrSizing();
		if db then
			local pw, ph = UIParent:GetSize();
			local cx, cy = self:GetCenter();
			if pw == nil or ph == nil or cx == nil or cy == nil then
				return; -- unreadable: keep the last good window spot
			end
			db.win.x = MoveFPS_FiniteOr(MoveFPS_Round2(cx - pw / 2), db.win.x);
			db.win.y = MoveFPS_FiniteOr(MoveFPS_Round2(cy - ph / 2), db.win.y);
			MoveFPS_PlaceWindow();
		end
	end);
	options:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 16,
		insets = { left = 2, right = 2, top = 2, bottom = 2 },
	});
	options:SetBackdropColor(0, 0, 0, 0.85);
	options:Hide();

	-- clicking anywhere outside an edit box (on the window or on the world)
	-- gives keyboard focus back so the game chat works again
	options:SetScript("OnMouseDown", function(self, button)
		MoveFPS_ReleaseFocus();
		if button == "LeftButton" then
			self.moving = true;
			self:StartMoving();
		end
	end);
	if WorldFrame and not MoveFPS_worldHooked then
		MoveFPS_worldHooked = true;
		WorldFrame:HookScript("OnMouseUp", function()
			if options and options:IsShown() then
				MoveFPS_ReleaseFocus();
			end
		end);
	end

	-- close
	local close = CreateFrame("Button", nil, options, "UIPanelCloseButton");
	close:SetPoint("TOPRIGHT", options, "TOPRIGHT", -4, -4);
	close:SetScript("OnClick", function()
		options:Hide();
	end);

	-- move mode: only while it is on is the counter drag-movable; it sits
	-- centered at the top of the window
	options.moveBtn = CreateFrame("Button", nil, options, "UIPanelButtonTemplate");
	options.moveBtn:SetSize(140, 22); -- wide enough for the Large-font label
	if options.moveBtn.SetNormalFontObject then
		options.moveBtn:SetNormalFontObject("GameFontNormalLarge");
		options.moveBtn:SetHighlightFontObject("GameFontHighlightLarge");
		options.moveBtn:SetDisabledFontObject("GameFontNormalLarge");
	end
	options.moveBtn:SetText("move counter");
	options.moveBtn:SetPoint("TOP", options, "TOP", 0, -6);
	options.moveBtn:SetScript("OnClick", function()
		MoveFPS_BuildDragProxy();
		if dragProxy then
			MoveFPS_SetMoveMode(not dragProxy:IsShown());
		end
	end);

	-- position: x/y coordinates with two decimal places, side by side; the
	-- layout pass centers the pair horizontally
	options.xBox = MoveFPS_MakeEditBox(options, 80, 9, "TOPLEFT", options, "TOPLEFT", 68 + MoveFPS_BOX_NUDGE, -38, function(text)
		local v = tonumber(text);
		if v and MoveFPS_ValidCoord(v) then
			db.x = MoveFPS_Round2(v);
			MoveFPS_Place();
		end
	end);
	options.xLabel = MoveFPS_MakeLabel(options, "X", "GameFontNormalLarge", "RIGHT", options.xBox, "LEFT", -(MoveFPS_LABEL_GAP + MoveFPS_BOX_NUDGE), 0);
	options.yBox = MoveFPS_MakeEditBox(options, 80, 9, "TOPLEFT", options, "TOPLEFT", 188 + MoveFPS_BOX_NUDGE, -38, function(text)
		local v = tonumber(text);
		if v and MoveFPS_ValidCoord(v) then
			db.y = MoveFPS_Round2(v);
			MoveFPS_Place();
		end
	end);
	options.yLabel = MoveFPS_MakeLabel(options, "Y", "GameFontNormalLarge", "RIGHT", options.yBox, "LEFT", -(MoveFPS_LABEL_GAP + MoveFPS_BOX_NUDGE), 0);

	-- text size: one decimal place; defaults to the game's own size
	options.sizeBox = MoveFPS_MakeEditBox(options, 80, 5, "TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X + MoveFPS_BOX_NUDGE, -74, function(text)
		local v = tonumber(text);
		if v and MoveFPS_ValidSize(v) then
			db.size = MoveFPS_Round1(v);
			MoveFPS_ApplySize();
			MoveFPS_Relayout();
			if not db.placed then
				MoveFPS_StoreGamePlacement();
			end
		end
	end);
	options.sizeLabel = MoveFPS_MakeLabel(options, "Size", "GameFontNormalLarge", "RIGHT", options.sizeBox, "LEFT", -(MoveFPS_LABEL_GAP + MoveFPS_BOX_NUDGE), 0);

	-- decimals: compact slider, 0-2
	options.decimals = CreateFrame("Slider", nil, options, "OptionsSliderTemplate");
	options.decimals:SetSize(160, 14);
	options.decimals:SetPoint("TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X, -110);
	options.decimals:SetMinMaxValues(0, 2);
	options.decimals:SetValueStep(1);
	options.decimals:SetObeyStepOnDrag(true);
	for _, part in ipairs({ "Text", "Low", "High" }) do
		if options.decimals[part] then
			options.decimals[part]:Hide();
		end
	end
	options.decimalsLabel = MoveFPS_MakeLabel(options, "Decimals", "GameFontNormalLarge", "RIGHT", options.decimals, "LEFT", -MoveFPS_LABEL_GAP, 0);
	options.decimalsValue = MoveFPS_MakeLabel(options, "1", "GameFontNormalLarge", "LEFT", options.decimals, "RIGHT", 6, 0);
	options.decimals:SetScript("OnValueChanged", function(self, value)
		if MoveFPS_Finite(value) then
			value = math.floor(value + 0.5);
		else
			value = db and db.decimals or 1;
		end
		if value < 0 then value = 0; elseif value > 2 then value = 2; end
		if db and db.decimals ~= value then
			db.decimals = value;
			options.decimalsValue:SetText(tostring(value));
		end
		if value ~= self:GetValue() then
			self:SetValue(value); -- a refused reading snaps back to the stored stop
		end
	end);

	-- color: swatch button (opens WoW's ColorPickerFrame) + RRGGBB
	-- hex box right beside it so the player can either pick or paste a hex code
	options.colorSwatch = CreateFrame("Button", nil, options);
	options.colorSwatch:SetSize(24, 24);
	options.colorSwatch:SetPoint("TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X, -204);
	local swatchBg = options.colorSwatch:CreateTexture(nil, "BACKGROUND");
	swatchBg:SetAllPoints(options.colorSwatch);
	swatchBg:SetColorTexture(0.25, 0.25, 0.25, 1);
	options.colorSwatch.tex = options.colorSwatch:CreateTexture(nil, "OVERLAY");
	options.colorSwatch.tex:SetPoint("TOPLEFT", options.colorSwatch, "TOPLEFT", 1, -1);
	options.colorSwatch.tex:SetPoint("BOTTOMRIGHT", options.colorSwatch, "BOTTOMRIGHT", -1, 1);
	options.colorSwatch.tex:SetColorTexture(1, 1, 1, 1);
	options.colorSwatch:SetScript("OnClick", function()
		if not (db and ColorPickerFrame and ColorPickerFrame.SetupColorPickerAndShow) then
			return;
		end
		MoveFPS_ReleaseFocus();
		MoveFPS_colorSession = MoveFPS_colorSession + 1;
		local session = MoveFPS_colorSession;
		local origHex = db.color;
		local r, g, b = MoveFPS_HexToRGB(origHex);
		ColorPickerFrame:SetupColorPickerAndShow({
			r = r,
			g = g,
			b = b,
			hasOpacity = false,
			swatchFunc = function()
				if not db or session ~= MoveFPS_colorSession then
					return;
				end
				local r2, g2, b2 = ColorPickerFrame:GetColorRGB();
				db.color = MoveFPS_RGBToHex(r2, g2, b2);
				MoveFPS_ApplyColor();
				if RefreshWindow then
					RefreshWindow();
				end
			end,
			cancelFunc = function()
				if not db or session ~= MoveFPS_colorSession then
					return;
				end
				db.color = origHex;
				MoveFPS_ApplyColor();
				if RefreshWindow then
					RefreshWindow();
				end
			end,
		});
	end);
	options.colorLabel = MoveFPS_MakeLabel(options, "Color", "GameFontNormalLarge", "RIGHT", options.colorSwatch, "LEFT", -MoveFPS_LABEL_GAP, 0);
	options.colorBox = MoveFPS_MakeEditBox(options, 80, 7, "LEFT", options.colorSwatch, "RIGHT", 6 + MoveFPS_BOX_NUDGE, 0, function(text)
		MoveFPS_SetColor(text);
	end);

	-- show or hide the "FPS:" label prefix (unchecked = number only)
	options.showLabel = CreateFrame("CheckButton", "Move_FPS_CounterShowLabel", options, "UICheckButtonTemplate");
	options.showLabel:SetSize(22, 22);
	options.showLabel:SetPoint("TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X, -238);
	options.showLabelLabel = MoveFPS_MakeLabel(options, "Label", "GameFontNormalLarge", "RIGHT", options.showLabel, "LEFT", -MoveFPS_LABEL_GAP, 0);
	options.showLabel:SetScript("OnClick", function(self)
		if not db then
			return;
		end
		MoveFPS_SetShowLabel(self:GetChecked());
	end);

	-- remember the counter's visibility between sessions
	options.remember = CreateFrame("CheckButton", "Move_FPS_CounterRemember", options, "UICheckButtonTemplate");
	options.remember:SetSize(22, 22);
	options.remember:SetPoint("TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X, -268);
	options.rememberLabel = MoveFPS_MakeLabel(options, "Remember", "GameFontNormalLarge", "RIGHT", options.remember, "LEFT", -MoveFPS_LABEL_GAP, 0);
	options.remember:SetScript("OnClick", function(self)
		if not db then
			return;
		end
		db.remember = self:GetChecked() and true or false;
		if db.remember then
			db.toggle = MoveFPS_PlayerVisibility();
		end
	end);

	options:SetScript("OnShow", function()
		counterShownSnapshot = MoveFPS_CounterShown();
		counterTouchedWhileOpen = false;
		if not counterShownSnapshot then
			MoveFPS_SetCounterShownQuietly(true); -- live preview while configuring
		end
		options.moveBtn:SetText("move counter");
		if RefreshWindow then
			RefreshWindow();
		end
		-- the preview may be the first time the counter renders (it can start
		-- hidden): re-measure the settled spot before the boxes are read
		MoveFPS_RefreshGamePlacement();
	end);
	options:SetScript("OnHide", function(self)
		-- closing with an input box focused must hand the keyboard back
		MoveFPS_ReleaseFocus();
		-- hidden mid-move: finish the move so the spot is saved
		if self.moving then
			self:GetScript("OnMouseUp")(self, "LeftButton");
		end
		-- leaving the window also leaves move mode
		MoveFPS_SetMoveMode(false);
		MoveFPS_EndDrag();
		-- undo our preview force-show, but never a visibility change the
		-- player made themselves while the window was open
		if counterShownSnapshot == false and not counterTouchedWhileOpen then
			MoveFPS_SetCounterShownQuietly(false);
		end
		counterShownSnapshot = nil;
	end);

	-- shows the stored value unless the box already does (re-setting the
	-- same text would reset the caret and scroll for nothing)
	local function SyncBox(box, text)
		if box:GetText() ~= text then
			box:SetText(text);
		end
	end

	function RefreshWindow()
		if not db then
			return;
		end
		SyncBox(options.xBox, string.format("%.2f", db.x));
		SyncBox(options.yBox, string.format("%.2f", db.y));
		SyncBox(options.sizeBox, string.format("%.1f", db.size));
		options.decimalsValue:SetText(tostring(db.decimals));
		if math.floor(options.decimals:GetValue() + 0.5) ~= db.decimals then
			options.decimals:SetValue(db.decimals);
		end
		if options.anchorBtn then
			options.anchorBtn:SetText(db.anchor);
		end
		if options.strataBtn then
			options.strataBtn:SetText(MoveFPS_StrataLabel(db.strata or stockStrataIndex));
		end
		if options.colorSwatch and options.colorSwatch.tex then
			local r, g, b = MoveFPS_HexToRGB(db.color);
			options.colorSwatch.tex:SetColorTexture(r, g, b, 1);
		end
		if options.colorBox then
			SyncBox(options.colorBox, db.color);
		end
		if options.showLabel then
			options.showLabel:SetChecked(db.showLabel);
		end
		options.remember:SetChecked(db.remember);
	end
end

-- the pickers need the menu system; load it lazily where it is not loaded yet,
-- and fall back to a cycling button where it does not exist
local function MoveFPS_EnsureMenuUtil()
	if not MenuUtil then
		local loadAddOn = C_AddOns and C_AddOns.LoadAddOn;
		if loadAddOn then
			pcall(loadAddOn, "Blizzard_Menu");
		end
	end
end

-- Size a dropdown from its entries, measured live: a scratch
-- FontString in the dropdown font carries each entry, so the width follows the
-- client's real metrics without hardcoded widths.
local function MoveFPS_MeasureDropdown(entries)
	local scratch = options.MoveFPS_scratch;
	if not scratch then
		scratch = options:CreateFontString(nil, "OVERLAY");
		scratch:SetFontObject("GameFontHighlightLarge");
		options.MoveFPS_scratch = scratch;
	end
	local widest = 0;
	for _, text in ipairs(entries) do
		scratch:SetText(text);
		local w = scratch:GetStringWidth();
		if w and w > widest then
			widest = w;
		end
	end
	return math.ceil(widest) + MoveFPS_DROPDOWN_PAD;
end

local function MoveFPS_StyleDropdown(button, label, rowTop, entries)
	button:SetSize(MoveFPS_MeasureDropdown(entries), 24);
	button:SetPoint("TOPLEFT", options, "TOPLEFT", MoveFPS_CONTROL_X, rowTop);
	if button.Text then
		-- the classic template right-aligns the text at a small size
		button.Text:SetFontObject("GameFontHighlightLarge");
		button.Text:SetJustifyH("LEFT");
	end
	button.MoveFPS_label = MoveFPS_MakeLabel(options, label, "GameFontNormalLarge", "RIGHT", button, "LEFT", -MoveFPS_LABEL_GAP, 0);
end

-- Both pickers (anchor and strata) share one table-driven picker/fallback
-- split: a dropdown where the menu system exists, a cycling
-- button where it does not.
local function MoveFPS_BuildPicker(spec)
	local btn = CreateFrame("DropdownButton", nil, options, "WowStyle1DropdownTemplate");
	local ok, err = pcall(function()
		btn:SetupMenu(function(_, rootDescription)
			if not db then
				return;
			end
			for i, text in ipairs(spec.labels) do
				local val = spec.valueAt(i);
				rootDescription:CreateRadio(text,
					function(data)
						return spec.get() == data;
					end,
					function(data)
						spec.set(data);
					end, val);
			end
		end);
	end);
	if not ok then
		pcall(function() btn:Hide(); end);
		error(err);
	end
	MoveFPS_StyleDropdown(btn, spec.label, spec.rowTop, spec.labels);
	options[spec.key] = btn;
	options[spec.labelKey] = btn.MoveFPS_label;
end

local function MoveFPS_BuildPickerFallback(spec)
	local btn = CreateFrame("Button", nil, options, "UIPanelButtonTemplate");
	MoveFPS_StyleDropdown(btn, spec.label, spec.rowTop, spec.labels);
	btn:SetScript("OnClick", function()
		if not db then
			return;
		end
		local cur = spec.get();
		local curIdx = 0;
		for i = 1, #spec.labels do
			if spec.valueAt(i) == cur then
				curIdx = i;
				break;
			end
		end
		spec.set(spec.valueAt(curIdx % #spec.labels + 1));
	end);
	options[spec.key] = btn;
	options[spec.labelKey] = btn.MoveFPS_label;
end

local MoveFPS_PICKERS = {
	{ key = "anchorBtn", labelKey = "anchorLabel", label = "Anchor", rowTop = -140, labels = ANCHOR_LIST,
		get = function() return db.anchor; end,
		set = function(v) MoveFPS_SetAnchor(v); end,
		valueAt = function(i) return ANCHOR_LIST[i]; end },
	{ key = "strataBtn", labelKey = "strataLabel", label = "Strata", rowTop = -172, labels = MoveFPS_STRATA_LABELS,
		get = function() return db.strata or stockStrataIndex; end,
		set = function(v) MoveFPS_SetStrata(v); end,
		valueAt = function(i) return i; end },
};

-- Center the widest label+icon+control row in the window, then
-- left-align every other single-column control to that row's control edge.
-- The side-by-side X/Y row is centered independently as a pair.
local function MoveFPS_LayoutControls()
	if not (options and options.xBox and options.xLabel and options.yBox and options.yLabel
		and options.sizeBox and options.sizeLabel
		and options.decimals and options.decimalsLabel and options.decimalsValue
		and options.anchorBtn and options.anchorBtn.MoveFPS_label
		and options.strataBtn and options.strataBtn.MoveFPS_label
		and options.colorSwatch and options.colorBox and options.colorLabel
		and options.showLabel and options.showLabelLabel
		and options.remember and options.rememberLabel) then
		return;
	end
	local iconSpan = MoveFPS_ICON_GAP + MoveFPS_ICON_SIZE + MoveFPS_ICON_GAP;
	local function shift(control, x)
		local point, relTo, relPoint, _, y = control:GetPoint(1);
		if not point then
			return;
		end
		control:ClearAllPoints();
		control:SetPoint(point, relTo, relPoint, x, y);
	end

	-- single-column rows share one controlX derived from the widest row
	local rows = {
		{ control = options.sizeBox, label = options.sizeLabel, cw = options.sizeBox:GetWidth(), nudge = MoveFPS_BOX_NUDGE },
		{ control = options.decimals, label = options.decimalsLabel,
			cw = options.decimals:GetWidth() + 6 + (options.decimalsValue:GetStringWidth() or 0), nudge = 0 },
		{ control = options.anchorBtn, label = options.anchorBtn.MoveFPS_label, cw = options.anchorBtn:GetWidth(), nudge = 0 },
		{ control = options.strataBtn, label = options.strataBtn.MoveFPS_label, cw = options.strataBtn:GetWidth(), nudge = 0 },
		{ control = options.colorSwatch, label = options.colorLabel,
			cw = options.colorSwatch:GetWidth() + 6 + options.colorBox:GetWidth(), nudge = 0 },
		{ control = options.showLabel, label = options.showLabelLabel, cw = options.showLabel:GetWidth(), nudge = 0 },
		{ control = options.remember, label = options.rememberLabel, cw = options.remember:GetWidth(), nudge = 0 },
	};
	local widest, wideLabW = 0, 0;
	for _, row in ipairs(rows) do
		local lw = row.label:GetStringWidth() or 0;
		local rw = lw + iconSpan + (row.cw or 0);
		if rw > widest then
			widest, wideLabW = rw, lw;
		end
	end
	local controlX = (options:GetWidth() - widest) / 2 + wideLabW + iconSpan;
	for _, row in ipairs(rows) do
		shift(row.control, controlX + row.nudge);
	end

	-- side-by-side X/Y row: center the full pair horizontally in the window
	local pairGap = 16;
	local xLabW = options.xLabel:GetStringWidth() or 0;
	local yLabW = options.yLabel:GetStringWidth() or 0;
	local xBoxW = options.xBox:GetWidth() or 80;
	local yBoxW = options.yBox:GetWidth() or 80;
	local pairW = xLabW + iconSpan + xBoxW + pairGap + yLabW + MoveFPS_LABEL_GAP + yBoxW;
	local xBoxX = (options:GetWidth() - pairW) / 2 + xLabW + iconSpan;
	local yBoxX = xBoxX + xBoxW + pairGap + yLabW + MoveFPS_LABEL_GAP;
	shift(options.xBox, xBoxX + MoveFPS_BOX_NUDGE);
	shift(options.yBox, yBoxX + MoveFPS_BOX_NUDGE);
end

-- ----------------------------------------------------------------------------
-- load + init
-- ----------------------------------------------------------------------------

-- Resolve the flavor, load and backfill the db, capture Blizzard's methods,
-- anchors and font size. Returns false on an unknown layout -- inert before
-- touching SavedVariables. Idempotent.
local function MoveFPS_LoadState()
	if MoveFPS_stateLoaded then
		return true;
	end
	local classic = false;
	if FramerateFrame then
		-- modern clients: one frame holds both fontstrings and exposes Toggle.
		-- The same Blizzard addon also ships a classic variant without either
		-- child or method, so a FramerateFrame of another shape is an unknown
		-- layout: stay inert instead of calling what it does not have.
		if not (FramerateFrame.Label and FramerateFrame.FramerateText and FramerateFrame.Toggle) then
			return false;
		end
		MoveFPS_frame = FramerateFrame;
		MoveFPS_text = FramerateFrame.FramerateText;
		MoveFPS_label = FramerateFrame.Label;
		MoveFPS_regions[1] = FramerateFrame;
		MoveFPS_toggle = function() FramerateFrame:Toggle(); end;
	elseif FramerateLabel and FramerateText and ToggleFramerate then
		-- classic clients: two fontstrings on WorldFrame. Fontstrings have no
		-- strata, and WorldFrame's own strata must stay untouched (it renders
		-- the world), so a carrier frame -- still a child of the unscaled
		-- WorldFrame, so the coordinate space does not change -- holds the pair
		-- and carries their strata (created below, after the stock anchors are
		-- snapshotted).
		classic = true;
		MoveFPS_label = FramerateLabel;
		MoveFPS_text = FramerateText;
		MoveFPS_regions[1] = FramerateLabel;
		MoveFPS_regions[2] = FramerateText;
		MoveFPS_toggle = function() ToggleFramerate(); end;
	else
		return false;
	end

	-- the game's own strata, captured before any saved setting lands
	local strataSource = MoveFPS_frame or WorldFrame;
	if strataSource and strataSource.GetFrameStrata then
		stockStrata = strataSource:GetFrameStrata();
	end
	if not stockStrata then
		stockStrata = "MEDIUM"; -- client default when the read is unavailable
	end
	for i, name in ipairs(STRATAS) do
		if name == stockStrata then
			stockStrataIndex = i;
			break;
		end
	end

	local freshDB = _G[ADDON_NAME] == nil;
	db = _G[ADDON_NAME];
	if type(db) ~= "table" then
		db = {};
		_G[ADDON_NAME] = db; -- first session: publish it so it gets saved
	end

	for _, region in ipairs(MoveFPS_regions) do
		MoveFPS_orig[region] = {
			clear = region.ClearAllPoints,
			setPoint = region.SetPoint,
			points = MoveFPS_CurrentPoints(region), -- the game's own full anchor set
		};
	end

	-- Classic: give the two stock fontstrings a frame that can carry a strata.
	-- The pair is reparented only AFTER its anchors are snapshotted, so the
	-- stock restore is the game's layout whatever SetParent does with
	-- inherited anchors; still a child of the unscaled WorldFrame, so the
	-- coordinate space does not change.
	if classic and WorldFrame then
		MoveFPS_strataCarrier = CreateFrame("Frame", nil, WorldFrame);
		MoveFPS_label:SetParent(MoveFPS_strataCarrier);
		MoveFPS_text:SetParent(MoveFPS_strataCarrier);
	end

	local sizeSource = MoveFPS_label or MoveFPS_text;
	if sizeSource and sizeSource.GetFont then
		local _, fontSize = sizeSource:GetFont();
		if MoveFPS_ValidSize(fontSize) then
			gameDefaultSize = MoveFPS_Round1(fontSize); -- the size the game UI actually uses
		end
	end

	local upgraded = MoveFPS_BackfillLegacy(db);
	MergeDefaults(db, defaults);
	MoveFPS_Sanitize(db);
	if db.strata == nil then
		db.strata = stockStrataIndex; -- preselect the game's own strata
	end
	if freshDB or upgraded then
		MoveFPS_instructions(); -- first generation, or a v1 table upgrading
	end

	-- rewrite the decimals in whatever format Blizzard feeds the counter
	-- (default 1 passes the format through untouched)
	if MoveFPS_text then
		local origSetFormattedText = MoveFPS_text.SetFormattedText;
		MoveFPS_text.SetFormattedText = function(self, format, ...)
			if db.decimals ~= 1 and type(format) == "string" then
				format = string.gsub(format, "%%%.%df", "%%." .. db.decimals .. "f");
			end
			return origSetFormattedText(self, format, ...);
		end;
	end
	MoveFPS_stateLoaded = true;
	return true;
end

-- Builds the window (once), and once state is loaded applies the saved
-- settings: the first time with the one-time login restore (visibility and
-- hooks), later just re-asserting (idempotent by construction).
local function MoveFPS_EnsureInit()
	if not options then
		pcall(function()
			MoveFPS_EnsureMenuUtil();
			MoveFPS_BuildOptionsWindow();
		end);
	end
	for _, spec in ipairs(MoveFPS_PICKERS) do
		if options and not options[spec.key] then
			pcall(MoveFPS_BuildPicker, spec);
			if not options[spec.key] then
				pcall(MoveFPS_BuildPickerFallback, spec);
			end
		end
	end
	pcall(MoveFPS_BuildInfoIcons);
	pcall(MoveFPS_LayoutControls);
	if not MoveFPS_stateLoaded then
		return;
	end
	if not MoveFPS_initDone then
		MoveFPS_initDone = true;
		if db.placed then
			MoveFPS_ApplyPosition();
		elseif MoveFPS_strataCarrier then
			-- the classic reparent above must not move a counter the player
			-- never placed; this is its ONLY stock restore while unplaced
			MoveFPS_RestoreStockAnchors();
		end
		MoveFPS_StartGuard();
		MoveFPS_ApplySize();
		MoveFPS_ApplyStrata();
		MoveFPS_ApplyColor();
		MoveFPS_ApplyLabel();
		MoveFPS_Relayout();
		if not db.placed then
			MoveFPS_StoreGamePlacement(); -- self-guarded: no-op when unreadable
			MoveFPS_RefreshGamePlacement(); -- re-measure once the text has laid out
		end
		-- restore the visibility BEFORE hooking the toggle so our own restore
		-- does not count as a user toggle. Toggle flips: only when hidden.
		if db.remember and db.toggle and not MoveFPS_CounterShown() then
			MoveFPS_toggle();
			MoveFPS_ApplyLabel(); -- classic ToggleFramerate shows FramerateLabel
		end
		if MoveFPS_frame then
			-- retail: post-hooks on Show/Hide. NEVER hooksecurefunc the
			-- frame's Toggle: it is a Blizzard Lua method whose body calls
			-- the gated SetShown, and tainting it would break the player's
			-- own keybind toggle while protected.
			MoveFPS_frame:HookScript("OnShow", MoveFPS_OnToggled);
			MoveFPS_frame:HookScript("OnHide", MoveFPS_OnToggled);
		else
			-- classic: no gate system; the global hook is inert and safe
			hooksecurefunc("ToggleFramerate", MoveFPS_OnToggled);
		end
	else
		MoveFPS_ApplyPosition(); -- placed-only: an unplaced counter stays stock
		MoveFPS_StartGuard();
		MoveFPS_ApplySize();
		MoveFPS_ApplyStrata();
		MoveFPS_ApplyColor();
		MoveFPS_ApplyLabel();
	end
	MoveFPS_PlaceWindow();
end

local MoveFPS_EventFrame = CreateFrame("Frame", "Move_FPS_CounterEventFrame");
MoveFPS_EventFrame:RegisterEvent("ADDON_LOADED");
MoveFPS_EventFrame:RegisterEvent("PLAYER_LOGOUT");
MoveFPS_EventFrame:SetScript("OnEvent", function(self, event, name)
	if event == "PLAYER_LOGOUT" then
		-- the session is over: no pending re-measure or guard may keep a timer alive
		if MoveFPS_CancelSettle then
			MoveFPS_CancelSettle();
		end
		MoveFPS_StopGuard();
		self:UnregisterEvent("PLAYER_LOGOUT");
	elseif event == "ADDON_LOADED" and name == ADDON_NAME then
		self:UnregisterEvent("ADDON_LOADED");
		-- a pre-SV slash may have published a fresh table that the client's
		-- load then replaced: re-point to the live SavedVariables table when
		-- the identity differs, so settings keep persisting
		local resyncedSV = false;
		if MoveFPS_stateLoaded and type(_G[ADDON_NAME]) == "table" and _G[ADDON_NAME] ~= db then
			db = _G[ADDON_NAME];
			MoveFPS_BackfillLegacy(db);
			MergeDefaults(db, defaults);
			MoveFPS_Sanitize(db);
			if db.strata == nil then
				db.strata = stockStrataIndex;
			end
			if db.remember and db.toggle then
				if not MoveFPS_CounterShown() then
					MoveFPS_SetCounterShownQuietly(true);
					MoveFPS_ApplyLabel();
				end
				if options and options:IsShown() and not counterTouchedWhileOpen then
					counterShownSnapshot = true;
				end
			elseif db.remember and not db.toggle then
				if options and options:IsShown() then
					if not counterTouchedWhileOpen then
						counterShownSnapshot = false;
					end
				elseif MoveFPS_CounterShown() then
					MoveFPS_SetCounterShownQuietly(false);
				end
			end
			if not db.placed then
				MoveFPS_StopGuard();
			end
			resyncedSV = true;
		end
		if MoveFPS_LoadState() then
			MoveFPS_EnsureInit();
			if resyncedSV then
				MoveFPS_Relayout();
				if not db.placed then
					MoveFPS_StoreGamePlacement();
					MoveFPS_RefreshGamePlacement();
				end
			end
		end
	end
end);

-- file scope runs before SavedVariables land: build the window now, apply
-- the settings on ADDON_LOADED
MoveFPS_EnsureInit();

-- slash command functionality: bare /movefps (or anything unrecognized)
-- toggles the config window, /movefps reset restores every default
SLASH_MOVEFPS1 = "/movefps";
SlashCmdList.MOVEFPS = function(msg)
	if not MoveFPS_LoadState() then
		return; -- unknown layout: inert, SavedVariables untouched
	end
	MoveFPS_EnsureInit();
	if string.match(string.lower(msg or ""), "^%s*reset%s*$") then
		-- release edit focus and end any in-flight drag first: its OnUpdate
		-- would otherwise rewrite the restored defaults from the cursor
		MoveFPS_ReleaseFocus();
		MoveFPS_EndDrag();
		MoveFPS_StopGuard();
		MoveFPS_colorSession = MoveFPS_colorSession + 1;
		local wasPlaced = db.placed;
		for k in pairs(db) do db[k] = nil; end -- wipe in place: db aliases stay valid
		MergeDefaults(db, defaults);
		db.size = gameDefaultSize;
		db.strata = stockStrataIndex;
		-- hand the anchors back first (only if we took them), then measure
		-- the game's own spot; an unplaced counter already sits where the
		-- game put it, including any later Blizzard re-anchor
		if wasPlaced then
			MoveFPS_RestoreStockAnchors();
		end
		MoveFPS_ApplySize();
		MoveFPS_ApplyStrata();
		MoveFPS_ApplyColor();
		MoveFPS_ApplyLabel();
		MoveFPS_Relayout(); -- size/label changes only lay out on the next OnUpdate
		MoveFPS_StoreGamePlacement();
		if options and options.moving then
			options.moving = false;
			options:StopMovingOrSizing();
		end
		MoveFPS_PlaceWindow();
	elseif options then
		MoveFPS_SetShown(options, not options:IsShown());
	end
end

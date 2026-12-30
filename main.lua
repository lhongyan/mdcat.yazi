--- @since 26.9.1

local M = {}

local function fail(job, s)
	ya.preview_widget(job, ui.Text.parse(s):area(job.area):wrap(ui.Wrap.YES))
end

function M:peek(job)
	local child, err = Command("mdcat")
		:arg({ "--ansi", "--local", "--columns", tostring(job.area.w), "--", tostring(job.file.path) })
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:spawn()

	if not child then
		return require("code"):peek(job)
	end

	local limit = job.area.h
	local i, outs, errs = 0, {}, {}
	repeat
		local next, event = child:read_line()
		if event == 1 then
			errs[#errs + 1] = next
		elseif event ~= 0 then
			break
		end

		i = i + 1
		if i > job.skip then
			outs[#outs + 1] = next
		end
	until i >= job.skip + limit

	child:start_kill()

	if #errs > 0 and #outs == 0 then
		fail(job, table.concat(errs, ""))
	elseif job.skip > 0 and i < job.skip + limit then
		ya.emit("peek", { math.max(0, i - limit), only_if = job.file.url, upper_bound = true })
	else
		local s = table.concat(outs, ""):gsub("\t", string.rep(" ", rt.preview.tab_size))
		ya.preview_widget(job, ui.Text.parse(s):area(job.area))
	end
end

function M:seek(job)
	require("code"):seek(job)
end

local BG_BAR = "#3c3836"
local BG_CUR = "#3c3836"
local BG_YANK = "#3d4c3a"
local FG_TEXT = "#ebdbb2"
local FG_DIM = "#a89984"
local COL_NORMAL = "#d79921"
local COL_YANK = "#fe8019"

local vm_state = nil
local vm_doc = nil
local overlay_id = nil

local Overlay = { _id = "mdcat_vim_overlay" }
Overlay.__index = Overlay

function Overlay:new(area)
	return setmetatable({ _area = area }, self)
end

function Overlay:reflow()
	return {}
end

local function str_width(s)
	local w = 0
	for _, cp in utf8.codes(s) do
		if (cp >= 0x1100 and cp <= 0x115F)
			or (cp >= 0x2E80 and cp <= 0xA4CF and cp ~= 0x303F)
			or (cp >= 0xAC00 and cp <= 0xD7A3)
			or (cp >= 0xF900 and cp <= 0xFAFF)
			or (cp >= 0xFE30 and cp <= 0xFE6F)
			or (cp >= 0xFF00 and cp <= 0xFF60)
			or (cp >= 0xFFE0 and cp <= 0xFFE6)
			or (cp >= 0x1F300 and cp <= 0x1FAFF)
			or (cp >= 0x20000 and cp <= 0x3FFFD) then
			w = w + 2
		else
			w = w + 1
		end
	end
	return w
end

function Overlay:redraw()
	local st = vm_state
	local doc = vm_doc
	if not st or not doc then
		return {}
	end

	local area = ui.area("preview")
	local view_h = math.max(1, area.h - 1)
	local n = st.n
	local max_top = math.max(1, n - view_h + 1)
	local top = math.max(1, math.min(st.top, max_top))
	local last = math.min(n, top + view_h - 1)

	local view_rect = area({ x = area.x, y = area.y, w = area.w, h = view_h })
	local widgets = {
		ui.Text.parse(table.concat(doc.ansi_lines, "\n", top, last)):area(view_rect):wrap(ui.Wrap.NO),
	}

	if st.cursor >= top and st.cursor <= last then
		local row_rect = area({ x = area.x, y = area.y + (st.cursor - top), w = area.w, h = 1 })
		widgets[#widgets + 1] = ui.Text.parse(doc.ansi_lines[st.cursor] or ""):area(row_rect):wrap(ui.Wrap.NO):bg(BG_CUR)
	end

	local ys = st.yspan
	if ys and doc.plain_lines then
		local l1, c1, l2, c2 = ys[1], ys[2] or 1, ys[3], ys[4] or -1
		for i = math.max(l1, top), math.min(l2, last) do
			local raw_line = doc.plain_lines[i] or ""
			local bs = (i == l1) and math.max(1, c1) or 1
			local be = (i == l2 and c2 ~= -1) and math.min(#raw_line, c2) or #raw_line
			if bs <= be and #raw_line > 0 then
				local prefix = raw_line:sub(1, bs - 1):gsub("\t", "    ")
				local seg = raw_line:sub(bs, be):gsub("\t", "    ")
				local col_w = str_width(prefix)
				local seg_w = str_width(seg)
				if col_w < area.w and seg_w > 0 then
					local w = math.min(seg_w, area.w - col_w)
					local row_rect = area({ x = area.x + col_w, y = area.y + (i - top), w = w, h = 1 })
					widgets[#widgets + 1] = ui.Text(seg):area(row_rect):fg(FG_TEXT):bg(BG_YANK):wrap(ui.Wrap.NO)
				end
			end
		end
	end

	local hl_q = st.hl_query

	if hl_q and hl_q ~= "" and doc.plain_lines then
		local lower = not hl_q:match("%u")
		local needle = lower and hl_q:lower() or hl_q
		local drawn = 0
		for i = top, last do
			if drawn >= 60 then break end
			local raw_line = doc.plain_lines[i] or ""
			local text = lower and raw_line:lower() or raw_line
			local pos = 1
			local per_line = 0
			while per_line < 8 and drawn < 60 do
				local s_pos, e_pos = text:find(needle, pos, true)
				if not s_pos then break end
				local prefix = raw_line:sub(1, s_pos - 1):gsub("\t", "    ")
				local seg = raw_line:sub(s_pos, e_pos)
				local col_w = str_width(prefix)
				local seg_w = str_width(seg)
				if col_w < area.w and seg_w > 0 then
					local w = math.min(seg_w, area.w - col_w)
					local row_rect = area({ x = area.x + col_w, y = area.y + (i - top), w = w, h = 1 })
					widgets[#widgets + 1] = ui.Text(seg):area(row_rect):fg("#282828"):bg("#d79921"):wrap(ui.Wrap.NO)
					drawn = drawn + 1
					per_line = per_line + 1
				end
				pos = e_pos + 1
			end
		end
	end

	local is_y = st.buf:find("y", 1, true) == 1
	local badge = is_y and " YANK " or " MD "
	local badge_bg = is_y and COL_YANK or COL_NORMAL

	local info = st.status_msg
	if not info or info == "" then
		info = st.buf ~= "" and st.buf or "j/k gg/G · /搜 · y复制 · q退"
	end

	local right = string.format(" %d/%d ", st.cursor, n)
	local pad = math.max(0, area.w - str_width(badge) - str_width(info) - 2 - str_width(right))
	local bar_line = ui.Line {
		ui.Span(badge):fg("#282828"):bg(badge_bg),
		ui.Span(" "):bg(BG_BAR),
		ui.Span(info):fg(st.status_msg and FG_TEXT or FG_DIM):bg(BG_BAR),
		ui.Span(string.rep(" ", pad)):bg(BG_BAR),
		ui.Span(right):fg(FG_TEXT):bg(BG_BAR),
	}
	widgets[#widgets + 1] = ui.Text({ bar_line }):area(area({ x = area.x, y = area.y + view_h, w = area.w, h = 1 })):wrap(ui.Wrap.NO)

	return widgets
end

local get_preview_area = ya.sync(function()
	local a = ui.area("preview")
	return { x = a.x, y = a.y, w = a.w, h = a.h }
end)

local get_target = ya.sync(function()
		local h = cx.active.current.hovered
		if not h then return nil end
		return { path = tostring(h.path), w = ui.area("preview").w }
	end)

local attach = ya.sync(function(_, doc, ui_st)
	if overlay_id then
		Modal:children_remove(overlay_id)
	end
	vm_doc = doc
	vm_state = ui_st
	overlay_id = Modal:children_add(Overlay, 100)
	ui.render()
	local a = ui.area("preview")
	return { w = a.w, h = a.h }
end)

local refresh = ya.sync(function(_, ui_st)
	vm_state = ui_st
	ui.render()
	local a = ui.area("preview")
	return a.h
end)

local detach = ya.sync(function()
	if overlay_id then
		Modal:children_remove(overlay_id)
		overlay_id = nil
	end
	vm_state = nil
	vm_doc = nil
	ui.render()
end)

local function split_lines(s)
	s = s:gsub("\r\n", "\n"):gsub("\r", "\n")
	local lines = {}
	for line in (s .. "\n"):gmatch("([^\n]*)\n") do
		lines[#lines + 1] = line
	end
	if #lines > 1 and lines[#lines] == "" then
		table.remove(lines)
	end
	if #lines == 0 then
		lines[1] = ""
	end
	return lines
end

local function strip_ansi(s)
	s = s:gsub("\27%][^\7\27]*[\7]", "")
	s = s:gsub("\27%][^\27]*\27\\", "")
	s = s:gsub("\27%[[0-9;?]*[a-zA-Z]", "")
	s = s:gsub("\27[()][0-9A-Z]", "")
	return s
end

local function is_blank(l)
	return l:match("^%s*$") ~= nil
end

local function head_bytes(l)
	local marker = "┄"
	local mlen = #marker
	local n = 0
	local pos = 1
	while l:sub(pos, pos + mlen - 1) == marker do
		n = n + 1
		pos = pos + mlen
	end
	return n > 0 and n or nil
end

local function is_fence(l)
	if not l:find("─", 1, true) then return false end
	return l:gsub("─", ""):match("^%s*$") ~= nil
end

local function bullet_indent(l)
	local sp = l:match("^(%s*)•%s") or l:match("^(%s*)%d+%.%s")
	return sp and #sp or nil
end

local function range_para(lines, cur, around)
	if is_blank(lines[cur]) then
		return nil, "当前不在段落中"
	end
	local n = #lines
	local lo, hi = cur, cur
	while lo > 1 and not is_blank(lines[lo - 1]) and not is_fence(lines[lo - 1]) and not head_bytes(lines[lo - 1]) do
		lo = lo - 1
	end
	while hi < n and not is_blank(lines[hi + 1]) and not is_fence(lines[hi + 1]) and not head_bytes(lines[hi + 1]) do
		hi = hi + 1
	end
	if around then
		while hi < n and is_blank(lines[hi + 1]) do hi = hi + 1 end
	end
	return lo, hi
end

local function range_code(lines, cur, around)
	local n = #lines
	local fs, fe
	if is_fence(lines[cur]) then
		local up = cur - 1
		while up >= 1 and not is_fence(lines[up]) do up = up - 1 end
		local down = cur + 1
		while down <= n and not is_fence(lines[down]) do down = down + 1 end
		local d_up = up >= 1 and (cur - up) or math.huge
		local d_down = down <= n and (down - cur) or math.huge
		if d_down <= d_up then
			fs, fe = cur, (down <= n and down or nil)
		else
			fs, fe = (up >= 1 and up or nil), cur
		end
	else
		fs = cur
		while fs >= 1 and not is_fence(lines[fs]) do fs = fs - 1 end
		if fs < 1 then return nil, "当前行不在代码块中" end
		fe = fs + 1
		while fe <= n and not is_fence(lines[fe]) do fe = fe + 1 end
		if fe > n then fe = nil end
	end

	if not fs or not fe then
		return nil, "当前行不在代码块中"
	end
	if around then return fs, fe end
	if fs + 1 > fe - 1 then return nil, "代码块为空" end
	return fs + 1, fe - 1
end

local function range_head(lines, cur, around)
	local n = #lines
	local hs = cur
	while hs >= 1 and not head_bytes(lines[hs]) do hs = hs - 1 end
	if hs < 1 then
		return nil, "当前行不在标题小节中"
	end
	local lvl = head_bytes(lines[hs])
	local he = n
	for i = hs + 1, n do
		local h = head_bytes(lines[i])
		if h and h <= lvl then
			he = i - 1
			break
		end
	end
	if around then
		return hs, he
	end
	local lo = hs + 1
	while lo <= he and is_blank(lines[lo]) do lo = lo + 1 end
	if lo > he then
		return nil, "小节内无正文"
	end
	return lo, he
end

local function range_list(lines, cur, around)
	local n = #lines
	local ls = cur
	if not bullet_indent(lines[ls]) then
		while ls >= 1 and not is_blank(lines[ls]) and not bullet_indent(lines[ls]) do ls = ls - 1 end
		if ls < 1 or not bullet_indent(lines[ls]) then
			return nil, "当前行不在列表项中"
		end
	end
	local base = bullet_indent(lines[ls])
	local le = ls
	for j = ls + 1, n do
		if is_blank(lines[j]) then break end
		local bi = bullet_indent(lines[j])
		if bi and bi <= base then break end
		le = j
	end
	if around then
		while le < n and is_blank(lines[le + 1]) do le = le + 1 end
	end
	return ls, le
end

local function trim_pos(str, s, e)
	while s <= e and str:sub(s, s):match("^%s$") do s = s + 1 end
	while e >= s and str:sub(e, e):match("^%s$") do e = e - 1 end
	if s > e then return nil end
	return s, e
end

local function next_term(str, init)
	local bs, be
	for _, t in ipairs({ "。", "！", "？", "!", "?" }) do
		local s, e = str:find(t, init, true)
		if s and (not bs or s < bs) then bs, be = s, e end
	end
	local p = init
	while true do
		local s = str:find(".", p, true)
		if not s then break end
		local nxt = str:sub(s + 1, s + 1)
		if nxt == "" or nxt:match("^%s$") then
			if not bs or s < bs then bs, be = s, s end
			break
		end
		p = s + 1
	end
	return bs, be
end

local function find_sentence_spans(str)
	local spans, cur = {}, 1
	while cur <= #str do
		local ts, te = next_term(str, cur)
		if not ts then
			local cs, ce = trim_pos(str, cur, #str)
			if cs then spans[#spans + 1] = { i_s = cs, i_e = ce, a_s = cs, a_e = te } end
			break
		end
		local cs, ce = trim_pos(str, cur, ts - 1)
		if cs then
			spans[#spans + 1] = { i_s = cs, i_e = ce, a_s = cs, a_e = te }
		end
		cur = te + 1
	end
	return spans
end

local function range_sentence(lines, cur, around)
	if is_blank(lines[cur]) then return nil, "当前不在句子中" end
	local n = #lines
	local first, last = cur, cur
	while first > 1 and last - first < 40 do
		local l = lines[first - 1]
		if is_blank(l) or is_fence(l) or head_bytes(l) then break end
		first = first - 1
	end
	while last < n and last - first < 40 do
		local l = lines[last + 1]
		if is_blank(l) or is_fence(l) or head_bytes(l) then break end
		last = last + 1
	end

	local parts, starts, pos = {}, {}, 0
	for i = first, last do
		starts[#starts + 1] = pos + 1
		parts[#parts + 1] = lines[i]
		pos = pos + #lines[i] + 1
	end
	local str = table.concat(parts, "\n")

	local function map_byte(idx)
		for i = #starts, 1, -1 do
			local st_i = starts[i]
			if idx >= st_i then
				return first + i - 1, math.min(idx - st_i + 1, math.max(#lines[first + i - 1], 1))
			end
		end
		return first, 1
	end

	local fallback
	for _, s in ipairs(find_sentence_spans(str)) do
		local bs = around and s.a_s or s.i_s
		local be = around and s.a_e or s.i_e
		local fl, fc = map_byte(bs)
		local tl, tc = map_byte(be)
		local reg = { fl, fc, tl, tc }
		if fl <= cur and cur <= tl then return reg end
		if not fallback and fl > cur then fallback = reg end
	end
	if fallback then return fallback end
	return nil, "未找到句子"
end

local function nearest_line_match(lines, cur, pick)
	local n = #lines
	for d = 0, n - 1 do
		local order = d == 0 and { cur } or { cur + d, cur - d }
		for _, l in ipairs(order) do
			if l >= 1 and l <= n then
				local res = pick(lines[l], l)
				if res then return res end
			end
		end
	end
	return nil, "未找到匹配对象"
end

local function range_wikilink(lines, cur, around)
	return nearest_line_match(lines, cur, function(line, l)
		local s, e, inner = line:find("%[%[([^%[%]]-)%]%]", 1)
		if not s then return nil end
		if not around then
			local bar = inner:find("|", 1, true) or (#inner + 1)
			local t_s, t_e = trim_pos(inner, 1, bar - 1)
			if not t_s then return nil end
			local base = s + 2
			return { l, base + t_s - 1, l, base + t_e - 1 }
		end
		return { l, s, l, e }
	end)
end

local function strip_with_links(raw)
	local plain, links, pos, active_url, link_start = {}, {}, 1, nil, nil
	local n = #raw
	while pos <= n do
		if raw:sub(pos, pos) == "\27" then
			local s, e, osc_url = raw:find("^\27%]8;;([^\7\27]*)[\7]", pos)
			if not s then
				s, e, osc_url = raw:find("^\27%]8;;([^\7\27]*)\27\\", pos)
			end
			if s then
				if osc_url == "" then
					if active_url and link_start then
						local cur_plain = table.concat(plain)
						links[#links + 1] = { s = link_start, e = #cur_plain, url = active_url }
					end
					active_url, link_start = nil, nil
				else
					active_url = osc_url
				end
				pos = e + 1
			else
				local _, e2 = raw:find("^\27%[[0-9;?]*[a-zA-Z]", pos)
				if not e2 then _, e2 = raw:find("^\27%][^\7\27]*\7", pos) end
				if not e2 then _, e2 = raw:find("^\27%].-\27\\", pos) end
				if not e2 then _, e2 = raw:find("^\27[()][0-9A-Z]", pos) end
				pos = e2 and (e2 + 1) or (pos + 1)
			end
		else
			local ch = raw:sub(pos, pos)
			if active_url and not link_start and not ch:match("%s") then
				link_start = #plain + 1
			end
			plain[#plain + 1] = ch
			pos = pos + 1
		end
	end
	if active_url and link_start then
		links[#links + 1] = { s = link_start, e = #plain, url = active_url }
	end
	return links
end

local function range_link(lines, cur, around, raw_lines)
	return nearest_line_match(lines, cur, function(_, l)
		local links = strip_with_links(raw_lines[l] or "")
		local lk = links[1]
		if not lk or lk.e < lk.s then return nil end
		if around then
			return { l, lk.s, l, lk.e }
		end
		return { l, lk.s, l, lk.e, text = lk.url }
	end)
end

local TRAIL_TRIM = { ",", ";", ".", ":", ")", "]", "}", "，", "。", "；", "）", "】", "”" }

local function trim_trail(s)
	local changed = true
	while changed and #s > 1 do
		changed = false
		for _, t in ipairs(TRAIL_TRIM) do
			if s:sub(-#t) == t then
				s = s:sub(1, -#t - 1)
				changed = true
				break
			end
		end
	end
	return s
end

local function range_path(lines, cur, around)
	return nearest_line_match(lines, cur, function(line, l)
		local best, quoted_spans = nil, {}
		for _, pat in ipairs({ '"(.-)"', "'(.-)'" }) do
			local init = 1
			while true do
				local s, e, inner = line:find(pat, init)
				if not s then break end
				quoted_spans[#quoted_spans + 1] = { s, e }
				if (inner:find("/", 1, true) or inner:find("\\", 1, true)) and not inner:match("^https?://") then
					local cs, ce = around and s or (s + 1), around and e or (e - 1)
					if cs <= ce and (not best or cs < best[2]) then best = { l, cs, l, ce } end
				end
				init = e + 1
			end
		end
		local init = 1
		while true do
			local s, e = line:find("%S+", init)
			if not s then break end
			local raw = line:sub(s, e)
			local clean = trim_trail(raw)
			local cs, ce = s, s + #clean - 1
			local looks_path = clean:find("/", 1, true) or clean:find("\\", 1, true)
			local is_url = clean:match("^%a[%w+.-]*://") ~= nil
			if clean ~= "" and looks_path and not is_url then
				local in_q = false
				for _, r in ipairs(quoted_spans) do
					if cs >= r[1] and ce <= r[2] then in_q = true break end
				end
				if not in_q and (not best or cs < best[2]) then best = { l, cs, l, ce } end
			end
			init = e + 1
		end
		return best
	end)
end

local function spans_on_line(line)
	local results = {}
	local function push(s, e)
		for i, r in ipairs(results) do
			if r[1] == s then
				if e > r[2] then results[i] = { s, e } end
				return
			end
		end
		results[#results + 1] = { s, e }
	end

	local function extend_time(de)
		local e = de
		local _, sep_e = line:find("^[ T]", e + 1)
		if sep_e then
			local hs, he = line:find("^(%d%d:%d%d)", sep_e + 1)
			if hs then
				e = he
				local _, se = line:find("^:(%d%d)", e + 1)
				if se then e = se end
				local _, ms_e = line:find("^%.%d+", e + 1)
				if ms_e then e = ms_e end
				local z_s, z_e = line:find("^Z", e + 1)
				if z_s then
					e = z_e
				else
					local tz_s, tz_e = line:find("^[+-]%d%d:?%d%d", e + 1)
					if tz_s then e = tz_e end
				end
			end
		end
		return e
	end

	local init = 1
	while true do
		local s, e = line:find("%d%d%d%d[%-/]%d%d[%-/]%d%d", init)
		if not s then break end
		push(s, extend_time(e))
		init = s + 1
	end

	init = 1
	while true do
		local s, e = line:find("%d%d:%d%d", init)
		if not s then break end
		local covered = false
		for _, r in ipairs(results) do
			if s > r[1] and e <= r[2] then covered = true break end
		end
		if not covered then
			local ee = e
			local _, se = line:find("^:(%d%d)", ee + 1)
			if se then ee = se end
			local _, ms_e = line:find("^%.%d+", ee + 1)
			if ms_e then ee = ms_e end
			push(s, ee)
		end
		init = s + 1
	end
	return results
end

local function range_date(lines, cur)
	return nearest_line_match(lines, cur, function(line, l)
		local r = spans_on_line(line)[1]
		if r then return { l, r[1], l, r[2] } end
		return nil
	end)
end

local function range_uuid(lines, cur)
	return nearest_line_match(lines, cur, function(line, l)
		local s, e = line:find("%f[%w]%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x%f[^%w]")
		if s then return { l, s, l, e } end
		return nil
	end)
end

local function range_url(lines, cur)
	return nearest_line_match(lines, cur, function(line, l)
		local s, e = line:find("https?://[^%s<>\"'%]]+")
		if s then return { l, s, l, e } end
		return nil
	end)
end

local function range_ip_port(lines, cur)
	return nearest_line_match(lines, cur, function(line, l)
		local s, e = line:find("%f[%d]%d+%.%d+%.%d+%.%d+:?%d*")
		if s then return { l, s, l, e } end
		return nil
	end)
end

local function range_ipv4(lines, cur)
	return nearest_line_match(lines, cur, function(line, l)
		local s, e = line:find("%f[%d]%d+%.%d+%.%d+%.%d+%f[%D]")
		if s then return { l, s, l, e } end
		return nil
	end)
end

local function para_boundary(lines, cur, forward)
	local n = #lines
	if forward then
		local i = cur + 1
		while i < n and is_blank(lines[i]) do i = i + 1 end
		while i < n and not is_blank(lines[i]) do i = i + 1 end
		return math.min(n, i)
	else
		local i = math.max(1, cur - 1)
		while i > 1 and is_blank(lines[i]) do i = i - 1 end
		while i > 1 and not is_blank(lines[i - 1]) do i = i - 1 end
		return math.max(1, i - 1)
	end
end

local function heading_jump(lines, cur, forward)
	local n = #lines
	if forward then
		for i = cur + 1, n do
			if head_bytes(lines[i]) then return i end
		end
	else
		for i = cur - 1, 1, -1 do
			if head_bytes(lines[i]) then return i end
		end
	end
	return nil
end

local function match_line(line, needle)
	return line:find(needle, 1, true) ~= nil
end

local function make_matcher(query)
	if query:match("%u") then
		return function(line) return line:find(query, 1, true) ~= nil end
	end
	local q = query:lower()
	return function(line) return line:lower():find(q, 1, true) ~= nil end
end

local function search_matches(lines, matcher, start_pos, dir)
	local n = #lines
	local idx = start_pos
	for _ = 1, n do
		if idx >= 1 and idx <= n and matcher(lines[idx]) then
			return idx
		end
		idx = idx + dir
		if idx > n then idx = 1 elseif idx < 1 then idx = n end
	end
	return nil
end

local function match_stats(lines, matcher, target)
	local total, ordinal = 0, 0
	for i, l in ipairs(lines) do
		if matcher(l) then
			total = total + 1
			if i <= target then ordinal = ordinal + 1 end
		end
	end
	return ordinal, total
end

local function build_cands()
	local keys = { "<Esc>", "<Enter>", "<Backspace>", "<Down>", "<Up>", "<Left>", "<Right>", "<PageDown>", "<PageUp>", "<Home>", "<End>", "<C-d>", "<C-u>", "<C-f>", "<C-b>" }
	for i = 97, 122 do keys[#keys + 1] = string.char(i) end
	for i = 65, 90 do keys[#keys + 1] = string.char(i) end
	for i = 48, 57 do keys[#keys + 1] = string.char(i) end
	for _, p in ipairs({ "{", "}", "[", "]", "(", ")", "^", "$", "/", "?", ",", "." }) do keys[#keys + 1] = p end

	local cands, list = {}, {}
	for i, k in ipairs(keys) do
		cands[i] = { on = k }
		list[i] = k
	end
	return cands, list
end

local function run_vim()
	local target = get_target()
	if not target then
		return ya.notify({ title = "mdcat", content = "没有选中的文件", level = "warn", timeout = 3 })
	end

	local child = Command("mdcat")
		:arg({ "--ansi", "--local", "-P", "--columns", tostring(math.max(20, target.w)), "--", target.path })
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:spawn()

	if not child then
		return ya.notify({ title = "mdcat", content = "未找到 mdcat 命令", level = "error", timeout = 5 })
	end

	local res = child:wait_with_output()
	if not res or not res.status or not res.status.success then
		return ya.notify({ title = "mdcat", content = "mdcat 渲染失败", level = "error", timeout = 5 })
	end

	local raw_lines = split_lines(res.stdout or "")
	if #raw_lines > 50000 then
		local trimmed = {}
		for i = 1, 50000 do trimmed[i] = raw_lines[i] end
		raw_lines = trimmed
	end

	local plain_lines = {}
	for i, l in ipairs(raw_lines) do
		plain_lines[i] = strip_ansi(l):gsub("%s+$", "")
	end

	local st = {
		cursor = 1,
		top = 1,
		buf = "",
		status_msg = "",
		hl_query = "",
	}
	local n = #plain_lines
	local ui_st = { cursor = 1, top = 1, buf = "", status_msg = "", n = n, hl_query = "" }

	local dims = attach({ ansi_lines = raw_lines, plain_lines = plain_lines }, ui_st)
	local view_h = math.max(1, (dims and dims.h or 30) - 1)
	local cands, key_list = build_cands()

	local function clamp_cursor()
		st.cursor = math.max(1, math.min(n, st.cursor))
	end

	local function sync_view()
		local max_top = math.max(1, n - view_h + 1)
		if st.cursor < st.top then st.top = st.cursor end
		if st.cursor > st.top + view_h - 1 then st.top = st.cursor - view_h + 1 end
		st.top = math.max(1, math.min(st.top, max_top))
		ui_st.cursor = st.cursor
		ui_st.top = st.top
		ui_st.buf = st.buf
		ui_st.status_msg = st.status_msg
		ui_st.hl_query = st.hl_query or ""
		ui_st.yspan = st.yspan
		local h = refresh(ui_st)
		if h then view_h = math.max(1, h - 1) end
	end

	local function do_yank(lo, hi)
		if lo > hi then lo, hi = hi, lo end
		lo, hi = math.max(1, lo), math.min(n, hi)
		if lo > hi then
			st.status_msg = "没有可复制的行"
			return
		end
		local slice = {}
		for i = lo, hi do slice[#slice + 1] = plain_lines[i] end
		ya.clipboard(table.concat(slice, "\n"))
		st.yspan = { lo, 1, hi, -1 }
		st.status_msg = string.format("已复制 %d 行", hi - lo + 1)
	end

	local function do_yank_span(sp)
		local l1, c1, l2, c2 = sp[1], sp[2], sp[3], sp[4]
		if not (l1 and c1 and l2 and c2) then
			st.status_msg = "无匹配范围"
			return
		end
		local text = sp.text
		if not text then
			if l1 == l2 then
				text = plain_lines[l1]:sub(c1, c2 ~= -1 and c2 or nil)
			else
				local parts = { plain_lines[l1]:sub(c1) }
				for i = l1 + 1, l2 - 1 do parts[#parts + 1] = plain_lines[i] end
				parts[#parts + 1] = plain_lines[l2]:sub(1, c2 ~= -1 and c2 or nil)
				text = table.concat(parts, "\n")
			end
		end
		ya.clipboard(text)
		st.yspan = { l1, c1, l2, c2 }
		st.status_msg = string.format("已复制 %d 字符", utf8.len(text) or #text)
	end

	local function apply_range(lo, hi)
		if type(lo) == "table" then
			do_yank_span(lo)
		elseif type(lo) == "number" then
			do_yank(lo, hi)
		else
			st.status_msg = (type(hi) == "string" and hi) or "无匹配范围"
		end
	end

	local last_query = nil
	local last_dir = 1

	local function jump_match(dir, update_dir)
		if not last_query then
			st.status_msg = "未搜索（先按 / 或 ?）"
			return
		end
		local matcher = make_matcher(last_query)
		local found = search_matches(plain_lines, matcher, st.cursor + dir, dir)
		if not found then
			st.status_msg = "未找到: " .. last_query
			return
		end
		if update_dir then last_dir = dir end
		st.cursor = found
		st.top = math.max(1, found - math.floor(view_h / 2))
		st.hl_query = last_query
		st.status_msg = ""
		local ord, cnt = match_stats(plain_lines, matcher, found)
		st.status_msg = string.format("%s%s [%d/%d]", last_dir > 0 and "/" or "?", last_query, ord, cnt)
	end

	local function prompt_search(dir)
		local a = get_preview_area()
		local y = math.max(a.y, a.y + a.h - 5)
		local orig_cursor, orig_top = st.cursor, st.top
		local prev_query, prev_hl = last_query, st.hl_query

		local stream = ya.input({
			title = dir > 0 and "/" or "?",
			pos = { "top-left", x = a.x, y = y, w = math.max(20, a.w) },
			value = "",
			realtime = true,
			debounce = 0.04,
		})

		if not stream then
			return
		end

		while true do
			local val, event = stream:recv()
			if not event or event == 0 then
				break
			elseif event == 1 then
				if val and val ~= "" then
					last_query = val
					last_dir = dir
					st.hl_query = val
					local matcher = make_matcher(val)
					local found = search_matches(plain_lines, matcher, orig_cursor + dir, dir)
					if found then
						st.cursor = found
						st.top = math.max(1, found - math.floor(view_h / 2))
						local ord, cnt = match_stats(plain_lines, matcher, found)
						st.status_msg = string.format("%s%s [%d/%d]", dir > 0 and "/" or "?", val, ord, cnt)
					else
						st.status_msg = "未找到: " .. val
					end
				else
					st.cursor, st.top = orig_cursor, orig_top
					st.hl_query = prev_hl
				end
				break
			elseif event == 2 then
				st.cursor, st.top = orig_cursor, orig_top
				last_query, st.hl_query = prev_query, prev_hl
				st.status_msg = ""
				break
			else
				-- event == 3: live typing
				if val and val ~= "" then
					local m = make_matcher(val)
					local found = search_matches(plain_lines, m, orig_cursor + dir, dir)
					if found then
						st.cursor = found
						st.top = math.max(1, found - math.floor(view_h / 2))
					end
					st.hl_query = val
					st.status_msg = found and string.format("/%s", val) or ("未找到: " .. val)
				else
					st.cursor, st.top = orig_cursor, orig_top
					st.hl_query = prev_hl or ""
					st.status_msg = ""
				end
				clamp_cursor()
				sync_view()
			end
		end
	end

	local function handle_normal(k)
		local digits = st.buf:match("^(%d+)$") or ""
		st.buf = ""
		st.status_msg = ""
		local count = tonumber(digits)

		if k == "<Esc>" then
			return digits == ""
		elseif k == "q" then
			return true
		elseif k == "y" then
			st.buf = "y" .. digits
			return false
		elseif k == "g" then
			st.buf = digits .. "g"
			return false
		elseif k == "j" or k == "<Down>" then
			st.cursor = st.cursor + (count or 1)
		elseif k == "k" or k == "<Up>" then
			st.cursor = st.cursor - (count or 1)
		elseif k == "<C-d>" then
			st.cursor = st.cursor + math.max(1, math.floor(view_h / 2))
		elseif k == "<C-u>" then
			st.cursor = st.cursor - math.max(1, math.floor(view_h / 2))
		elseif k == "<C-f>" or k == "<PageDown>" then
			st.cursor = st.cursor + math.max(1, view_h - 2)
		elseif k == "<C-b>" or k == "<PageUp>" then
			st.cursor = st.cursor - math.max(1, view_h - 2)
		elseif k == "}" then
			st.cursor = para_boundary(plain_lines, st.cursor, true)
		elseif k == "{" then
			st.cursor = para_boundary(plain_lines, st.cursor, false)
		elseif k == "]" then
			st.cursor = heading_jump(plain_lines, st.cursor, true) or st.cursor
		elseif k == "[" then
			st.cursor = heading_jump(plain_lines, st.cursor, false) or st.cursor
		elseif k == "/" then
			st.buf = ""
			prompt_search(1)
		elseif k == "?" then
			st.buf = ""
			prompt_search(-1)
		elseif k == "n" then
			jump_match(last_dir, false)
		elseif k == "N" then
			jump_match(-last_dir, false)
		elseif k == "G" then
			st.cursor = count or n
		end
		clamp_cursor()
		return false
	end

	local function handle_yank(k)
		local yd, suf = st.buf:match("^y(%d*)(.*)$")
		local cnt = tonumber(yd) or 1

		if k == "<Esc>" then
			st.buf = ""
			st.status_msg = "已取消复制"
			return false
		end

		if suf == "" then
			if k == "i" or k == "a" or k == "g" then
				st.buf = "y" .. yd .. k
				return false
			end
			st.buf = ""
			if k == "y" then
				apply_range(st.cursor, st.cursor + cnt - 1)
			elseif k == "j" then
				apply_range(st.cursor, st.cursor + cnt)
			elseif k == "k" then
				apply_range(st.cursor - cnt, st.cursor)
			elseif k == "G" then
				apply_range(st.cursor, (yd ~= "" and cnt) or n)
			elseif k == "}" then
				apply_range(st.cursor, para_boundary(plain_lines, st.cursor, true))
			elseif k == "{" then
				apply_range(para_boundary(plain_lines, st.cursor, false), st.cursor)
			else
				st.status_msg = "未知 y 动作（已取消）"
			end
		elseif suf == "g" then
			st.buf = ""
			if k == "g" then apply_range(yd ~= "" and cnt or 1, st.cursor) end
		else
			st.buf = ""
			local objs = {
				p = range_para,
				c = range_code,
				s = range_head,
				l = range_list,
				S = range_sentence,
				m = range_wikilink,
				L = range_link,
				P = range_path,
				D = range_date,
				x = range_uuid,
				u = range_url,
				I = range_ip_port,
				N = range_ipv4,
			}
			local fn = objs[k]
			if fn then
				apply_range(fn(plain_lines, st.cursor, suf == "a", raw_lines))
			else
				st.status_msg = "未知文本对象（已取消）"
			end
		end
		return false
	end

	local function step(k)
		if k == nil then return false end
		st.yspan = nil

		if st.buf:find("y", 1, true) == 1 then
			return handle_yank(k)
		end

		if st.buf:match("^%d*g$") then
			local digits = st.buf:match("^(%d*)")
			st.buf = ""
			if k == "g" then
				st.cursor = tonumber(digits) or 1
				clamp_cursor()
				st.top = st.cursor
				st.status_msg = ""
			elseif k ~= "<Esc>" then
				return handle_normal(k)
			end
			return false
		end

		if k:match("^%d$") then
			if st.buf == "" and k == "0" then return false end
			if #st.buf < 6 then st.buf = st.buf .. k end
			st.status_msg = ""
			return false
		end

		return handle_normal(k)
	end

	local ok, run_err = pcall(function()
		while true do
			local idx = ya.which({ cands = cands, silent = true })
			local k = idx and key_list[idx] or nil
			local quit = step(k)
			clamp_cursor()
			sync_view()
			if quit then break end
		end
	end)
	detach()
	if not ok then
		ya.notify({ title = "mdcat vim 模式错误", content = tostring(run_err), level = "error", timeout = 8 })
	end
end

function M:entry(job)
	run_vim()
end

return M

local api, fn = vim.api, vim.fn
local apps = require("launcher.apps")
local heatmap = require("launcher.heatmap")

local M = {}
local ns = api.nvim_create_namespace("launcher")
local ns_sel = api.nvim_create_namespace("launcher_sel")
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))

local S = {
  target = nil, ---@type integer?  index into config.notes while writing a note, nil while searching
  view = nil, ---@type "home"|"results"|"notes"|nil  what the main window shows
  items = {}, ---@type LauncherItem[]
  matches = {}, ---@type LauncherItem[]
  sel = 1,
  todo = false, -- the next note starts with config.todo; setup sets it from config.todo_default
  tags = {}, ---@type table<string, true>  tags the next note gets
  tag_list = {}, ---@type string[]  every tag offered as a chip
  chips = {}, ---@type { row: integer, col: integer, width: integer, tap: fun() }[]  as last drawn
  heatmap_days = {}, ---@type HeatmapDay[]
  heatmap_fetched = 0,
  prompt_buf = nil,
  list_buf = nil,
  heatmap_buf = nil,
  prompt_win = nil,
  main_win = nil,
  heatmap_win = nil,
}

local function message(lines)
  vim.bo[S.list_buf].modifiable = true
  api.nvim_buf_clear_namespace(S.list_buf, -1, 0, -1)
  local padded = {}
  for _ = #lines + 1, api.nvim_win_get_height(S.main_win) do
    padded[#padded + 1] = ""
  end
  api.nvim_buf_set_lines(S.list_buf, 0, -1, false, vim.list_extend(padded, lines))
  vim.bo[S.list_buf].modifiable = false
  if api.nvim_win_get_buf(S.main_win) ~= S.list_buf then
    api.nvim_win_set_buf(S.main_win, S.list_buf)
  end
  -- Row arithmetic for taps assumes one screen row per line.
  vim.wo[S.main_win][0].wrap = false
end

local config = {
  cache = fn.stdpath("cache") .. "/launcher-apps.tsv",
  refresh_cmd = { root .. "/bin/launcher-apps" },
  launch_cmd = nil, ---@type string[]?  defaults to termux-am, then am
  github = nil, ---@type string?  GitHub username for the home screen heatmap
  heatmap_weeks = nil, ---@type integer?  cap on recent weeks shown (nil fills the window width)
  heatmap_cache = fn.stdpath("cache") .. "/launcher-heatmap.tsv",
  heatmap_cmd = nil, ---@type string[]?  overrides the curl command that fetches contributions
  heatmap_ttl = 900,
  -- Each entry gets its own button, in this order after the home button.
  notes = { { file = "~/org/note.org", icon = "✎" } }, ---@type { file: string, icon: string }[]
  -- New notes start with this keyword. A chip above the prompt turns it off. false drops the chip.
  todo = "TODO", ---@type string|false
  -- Whether the todo chip starts on for each new note.
  todo_default = true,
  -- Tags offered as chips above the prompt while writing a note: a list, or a function returning one.
  tags = function()
    local ok, list = pcall(function()
      return require("orgmode").files:get_tags()
    end)
    return ok and list or {}
  end,
  ---@param meta { todo: string?, tags: string[] }
  note = function(text, meta)
    local tags = #meta.tags > 0 and " :" .. table.concat(meta.tags, ":") .. ":" or ""
    local todo = meta.todo and meta.todo .. " " or ""
    return { "* " .. todo .. text .. tags, "  [" .. os.date("%Y-%m-%d %a %H:%M") .. "]" }
  end,
  spacing = 1,
  -- Height of the home and note buttons in rows. The buttons share the screen width evenly.
  button_rows = 3,
  icons = { search = ">", home = "⌂" },
  -- Highlight groups whose foreground tints each part. An off part shows the colour in its
  -- text, an active one fills with it. A notes entry can set its own `color`.
  colors = {
    home = "DiagnosticHint",
    todo = "DiagnosticError",
    -- Notes buttons and tag chips each take these in order, so neighbours differ.
    cycle = { "DiagnosticWarn", "DiagnosticOk", "DiagnosticInfo", "DiagnosticHint", "DiagnosticError" },
  },
  -- Runs with the main window current and must leave the home buffer in it.
  home = function()
    local ok, org = pcall(require, "orgmode")
    if not (ok and pcall(function()
      org.agenda:agenda():wait(3000)
    end)) then
      message({ "  org agenda unavailable (nvim-orgmode did not load)" })
    end
  end,
}

local tinted = {}

-- A statusline blends a linked or partial group with StatusLine, so a button would change
-- colour between its statusline row and its window rows. Resolve to explicit colours.
local function tint(source, on)
  local name = "Launcher" .. source:gsub("%W", "") .. (on and "On" or "")
  if not tinted[name] then
    local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
    local color = api.nvim_get_hl(0, { name = source, link = false }).fg or normal.fg or 0xe0e2ea
    api.nvim_set_hl(0, name, on and { fg = normal.bg or 0x14161b, bg = color } or { fg = color })
    tinted[name] = true
  end
  return name
end

local function cycle_color(i)
  return config.colors.cycle[(i - 1) % #config.colors.cycle + 1]
end

local function step()
  return 1 + config.spacing
end

local function query()
  return api.nvim_buf_get_lines(S.prompt_buf, 0, 1, false)[1] or ""
end

-- Results grow upward from the prompt, so the best match is the bottom row.
local function row_of(i)
  return api.nvim_win_get_height(S.main_win) - 1 - (i - 1) * step()
end

local function paint_selection()
  api.nvim_buf_clear_namespace(S.list_buf, ns_sel, 0, -1)
  if S.matches[S.sel] then
    api.nvim_buf_set_extmark(S.list_buf, ns_sel, row_of(S.sel), 0, { line_hl_group = "LauncherSel" })
  end
end

local views = {}

function views.home()
  if S.view ~= "home" then
    api.nvim_win_call(S.main_win, config.home)
  end
end

function views.notes()
  if S.view ~= "notes" then
    api.nvim_win_call(S.main_win, function()
      vim.cmd.edit(fn.fnameescape(fn.expand(config.notes[S.target].file)))
      vim.cmd("normal! G")
    end)
  end
end

function views.results(q)
  local rows = math.max(1, math.floor(api.nvim_win_get_height(S.main_win) / step()))
  local found, positions = unpack(fn.matchfuzzypos(S.items, q, { key = "text", limit = rows }))
  local seen = {}
  for _, item in ipairs(found) do
    seen[item.component] = true
  end
  for _, item in ipairs(#found < rows and fn.matchfuzzy(S.items, q, { key = "pkg" }) or {}) do
    if #found < rows and not seen[item.component] then
      found[#found + 1] = item
    end
  end
  S.matches, S.sel = found, 1
  if #found == 0 then
    return message({ #S.items == 0 and "  no app list yet, run :LauncherRefresh" or "  no match" })
  end
  local lines = {}
  for i = #found, 1, -1 do
    lines[#lines + 1] = "  " .. found[i].text
    for _ = 1, i > 1 and config.spacing or 0 do
      lines[#lines + 1] = ""
    end
  end
  message(lines)
  for i, item in ipairs(found) do
    if item.text ~= item.pkg then
      api.nvim_buf_set_extmark(S.list_buf, ns, row_of(i), 0, {
        virt_text = { { "  " .. item.pkg, "Comment" } },
      })
    end
    for _, char in ipairs(positions[i] or {}) do
      api.nvim_buf_set_extmark(S.list_buf, ns, row_of(i), 2 + fn.byteidx(item.text, char), {
        end_col = 2 + fn.byteidx(item.text, char + 1),
        hl_group = "LauncherMatch",
      })
    end
  end
  paint_selection()
end

local function show(view, arg)
  views[view](arg)
  S.view = view
end

local function set_query(text)
  api.nvim_buf_set_lines(S.prompt_buf, 0, -1, false, { text })
end

local function reset_note()
  S.todo, S.tags = config.todo_default, {}
end

local function save_note(text)
  local tags = vim.tbl_filter(function(tag)
    return S.tags[tag]
  end, S.tag_list)
  local lines = config.note(text, { todo = config.todo and S.todo and config.todo or nil, tags = tags })
  reset_note()
  local path = fn.expand(config.notes[S.target].file)
  fn.mkdir(vim.fs.dirname(path), "p")
  local buf = fn.bufadd(path)
  fn.bufload(buf)
  local empty = api.nvim_buf_line_count(buf) == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  api.nvim_buf_set_lines(buf, empty and 0 or -1, -1, false, lines)
  -- teamtype clears 'modified' on a synced buffer and writes the file itself, so only an
  -- unsynced buffer is written. Its write guard can land on another buffer, so a plain
  -- :write here would race the daemon.
  api.nvim_buf_call(buf, function()
    vim.cmd("silent update")
  end)
  if api.nvim_win_get_buf(S.main_win) == buf then
    api.nvim_win_set_cursor(S.main_win, { api.nvim_buf_line_count(buf), 0 })
  end
end

local function plain(win)
  for name, value in pairs({ winfixheight = true, number = false, relativenumber = false, signcolumn = "no", wrap = false }) do
    vim.wo[win][name] = value
  end
end

local function hide_chips()
  if S.chip_win and api.nvim_win_is_valid(S.chip_win) then
    api.nvim_win_close(S.chip_win, true)
  end
  S.chip_win, S.chips = nil, {}
end

local function hide_heatmap()
  if S.heatmap_win and api.nvim_win_is_valid(S.heatmap_win) then
    api.nvim_win_close(S.heatmap_win, true)
  end
  S.heatmap_win = nil
end

local function paint_heatmap()
  if not config.github or #S.heatmap_days == 0 then
    return hide_heatmap()
  end
  if not (S.heatmap_win and api.nvim_win_is_valid(S.heatmap_win)) then
    S.heatmap_win = api.nvim_open_win(S.heatmap_buf, false, { split = "below", win = S.main_win, height = heatmap.HEIGHT })
    plain(S.heatmap_win)
    vim.wo[S.heatmap_win].winhighlight = "Normal:LauncherHeatmapBg,NormalNC:LauncherHeatmapBg,EndOfBuffer:LauncherHeatmapBg"
  end
  heatmap.render(S.heatmap_buf, ns, S.heatmap_days, api.nvim_win_get_width(S.heatmap_win), config.heatmap_weeks)
end

local function refresh_heatmap(notify)
  if not config.github then
    return
  end
  S.heatmap_fetched = os.time()
  heatmap.refresh(config.github, config.heatmap_cache, config.heatmap_cmd, function(days, err)
    if not days then
      if notify then
        vim.notify("launcher: heatmap refresh failed: " .. err, vim.log.levels.WARN)
      end
      return
    end
    S.heatmap_days = days
    if S.view == "home" and S.main_win and api.nvim_win_is_valid(S.main_win) then
      paint_heatmap()
    end
  end)
end

-- The todo chip, then one chip per tag, wrapped into rows of the main window's width.
-- Drawing and tapping both read S.chips so they agree.
local function paint_chips()
  local list = {}
  if config.todo then
    list[1] = { label = config.todo, color = config.colors.todo, on = S.todo, tap = function() S.todo = not S.todo end }
  end
  for i, tag in ipairs(S.tag_list) do
    list[#list + 1] = { label = tag, color = cycle_color(i), on = S.tags[tag], tap = function() S.tags[tag] = not S.tags[tag] or nil end }
  end
  if #list == 0 then
    return hide_chips()
  end
  local width, lines, marks = api.nvim_win_get_width(S.main_win), { "" }, {}
  S.chips = {}
  for _, chip in ipairs(list) do
    local text = " " .. chip.label .. " "
    local w = fn.strdisplaywidth(text)
    local col = fn.strdisplaywidth(lines[#lines])
    if col > 0 and col + w > width then
      lines[#lines + 1], col = "", 0
    end
    local line = lines[#lines]
    marks[#marks + 1] = { #lines - 1, #line, #line + #text, tint(chip.color, chip.on) }
    S.chips[#S.chips + 1] = { row = #lines, col = col, width = w, tap = chip.tap }
    lines[#lines] = line .. text .. " "
  end
  if S.chip_win and api.nvim_win_is_valid(S.chip_win) then
    api.nvim_win_set_height(S.chip_win, #lines)
  else
    S.chip_win = api.nvim_open_win(S.chip_buf, false, { split = "below", win = S.main_win, height = #lines })
    plain(S.chip_win)
  end
  api.nvim_buf_set_lines(S.chip_buf, 0, -1, false, lines)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(S.chip_buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
end

---@type table<string, { render: fun(q: string), submit: fun(q: string) }>
local modes = {
  search = {
    render = function(q)
      hide_chips()
      if q == "" then
        show("home")
        paint_heatmap()
      else
        hide_heatmap()
        show("results", q)
      end
    end,
    submit = function()
      local item = S.view == "results" and S.matches[S.sel]
      if item then
        apps.launch(item, config.launch_cmd)
        set_query("")
      end
    end,
  },
  note = {
    render = function()
      hide_heatmap()
      show("notes")
      paint_chips()
    end,
    submit = function(q)
      if q:match("%S") then
        save_note(vim.trim(q))
        set_query("")
      end
    end,
  },
}

local function mode()
  return modes[S.target and "note" or "search"]
end

local function render()
  mode().render(query())
end

local function focus_prompt()
  api.nvim_set_current_win(S.prompt_win)
  vim.cmd("startinsert!")
end

local paint_bar

local function chrome()
  local icon = S.target and config.notes[S.target].icon or config.icons.search
  vim.wo[S.prompt_win].statuscolumn = "%#LauncherIcon# " .. icon .. " "
  paint_bar()
  vim.cmd.redrawstatus()
end

function M.submit()
  mode().submit(query())
  render()
end

function M.move(delta)
  S.sel = math.max(1, math.min(#S.matches, S.sel + delta))
  paint_selection()
end

-- The typed text stays, so a half-typed search can become a note.
local function enter(target)
  S.target, S.view = target, nil
  if target then
    S.tag_list = type(config.tags) == "function" and config.tags() or config.tags
  end
  chrome()
  render()
  focus_prompt()
end

--- Write to note `target`, or go back to search when it is already the active one.
function M.toggle(target)
  enter(S.target ~= target and target or nil)
end

--- Step through search and every note in turn.
function M.cycle()
  local target = (S.target or 0) + 1
  enter(config.notes[target] and target or nil)
end

function M.tap()
  local pos = fn.getmousepos()
  local i = math.floor((api.nvim_win_get_height(S.main_win) - pos.winrow) / step()) + 1
  if pos.winid == S.main_win and S.view == "results" and S.matches[i] then
    S.sel = i
    M.submit()
    focus_prompt()
  end
end

function M.chip_tap()
  local pos = fn.getmousepos()
  for _, chip in ipairs(S.chips) do
    if pos.winid == S.chip_win and pos.winrow == chip.row and pos.wincol > chip.col and pos.wincol <= chip.col + chip.width then
      chip.tap()
      paint_chips()
      break
    end
  end
  focus_prompt()
end

function M.refresh()
  apps.refresh(config.refresh_cmd, config.cache, function(items, err)
    if not items then
      return vim.notify("launcher: app list refresh failed: " .. err, vim.log.levels.WARN)
    end
    S.items = items
    vim.notify(("launcher: %d apps"):format(#items))
  end)
  refresh_heatmap(true)
end

local function map(buf, modes_, lhs, rhs)
  vim.keymap.set(modes_, lhs, rhs, { buffer = buf, nowait = true })
end

local function scratch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  return buf
end

local function ensure_buffers()
  if S.prompt_buf and api.nvim_buf_is_valid(S.prompt_buf) and api.nvim_buf_is_valid(S.list_buf) then
    return
  end
  S.prompt_buf, S.list_buf, S.bar_buf, S.chip_buf, S.heatmap_buf =
    scratch(), scratch(), scratch(), scratch(), scratch()
  -- Two quick taps on a button arrive as a double click, which starts a selection.
  for buf, handler in pairs({ [S.bar_buf] = M.bar_tap, [S.chip_buf] = M.chip_tap, [S.heatmap_buf] = focus_prompt }) do
    for _, lhs in ipairs({ "<LeftRelease>", "<2-LeftRelease>", "<3-LeftRelease>", "<4-LeftRelease>" }) do
      map(buf, { "i", "n", "x" }, lhs, function()
        if fn.mode() ~= "n" then
          vim.cmd("normal! \27")
        end
        handler()
      end)
    end
  end
  vim.bo[S.list_buf].modifiable = false
  vim.bo[S.heatmap_buf].modifiable = false

  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, { buffer = S.prompt_buf, callback = render })
  map(S.prompt_buf, { "i", "n" }, "<CR>", M.submit)
  map(S.prompt_buf, { "i", "n" }, "<Tab>", M.cycle)
  map(S.prompt_buf, { "i", "n" }, "<Esc>", M.open)
  for lhs, delta in pairs({ ["<Up>"] = 1, ["<C-p>"] = 1, ["<Down>"] = -1, ["<C-n>"] = -1 }) do
    map(S.prompt_buf, { "i", "n" }, lhs, function()
      M.move(delta)
    end)
  end
  map(S.list_buf, { "i", "n" }, "<LeftRelease>", M.tap)
end

local function ensure_layout()
  ensure_buffers()
  local bar_rows = config.button_rows - 1
  local valid = S.prompt_win and api.nvim_win_is_valid(S.prompt_win) and api.nvim_win_is_valid(S.main_win)
  if valid and (bar_rows == 0 or api.nvim_win_is_valid(S.bar_win)) then
    return
  end
  vim.cmd("silent! only")
  S.main_win = api.nvim_get_current_win()
  -- The prompt's statusline is the top row of the buttons. Extra rows are a window below it.
  S.bar_win = bar_rows > 0
      and api.nvim_open_win(S.bar_buf, false, { split = "below", win = S.main_win, height = bar_rows })
    or nil
  S.prompt_win = api.nvim_open_win(S.prompt_buf, true, { split = "below", win = S.main_win, height = 1 })
  for _, win in ipairs({ S.prompt_win, S.bar_win }) do
    plain(win)
  end
  vim.wo[S.prompt_win].statusline = "%!v:lua.require'launcher'.buttons()"
end

---@type { icon: string, tap: fun(), active: fun(): boolean }[]
local buttons = {}

local function build_buttons()
  buttons = { {
    icon = config.icons.home,
    color = config.colors.home,
    tap = function() M.open() end,
    active = function() return false end,
  } }
  for target, note in ipairs(config.notes) do
    buttons[#buttons + 1] = {
      icon = note.icon,
      color = note.color or cycle_color(target),
      tap = function() M.toggle(target) end,
      active = function() return S.target == target end,
    }
  end
end

local function button_hl(id)
  return tint(buttons[id].color, buttons[id].active())
end

-- Last screen column of button `id`. Drawing and tapping both use it so they agree.
local function button_edge(width, id)
  return math.floor(width * id / #buttons)
end

-- One row of the buttons as padded text. The statusline row and the bar window
-- rows both use it so the seams between the buttons line up.
local function button_cells(width, with_icon)
  local cells = {}
  for id, button in ipairs(buttons) do
    local icon = with_icon and button.icon or ""
    local pad = button_edge(width, id) - button_edge(width, id - 1) - fn.strdisplaywidth(icon)
    cells[id] = (" "):rep(math.floor(pad / 2)) .. icon .. (" "):rep(pad - math.floor(pad / 2))
  end
  return cells
end

function M.buttons()
  local cells = button_cells(api.nvim_win_get_width(S.prompt_win), config.button_rows == 1)
  for id, cell in ipairs(cells) do
    cells[id] = ("%%#%s#%%%d@v:lua.LauncherTap@%s%%X"):format(button_hl(id), id, cell)
  end
  return table.concat(cells)
end

function paint_bar()
  if not S.bar_win then
    return
  end
  local rows = {}
  for row = 1, api.nvim_win_get_height(S.bar_win) do
    rows[row] = button_cells(api.nvim_win_get_width(S.bar_win), row == 1)
  end
  api.nvim_buf_set_lines(S.bar_buf, 0, -1, false, vim.tbl_map(table.concat, rows))
  for row, cells in ipairs(rows) do
    local col = 0
    for id, cell in ipairs(cells) do
      api.nvim_buf_set_extmark(S.bar_buf, ns, row - 1, col, { end_col = col + #cell, hl_group = button_hl(id) })
      col = col + #cell
    end
  end
end

function M.bar_tap()
  local pos = fn.getmousepos()
  if pos.winid ~= S.bar_win then
    return
  end
  for id, button in ipairs(buttons) do
    if pos.wincol <= button_edge(api.nvim_win_get_width(S.bar_win), id) then
      return button.tap()
    end
  end
end

--- Show the launcher at its home screen. Safe to call again from any state.
function M.open()
  -- Set before the windows exist. Changing cmdheight later hands its row to the bottom window.
  vim.o.showtabline, vim.o.cmdheight, vim.o.showmode = 0, 0, false
  -- With a bar window the buttons end in that window, so the last window needs no statusline.
  vim.o.laststatus = config.button_rows > 1 and 0 or 2
  ensure_layout()
  if #S.items == 0 then
    S.items = apps.load(config.cache)
    if #S.items == 0 then
      M.refresh()
    end
  end
  if config.github then
    if #S.heatmap_days == 0 then
      S.heatmap_days = heatmap.load(config.heatmap_cache)
    end
    if (os.time() - S.heatmap_fetched) >= config.heatmap_ttl then
      refresh_heatmap(false)
    end
  end
  vim.go.statusline = "%#WinSeparator#%{repeat('─', winwidth(0))}"
  S.target, S.view = nil, nil
  reset_note()
  set_query("")
  chrome()
  render()
  focus_prompt()
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
  config.launch_cmd = config.launch_cmd
    or { fn.executable("termux-am") == 1 and "termux-am" or "am", "start", "-n" }
  reset_note()
  build_buttons()

  _G.LauncherTap = function(id)
    vim.schedule(buttons[id].tap)
  end
  for name, link in pairs({ LauncherSel = "PmenuSel", LauncherMatch = "Special", LauncherIcon = "Title" }) do
    api.nvim_set_hl(0, name, { link = link, default = true })
  end
  heatmap.setup_highlights()
  api.nvim_create_autocmd("ColorScheme", {
    callback = function()
      tinted = {}
      heatmap.setup_highlights()
    end,
  })
  api.nvim_create_user_command("Launcher", M.open, {})
  api.nvim_create_user_command("LauncherRefresh", M.refresh, {})
  api.nvim_create_autocmd("VimResized", {
    callback = function()
      if S.bar_win and api.nvim_win_is_valid(S.bar_win) then
        paint_bar()
      end
      if S.chip_win then
        paint_chips()
      end
      if S.heatmap_win and api.nvim_win_is_valid(S.heatmap_win) then
        paint_heatmap()
      end
    end,
  })
  api.nvim_create_autocmd("WinEnter", {
    callback = function()
      if api.nvim_get_current_win() == S.prompt_win then
        vim.cmd("startinsert!")
      else
        vim.cmd("stopinsert")
      end
    end,
  })
end

return M

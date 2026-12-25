local api = vim.api

local M = { HEIGHT = 7 }

---@class HeatmapDay
---@field date string   "YYYY-MM-DD"
---@field level integer 0..4

local LEVELS = {
  [0] = "LauncherHeatmap0",
  [1] = "LauncherHeatmap1",
  [2] = "LauncherHeatmap2",
  [3] = "LauncherHeatmap3",
  [4] = "LauncherHeatmap4",
}

local DEFAULT_BG = 0x0d1117

local DEFAULT_COLORS = {
  [0] = 0x21262d,
  [1] = 0x0e4429,
  [2] = 0x006d32,
  [3] = 0x26a641,
  [4] = 0x39d353,
}

function M.setup_highlights()
  api.nvim_set_hl(0, "LauncherHeatmapBg", { bg = DEFAULT_BG, default = true })
  for level = 0, 4 do
    api.nvim_set_hl(0, LEVELS[level], { fg = DEFAULT_COLORS[level], bg = DEFAULT_BG, default = true })
  end
end

---@param html string
---@return HeatmapDay[]
function M.parse_html(html)
  local days = {}
  for tag in html:gmatch("<td[^>]->") do
    local date = tag:match('data%-date="(%d%d%d%d%-%d%d%-%d%d)"')
    local level = tag:match('data%-level="(%d)"')
    if date and level then
      local n = tonumber(level)
      if n and n >= 0 and n <= 4 then
        days[#days + 1] = { date = date, level = n }
      end
    end
  end
  table.sort(days, function(a, b)
    return a.date < b.date
  end)
  return days
end

---@param lines string[]  "YYYY-MM-DD<TAB>level"
---@return HeatmapDay[]
function M.parse(lines)
  local days = {}
  for _, line in ipairs(lines) do
    local date, level = line:match("^(%d%d%d%d%-%d%d%-%d%d)\t([0-4])$")
    if date then
      days[#days + 1] = { date = date, level = tonumber(level) }
    end
  end
  return days
end

---@param path string
---@return HeatmapDay[]
function M.load(path)
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  return M.parse(vim.fn.readfile(path))
end

---@param user string
---@param path string
---@param cmd string[]?
---@param done fun(days: HeatmapDay[]?, err: string?)
function M.refresh(user, path, cmd, done)
  local today = os.date("%Y-%m-%d")
  local url = "https://github.com/users/" .. user .. "/contributions"
  if today > os.date("!%Y-%m-%d") then
    url = url .. "?to=" .. today
  end
  local argv = cmd or { "curl", "-fsSL", "--max-time", "15", url }
  local ok, err = pcall(
    vim.system,
    argv,
    { text = true },
    vim.schedule_wrap(function(res)
      local parsed = res.code == 0 and M.parse_html(res.stdout or "") or {}
      local days = {}
      for _, day in ipairs(parsed) do
        if day.date <= today then
          days[#days + 1] = day
        end
      end
      if #days == 0 then
        local msg = vim.trim(res.stderr or "")
        return done(nil, msg ~= "" and msg or "no contributions found")
      end
      local lines = {}
      for _, day in ipairs(days) do
        lines[#lines + 1] = day.date .. "\t" .. day.level
      end
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      vim.fn.writefile(lines, path)
      done(days)
    end)
  )
  if not ok then
    done(nil, tostring(err))
  end
end

---@param date string
---@return integer 0 (Sunday) .. 6 (Saturday)
local function weekday(date)
  local y, m, d = date:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  return os.date("*t", os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })).wday - 1
end

---@param days HeatmapDay[]
---@return table<integer, integer>[]  each week maps 0..6 -> level
function M.weeks(days)
  local weeks, current = {}, nil
  for _, day in ipairs(days) do
    local wd = weekday(day.date)
    if not current or wd == 0 then
      current = {}
      weeks[#weeks + 1] = current
    end
    current[wd] = day.level
  end
  return weeks
end

--- Render as many recent weeks as fit `width` (capped by `limit`) into `buf` (7 rows, Sun..Sat).
---@param buf integer
---@param ns integer
---@param days HeatmapDay[]
---@param width integer
---@param limit integer?
function M.render(buf, ns, days, width, limit)
  local weeks = M.weeks(days)
  -- Each week uses "▆▆ " (3 columns), minus the trailing space on the last week.
  local fit = math.max(1, math.floor((width + 1) / 3))
  local max_weeks = limit and math.max(1, math.min(fit, limit)) or fit
  local first = math.max(1, #weeks - max_weeks + 1)
  local count = #weeks - first + 1
  local grid_width = count > 0 and (count * 3 - 1) or 0
  local pad = (" "):rep(math.max(0, math.floor((width - grid_width) / 2)))

  local lines, marks = {}, {}
  local cell = "▆▆"
  for row = 0, M.HEIGHT - 1 do
    local parts = { pad }
    local col = #pad
    for w = first, #weeks do
      local level = weeks[w][row]
      if level ~= nil then
        parts[#parts + 1] = cell
        marks[#marks + 1] = { row, col, col + #cell, LEVELS[level] }
        col = col + #cell
      else
        parts[#parts + 1] = "  "
        col = col + 2
      end
      if w < #weeks then
        parts[#parts + 1] = " "
        col = col + 1
      end
    end
    lines[row + 1] = table.concat(parts)
  end

  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
  vim.bo[buf].modifiable = false
end

return M

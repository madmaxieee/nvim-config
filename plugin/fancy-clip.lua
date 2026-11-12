local state = {}

function state:pre_tohtml()
  if vim.fn.exists(":IBLDisable") ~= 0 then
    vim.cmd("IBLDisable")
  end
  if require("snacks").words.is_enabled() then
    self.snacks_words_enabled = true
    require("snacks").words.disable()
  end
  self.colors_name = vim.g.colors_name
  pcall(vim.cmd.colorscheme, require("kv").get("colorscheme_light"))
end

function state:post_tohtml()
  if vim.fn.exists(":IBLEnable") ~= 0 then
    vim.cmd("IBLEnable")
  end
  if self.snacks_words_enabled then
    require("snacks").words.enable()
  end
  pcall(vim.cmd.colorscheme, self.colors_name or "default")
end

-- Kitty clipboard protocol (OSC 5522), supported by kitty and libghostty
-- based terminals (ghostty, rex, ...). Unlike OSC 52 it can carry multiple
-- MIME types. https://sw.kovidgoyal.net/kitty/clipboard/
local CHUNK_SIZE = 4096 -- max raw bytes per packet, before base64

---@param metadata string
---@param payload? string already base64 encoded
---@diagnostic disable-next-line: unused-function, unused-local
local function osc5522(metadata, payload)
  return ("\027]5522;%s%s\027\\"):format(
    metadata,
    payload and (";" .. payload) or ""
  )
end

---@param items {mime: string, data: string}[]
---@diagnostic disable-next-line: unused-function, unused-local
local function osc5522_write(items)
  local packets = { osc5522("type=write") }
  for _, item in ipairs(items) do
    local meta = "type=wdata:mime=" .. vim.base64.encode(item.mime)
    for i = 1, math.max(#item.data, 1), CHUNK_SIZE do
      local chunk = item.data:sub(i, i + CHUNK_SIZE - 1)
      packets[#packets + 1] = osc5522(meta, vim.base64.encode(chunk))
    end
  end
  packets[#packets + 1] = osc5522("type=wdata")

  vim.tty.request(table.concat(packets), {
    timeout = 3000,
    on_timeout = function()
      vim.notify(
        "fancy-clip: no OSC 5522 response, does the terminal support it?",
        vim.log.levels.WARN
      )
    end,
  }, function(resp)
    local status = resp:match("^\027%]5522;type=write:status=(%u+)")
    if not status then
      return
    end
    if status ~= "DONE" then
      vim.notify(
        "fancy-clip: clipboard write failed: " .. status,
        vim.log.levels.ERROR
      )
    end
    return true
  end)
end

-- Writes the pasteboard directly through Hammerspoon. Local macOS only, but
-- works in any terminal (e.g. Rex, which drops non-text/plain OSC 5522 types).
local hammerspoon_code = [[
local file_path = _cli.args[2]

local file = io.open(file_path, "r")
if not file then
    io.stderr:write("fancy-clip: Failed to open file: " .. file_path)
    return
end
local raw_json = file:read("*a")
file:close()
os.remove(file_path)

if not raw_json then
    io.stderr:write("fancy-clip: Failed to read file: " .. file_path)
    return
end

local parsed = hs.json.decode(raw_json)
if not parsed then
    io.stderr:write("fancy-clip: Failed to parse JSON content")
    return
end

hs.pasteboard.clearContents()
for uti, content in pairs(parsed) do
    hs.pasteboard.writeDataForUTI(nil, uti, content, true)
end
]]

local MIME_TO_UTI = {
  ["text/plain"] = "public.utf8-plain-text",
  ["text/html"] = "public.html",
}

---@param items {mime: string, data: string}[]
local function hammerspoon_write(items)
  if vim.fn.executable("hs") == 0 then
    vim.notify(
      "fancy-clip: Hammerspoon CLI tool 'hs' not found.",
      vim.log.levels.ERROR
    )
    return
  end

  local by_uti = {} ---@type table<string, string>
  for _, item in ipairs(items) do
    by_uti[MIME_TO_UTI[item.mime] or item.mime] = item.data
  end
  local encoded_data = vim.json.encode(by_uti)

  local fd, filename_or_err = vim.uv.fs_mkstemp("/tmp/fancy-clip-XXXXXX")
  assert(fd, "Failed to create temporary file: " .. filename_or_err)
  local tempfile_path = filename_or_err

  local bytes, err = vim.uv.fs_write(fd, encoded_data, -1)
  assert(
    bytes == #encoded_data,
    "Failed to write to temporary file: " .. (err or "unknown error")
  )

  local ok
  ok, err = vim.uv.fs_close(fd)
  assert(ok, err)

  vim.system(
    { "hs", "--", tempfile_path },
    { stdin = hammerspoon_code },
    function(out)
      if out.code ~= 0 then
        vim.schedule(function()
          vim.notify(
            "fancy-clip: Hammerspoon failed: " .. out.stderr,
            vim.log.levels.ERROR
          )
        end)
      end
    end
  )
end

-- Swap to osc5522_write once Rex keeps text/html on OSC 5522 writes.
local clipboard_write = hammerspoon_write

--- Turns the standalone document produced by tohtml into a fragment that
--- rich text editors (Google Docs, Slides, Gmail, ...) render faithfully:
--- they drop <style> blocks and show <title> as text, but keep inline styles.
--- Google Docs also forces Courier New on <pre> and doesn't inherit fonts
--- reliably, so avoid <pre> and repeat the font on every span.
---@param html_lines string[]
---@return string
local function to_inline_html(html_lines)
  local html = table.concat(html_lines, "\n")

  local rules = {} ---@type table<string, string>
  local style = html:match("<style>(.-)</style>") or ""
  for selector, decls in style:gmatch("([^\n{}]-)%s*{([^}]*)}") do
    rules[vim.trim(selector)] = vim.trim(decls):gsub('"', "'")
  end

  local base = table.concat(
    vim.tbl_filter(function(s)
      return s ~= ""
    end, { rules["*"] or "", "white-space: pre-wrap" }),
    "; "
  )

  local pre = assert(html:match("<pre>(.-)</pre>"), "unexpected tohtml output")
  pre = pre:gsub("^\n", ""):gsub("\n+$", "")
  pre = pre:gsub('<span class="([^"]*)">', function(class)
    local decls = rules["." .. class]
    if not decls or decls == "" then
      return ('<span style="%s">'):format(base)
    end
    return ('<span style="%s; %s">'):format(base, decls)
  end)
  pre = pre:gsub("\r?\n", "<br>")

  local outer = base
  if rules["body"] and rules["body"] ~= "" then
    outer = outer .. "; " .. rules["body"]
  end
  return ('<meta charset="utf-8"><div><span style="%s">%s</span></div>'):format(
    outer,
    pre
  )
end

vim.api.nvim_create_user_command("FancyClip", function(args)
  -- since 0.12.0, the tohtml plugin is opt-in
  if not vim.g.loaded_2html_plugin then
    vim.cmd.packadd("nvim.tohtml")
  end

  if args.range == 0 then
    args.line1 = 1
    args.line2 = vim.api.nvim_buf_line_count(0)
  elseif args.range == 1 then
    args.line2 = args.line1
  end
  local begin_line = args.line1
  local end_line = args.line2

  state:pre_tohtml()

  local html_lines = require("tohtml").tohtml(0, {
    range = { begin_line, end_line },
    -- for availability on google docs
    font = "JetBrains Mono",
  })

  state:post_tohtml()

  local raw_lines =
    vim.api.nvim_buf_get_lines(0, begin_line - 1, end_line, false)

  clipboard_write({
    { mime = "text/plain", data = table.concat(raw_lines, "\n") },
    { mime = "text/html", data = to_inline_html(html_lines) },
  })
end, {
  range = true,
  nargs = 0,
})

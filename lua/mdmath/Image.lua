local uv = vim.loop
local util = require'mdmath.util'
local diacritics = require'mdmath.Image.diacritics'

local stdout = uv.new_tty(1, false)
if not stdout then
    error('failed to open stdout')
end

-- FIXME: This is a temporary solution to avoid conflicts with other plugins that
-- also uses Kitty's image protocol. We should find a better way to handle this.
local _id = 333
local function next_id()
    local id = _id
    _id = _id + 1
    return id
end

-- Kitty direct transmission limits chunks to 4096 base64 bytes (multiple of 4 except last).
local CHUNK_SIZE = 4096

local function tmux_escape(sequence)
    return "\x1bPtmux;" .. sequence:gsub("\x1b", "\x1b\x1b") .. "\x1b\\"
end

local function serialize_params(params)
    local tbl = {}
    for k, v in pairs(params) do
        tbl[#tbl + 1] = tostring(k) .. "=" .. tostring(v)
    end
    return table.concat(tbl, ",")
end

local function wrap_escape(sequence, in_tmux)
    if in_tmux then
        return tmux_escape(sequence)
    end
    return sequence
end

local function kitty_send(params, payload)
    assert(params.t == nil or params.t == 'd', 'only direct transmission (t=d) is supported')

    local first_params = {}
    for k, v in pairs(params) do
        first_params[k] = v
    end
    local quiet = first_params.q or 2
    first_params.q = quiet

    local tmux = os.getenv("TMUX")
    local in_tmux = tmux ~= nil and tmux ~= ""

    if payload == nil then
        local message = string.format("\x1b_G%s\x1b\\", serialize_params(first_params))
        stdout:write(wrap_escape(message, in_tmux))
        return
    end

    local encoded = vim.base64.encode(payload)
    local total = #encoded
    if total <= CHUNK_SIZE then
        local message = string.format("\x1b_G%s;%s\x1b\\", serialize_params(first_params), encoded)
        stdout:write(wrap_escape(message, in_tmux))
        return
    end

    -- Only the first chunk carries image metadata; continuation chunks carry m and q only.
    local messages = {}
    first_params.m = 1
    messages[1] = wrap_escape(
        string.format("\x1b_G%s;%s\x1b\\", serialize_params(first_params), encoded:sub(1, CHUNK_SIZE)),
        in_tmux
    )

    local offset = CHUNK_SIZE + 1
    while offset <= total do
        local chunk_end = offset + CHUNK_SIZE - 1
        local more = chunk_end < total and 1 or 0
        local chunk = encoded:sub(offset, chunk_end)
        messages[#messages + 1] = wrap_escape(
            string.format("\x1b_Gm=%d,q=%s;%s\x1b\\", more, tostring(quiet), chunk),
            in_tmux
        )
        offset = chunk_end + 1
    end

    stdout:write(table.concat(messages))
end

local Image = util.class 'Image'

function Image:__tostring()
    return string.format('<Image id=%d>', self.id)
end

function Image:_init(rows, cols, payload)
    local id = next_id()
    if self.id then
        self:close()
    end

    self.id = id
    self.rows = rows
    self.cols = cols

    kitty_send({a = 't', i = id, f = 100, t = 'd'}, payload)
    kitty_send({i = id, U = 1, a = 'p', r = rows, c = cols})
end

function Image.unicode_at(row, col)
    return '\u{10EEEE}' .. diacritics[row] .. diacritics[col]
end

function Image:text()
    local text = {}
    for row = 1, self.rows do
        local T = {}
        for col = 1, self.cols do
            T[#T + 1] = Image.unicode_at(row, col)
        end
        text[#text + 1] = table.concat(T)
    end
    return text
end

function Image:color()
    return self.id -- Color is represented by the id
end

function Image:close()
    if not self.id then
        return
    end

    kitty_send({i = self.id, a = 'd', d = 'I'})
    self.id = nil
end

return Image

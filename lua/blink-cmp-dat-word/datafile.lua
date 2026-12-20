---The DAT cache file's integrity, kept apart from dat.lua so the patch there
---stays a few hook lines.

local ffi = require("ffi")

---@class datword.datafile
local M = {}

---Write {data} to {filepath} through a file of its own beside it, then rename
---that over {filepath}, so the path only ever holds a whole file: a reader
---never sees a partial one, and writers racing on one path each finish whole
---(the last rename wins). It runs in one go, never yielding to the event loop,
---so an nvim that exits meanwhile (os.exit, :qa) leaves no file behind either;
---only a killed one can leave its own file, which nothing reads.
---
---@param filepath string
---@param data string
---@return string|nil err
function M.write_atomic(filepath, data)
  local fd, tmp = vim.uv.fs_mkstemp(filepath .. ".XXXXXX")
  if not fd then
    return tmp
  end

  local written, err = 0, nil
  while not err and written < #data do
    local n
    n, err = vim.uv.fs_write(fd, data:sub(written + 1), written)
    written = written + (n or 0)
  end
  local closed, close_err = vim.uv.fs_close(fd)
  err = err or (not closed and close_err) or nil

  if not err then
    local _, rename_err = vim.uv.fs_rename(tmp, filepath)
    err = rename_err
  end
  if err then
    vim.uv.fs_unlink(tmp)
  end
  return err
end

---Whether a cache file of {length} bytes holds the whole tree its header
---announces: the header, then {size} base and {size} check entries. A shorter
---file would make the load copy past the end of the data it read.
---
---@param length integer
---@param header_size integer
---@param size integer
---@return boolean
function M.complete(length, header_size, size)
  return length == header_size + 2 * ffi.sizeof("int32_t") * size
end

return M

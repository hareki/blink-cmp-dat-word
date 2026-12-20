---Writing the DAT cache file, kept apart from dat.lua so the patch there stays
---a hook line.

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
  if not closed then
    err = err or close_err
  end

  if not err then
    local _, rename_err = vim.uv.fs_rename(tmp, filepath)
    err = rename_err
  end
  if err then
    vim.uv.fs_unlink(tmp)
  end
  return err
end

return M

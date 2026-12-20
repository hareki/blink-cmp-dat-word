---The DAT cache file's integrity, kept apart from dat.lua so the patch there
---stays a few hook lines.

local async = require("blink-cmp-dat-word.async")
local fs = require("blink-cmp-dat-word.fs")

local ffi = require("ffi")

---@class datword.datafile
local M = {}

---Write {data} to {filepath} through a file of its own beside it, then rename
---that over {filepath}, so the path only ever holds a whole file: a reader
---never sees a partial one, and a writer that dies mid-write leaves the old
---file in place. Writers racing on one path each finish whole; the last
---rename wins.
---
---@async
---
---@param filepath string
---@param data string
---@param callback fun(err: nil|string)
function M.write_atomic(filepath, data, callback)
  async.schedule(function()
    local err, fd, tmp = async.await(vim.uv.fs_mkstemp, filepath .. ".XXXXXX")
    if err then
      error(err)
    end
    err = async.await(vim.uv.fs_close, fd)

    if not err then
      err = async.await(fs.write_bigfile, tmp, data, nil)
    end
    if not err then
      err = async.await(vim.uv.fs_rename, tmp, filepath)
    end
    if err then
      vim.uv.fs_unlink(tmp)
      error(err)
    end
  end, callback)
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

local d = require("blink-cmp-dat-word.done")
local dattree = require("blink-cmp-dat-word.dat")
local query = require("blink-cmp-dat-word.query")
local t = require("t")
local eq = t.eq

---The {i}th word of a made-up list: "a", "b", ..., "z", "ba", "bb", ...
---@param i integer
---@return string
local function word(i)
  local s = ""
  repeat
    s = string.char(97 + i % 26) .. s
    i = math.floor(i / 26)
  until i == 0
  return s
end

---@param count integer
---@return datword.Dat
local function tree(count)
  local dat = dattree.new()
  for i = 1, count do
    dat:_insert(word(i))
  end
  return dat
end

---Call {fn} with {...} and a callback, and wait for that callback.
---@return any ... The callback's arguments
local function await(fn, ...)
  local done, result = d.new(), nil
  local args = vim.F.pack_len(...)
  args[args.n + 1] = function(...)
    result = vim.F.pack_len(...)
    done:done()
  end
  fn(unpack(args, 1, args.n + 1))
  done:wait(5000)
  assert(result, "timed out")
  return unpack(result, 1, result.n)
end

---@param dat datword.Dat
---@param path string
---@return string|nil err
local function save(dat, path)
  return await(dat.save, dat, path)
end

---@param path string
---@return string|nil err
---@return boolean|nil ok
local function load(path)
  local dat = dattree.new()
  return await(dat.load_datafile, dat, path)
end

---@param path string
---@return string
local function read(path)
  local fd = assert(vim.uv.fs_open(path, "r", 384))
  local data = assert(vim.uv.fs_read(fd, assert(vim.uv.fs_fstat(fd)).size, 0))
  assert(vim.uv.fs_close(fd))
  return data
end

---@param path string
---@param size integer
local function truncate(path, size)
  local fd = assert(vim.uv.fs_open(path, "r+", 384))
  assert(vim.uv.fs_ftruncate(fd, size))
  assert(vim.uv.fs_close(fd))
end

describe("data file", function()
  -- Each test's own dir, and the cache path in it, removed after the test
  local dir, path
  before_each(function()
    dir = vim.fn.tempname()
    path = vim.fs.joinpath(dir, "cache.dat")
  end)
  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  it("rejects a cache file cut short", function()
    eq(nil, save(tree(2000), path))
    truncate(path, math.floor(vim.uv.fs_stat(path).size / 2))

    eq({ nil, false }, { load(path) })
  end)

  it("build replaces a cut cache with a whole one", function()
    vim.fn.mkdir(dir, "p")
    local words = {}
    for i = 1, 2000 do
      words[i] = word(i)
    end
    local list = vim.fs.joinpath(dir, "words.txt")
    vim.fn.writefile(words, list)
    local build = function(force)
      local dat = dattree.new({ data_file_dir = dir })
      eq(nil, await(dat.build, dat, list, force))
      return dat
    end

    build(true)
    local cache = vim.fn.glob(dir .. "/blink-cmp-dat-word/*.dat", false, true)
    eq(1, #cache)
    local whole = vim.uv.fs_stat(cache[1]).size
    truncate(cache[1], math.floor(whole / 2))

    local dat = build(false)
    eq(whole, vim.uv.fs_stat(cache[1]).size)
    for _, w in ipairs(words) do
      eq(true, dat:contains(w), w)
    end
    eq({ "ba", "baa", "bab" }, query.query(dat, "ba", 3, false))
    eq({ nil, true }, { load(cache[1]) })
  end)

  it("save keeps the old file whole until the new one replaces it", function()
    eq(nil, save(tree(1000), path))
    local old = read(path)

    -- What the path holds at each write of the new file
    local held = {}
    local fs_write = vim.uv.fs_write
    vim.uv.fs_write = function(...)
      held[#held + 1] = read(path) == old
      return fs_write(...)
    end
    local ok, err = pcall(save, tree(30000), path)
    vim.uv.fs_write = fs_write

    eq({ true, nil }, { ok, err })
    assert(#held > 0, "the save wrote nothing")
    eq(
      {},
      vim.tbl_filter(function(whole)
        return not whole
      end, held)
    )
    eq({ nil, true }, { load(path) })
    eq({ "cache.dat" }, vim.fn.readdir(dir))
  end)

  it("save leaves nothing beside the cache at any turn of the loop", function()
    -- So an nvim that exits while a save is pending leaves nothing behind
    vim.fn.mkdir(dir, "p")
    local seen = {}
    local check = assert(vim.uv.new_check())
    check:start(function()
      local handle = assert(vim.uv.fs_scandir(dir))
      for name in vim.uv.fs_scandir_next, handle do
        seen[name] = true
      end
    end)
    local err = save(tree(30000), path)
    check:stop()
    check:close()

    eq(nil, err)
    seen["cache.dat"] = nil
    eq({}, seen)
  end)

  it("save goes on when another process makes the dir first", function()
    -- The other process makes it between save's check and its own mkdir
    local fs_stat = vim.uv.fs_stat
    vim.uv.fs_stat = function(p, ...)
      if p == dir then
        vim.fn.mkdir(dir, "p")
        return nil
      end
      return fs_stat(p, ...)
    end
    local ok, err = pcall(save, tree(10), path)
    vim.uv.fs_stat = fs_stat

    eq({ true, nil }, { ok, err })
    eq({ nil, true }, { load(path) })
  end)

  it("saves racing on one path each finish whole", function()
    local sizes = {}
    for _, count in ipairs({ 1000, 30000 }) do
      local other = vim.fs.joinpath(dir, count .. ".dat")
      eq(nil, save(tree(count), other))
      sizes[vim.uv.fs_stat(other).size] = true
      vim.uv.fs_unlink(other)
    end

    local done, errs = d.new(), {}
    for _, count in ipairs({ 30000, 1000 }) do
      tree(count):save(path, function(err)
        errs[#errs + 1] = err or false
        if #errs == 2 then
          done:done()
        end
      end)
    end
    done:wait(5000)

    eq({ false, false }, errs)
    eq(true, sizes[vim.uv.fs_stat(path).size])
    eq({ nil, true }, { load(path) })
    eq({ "cache.dat" }, vim.fn.readdir(dir))
  end)
end)

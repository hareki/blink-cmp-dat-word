local d = require("blink-cmp-dat-word.done")
local dattree = require("blink-cmp-dat-word.dat")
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

---@param dat datword.Dat
---@param path string
---@return string|nil err
local function save(dat, path)
  local done, result = d.new(), nil
  dat:save(path, function(err)
    result = { err = err }
    done:done()
  end)
  done:wait(5000)
  assert(result, "save timed out")
  return result.err
end

---@param path string
---@return string|nil err
---@return boolean|nil ok
local function load(path)
  local done, result = d.new(), nil
  dattree.new():load_datafile(path, function(err, ok)
    result = { err = err, ok = ok }
    done:done()
  end)
  done:wait(5000)
  assert(result, "load_datafile timed out")
  return result.err, result.ok
end

---@param path string
---@param size integer
local function truncate(path, size)
  local fd = assert(vim.uv.fs_open(path, "r+", 384))
  assert(vim.uv.fs_ftruncate(fd, size))
  assert(vim.uv.fs_close(fd))
end

describe("data file", function()
  it("rejects a cache file cut short", function()
    local path = os.tmpname()
    eq(nil, save(tree(2000), path))
    truncate(path, math.floor(vim.uv.fs_stat(path).size / 2))

    local err, ok = load(path)
    eq(nil, err)
    eq(false, ok)

    vim.uv.fs_unlink(path)
  end)

  it("build replaces a cut cache with a whole one", function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local words = {}
    for i = 1, 2000 do
      words[i] = word(i)
    end
    local list = vim.fs.joinpath(dir, "words.txt")
    vim.fn.writefile(words, list)

    local build = function(force)
      local done, result = d.new(), nil
      local dat = dattree.new({ data_file_dir = dir })
      dat:build(list, force, function(err)
        result = { err = err }
        done:done()
      end)
      done:wait(5000)
      assert(result, "build timed out")
      eq(nil, result.err)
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
    eq({ nil, true }, { load(cache[1]) })

    vim.fn.delete(dir, "rf")
  end)

  it("save keeps the old file whole until the new one replaces it", function()
    local dir = vim.fn.tempname()
    local path = vim.fs.joinpath(dir, "cache.dat")
    eq(nil, save(tree(1000), path))
    local old = vim.uv.fs_stat(path).size

    -- What the path holds at every turn of the loop while a bigger tree,
    -- written in several chunks, is saved over it
    local sizes = {}
    local check = assert(vim.uv.new_check())
    check:start(function()
      local stat = vim.uv.fs_stat(path)
      sizes[stat and stat.size or -1] = true
    end)
    local err = save(tree(30000), path)
    check:stop()
    check:close()

    eq(nil, err)
    local new = vim.uv.fs_stat(path).size
    assert(new > 64 * 1024, "the new tree fits in one chunk")
    sizes[old], sizes[new] = nil, nil
    eq({}, sizes)
    eq({ nil, true }, { load(path) })
    eq({ "cache.dat" }, vim.fn.readdir(dir))

    vim.fn.delete(dir, "rf")
  end)

  it("save leaves nothing beside the cache at any turn of the loop", function()
    -- So an nvim that exits while a save is pending leaves nothing behind
    local dir = vim.fn.tempname()
    local path = vim.fs.joinpath(dir, "cache.dat")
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

    vim.fn.delete(dir, "rf")
  end)

  it("save goes on when another process makes the dir first", function()
    local dir = vim.fn.tempname()
    local path = vim.fs.joinpath(dir, "cache.dat")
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

    vim.fn.delete(dir, "rf")
  end)

  it("saves racing on one path each finish whole", function()
    local dir = vim.fn.tempname()
    local path = vim.fs.joinpath(dir, "cache.dat")
    local sizes = {}
    for _, count in ipairs({ 1000, 30000 }) do
      local probe = vim.fs.joinpath(dir, count .. ".dat")
      eq(nil, save(tree(count), probe))
      sizes[vim.uv.fs_stat(probe).size] = true
      vim.uv.fs_unlink(probe)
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

    vim.fn.delete(dir, "rf")
  end)
end)

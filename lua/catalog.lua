-- The standard recipe catalog and optional private catalogs from recipe-sources.
local util = require "util"
local md5 = require "md5"
local lhsys = require "lhsys"

local catalog = {}

function catalog.standard_dir()
    return os.getenv("LHELPER_RECIPE_REPOSITORY_DIR") or ""
end

function catalog.private_sources()
    local home = os.getenv("HOME") or ""
    local filename = home .. "/.config/lhelper/recipe-sources"
    local sources = {}
    if not util.exists(filename) then return sources end
    local file, err = io.open(filename, "r")
    if not file then error(err, 0) end
    local input <close> = file
    local names = { standard = true }
    local number = 0
    for line in input:lines() do
        number = number + 1
        line = util.trim(line)
        if line ~= "" and not util.starts_with(line, "#") then
            local kind, name, location = line:match("^(%S+)%s+([%w_][%w_.-]*)%s+(.+)$")
            local context = filename .. ":" .. number .. ": "
            if kind ~= "dir" and kind ~= "git" then
                error(context .. "expected 'dir NAME PATH' or 'git NAME URL'", 0)
            end
            local key = name:lower()
            if names[key] then
                error(context .. "duplicate or reserved catalog name '" .. name .. "'", 0)
            end
            names[key] = true
            if util.starts_with(location, "~/") then
                location = home .. location:sub(2)
            end
            local absolute = util.starts_with(location, "/") or location:match("^%a:/")
            local dir = location
            if kind == "git" then
                if not (absolute or location:match("^[^/%s:]+:")) then
                    error(context .. "catalog '" .. name .. "' needs a Git URL or absolute path", 0)
                end
                -- A changed URL gets a new checkout rather than pulling from
                -- the old origin.
                dir = os.getenv("LHELPER_WORKING_DIR") .. "/recipe-sources/" .. key ..
                    "/" .. md5.sumhexa(location)
            elseif not absolute then
                error(context .. "catalog '" .. name .. "' needs an absolute path", 0)
            end
            sources[#sources + 1] = { kind = kind, name = name, location = location, dir = dir }
        end
    end
    return sources
end

local function check_available(source)
    if source.kind == "git" then
        if not util.is_dir(source.dir .. "/.git") then
            error("recipe catalog '" .. source.name .. "' is missing; run 'lhelper update recipes'", 0)
        end
    elseif not util.is_dir(source.dir) then
        error("recipe catalog '" .. source.name .. "': directory does not exist: " .. source.dir, 0)
    end
end

-- Explicit path overrides must keep the privacy of any configured catalog
-- they point at, even when the path is spelled differently.
function catalog.private_source_at(dir, sources)
    if #sources == 0 then return nil end
    local path = lhsys.realpath(dir)
    if not path then return nil end
    for _, source in ipairs(sources) do
        if source.kind and lhsys.realpath(source.dir) == path then return source end
    end
end

function catalog.available_sources()
    local private_sources = catalog.private_sources()
    local dir = catalog.standard_dir()
    local override = catalog.private_source_at(dir, private_sources)
    local sources = { override or { name = "standard", dir = dir } }
    for _, source in ipairs(private_sources) do
        check_available(source)
        if source ~= override then sources[#sources + 1] = source end
    end
    return sources
end

function catalog.update(source)
    if source.kind == "dir" then
        check_available(source)
        return
    end
    print("Updating recipe catalog '" .. source.name .. "'")
    local code
    if util.is_dir(source.dir .. "/.git") then
        code = util.spawn({"git", "pull", "--ff-only"}, { cwd = source.dir })
    else
        local parent = util.dirname(source.dir)
        local ok, err = util.mkdir_p(parent)
        if not ok and not util.is_dir(parent) then
            error("cannot create checkout directory: " .. tostring(err), 0)
        end
        -- Expose the checkout to recipe lookup only after Git populates it.
        local staging = source.dir .. ".clone-" .. math.random(0, 0x7fffffff)
        local created, create_err = lhsys.mkdir(staging)
        if not created then error(create_err, 0) end
        code, err = lhsys.spawn({"git", "clone", "--depth", "1", "--", source.location, staging})
        if code == 0 then
            local moved, move_err = os.rename(staging, source.dir)
            if moved then return end
            util.rm_rf(staging)
            if util.is_dir(source.dir .. "/.git") then return end
            error("cannot install recipe catalog '" .. source.name .. "': " .. move_err, 0)
        end
        util.rm_rf(staging)
        if not code then error(err, 0) end
    end
    if code ~= 0 then
        error("updating recipe catalog '" .. source.name .. "' failed (git exited with status " .. code .. ")", 0)
    end
end

return catalog

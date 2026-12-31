-- Replaces youcubeapi.lua of an installed YouCube client with this server's version
local base = "https://raw.githubusercontent.com/sekaiplayer001-tech/my-youcube-server/main/client/"
local dirs = { ".", "lib", "apis", "modules", "/", "/lib", "/apis", "/modules", "/Program_Files/YouCube", "/Program_Files/YouCube/lib" }

local function find(name)
    for _, dir in ipairs(dirs) do
        local path = fs.combine(dir, name)
        if fs.exists(path) then
            return path
        end
    end
    error(name .. " not found: install YouCube first", 0)
end

for _, name in ipairs({ "youcubeapi.lua", "youcube.lua" }) do
    local target = find(name)
    local response = assert(http.get(base .. name))
    local code = response.readAll()
    response.close()

    local file = assert(fs.open(target, "w"))
    file.write(code)
    file.close()
    print("Updated " .. target)
end

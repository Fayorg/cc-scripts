--[[
  First-time setup for a computer. In-game, paste (Ctrl+V):

    wget run https://raw.githubusercontent.com/Fayorg/cc-scripts/main/install.lua

  Add package names at the end to install them too, e.g.:

    wget run https://raw.githubusercontent.com/Fayorg/cc-scripts/main/install.lua demo-dashboard
]]

local REPO = "Fayorg/cc-scripts"
local BRANCH = "main"
local TEMP = "/.ccpkg-install.lua"

if not http then error("HTTP is disabled on this server (http.enabled in the CC: Tweaked config).", 0) end

-- Fetch ccpkg itself and let it install itself properly (it pins the exact commit).
local url = ("https://raw.githubusercontent.com/%s/%s/packages/ccpkg/ccpkg.lua"):format(REPO, BRANCH)
local response, err = http.get(url, nil, true)
if not response then error("Could not download ccpkg: " .. tostring(err), 0) end
local handle = fs.open(TEMP, "wb")
handle.write(response.readAll())
handle.close()
response.close()

settings.set("ccpkg.repo", REPO)
settings.set("ccpkg.branch", BRANCH)
settings.save()

local ok = shell.run(TEMP, "install", "ccpkg", ...)
fs.delete(TEMP)
if ok then
  print()
  print("Done. Try: ccpkg list")
end

local archive = require("lib/archive")
local path = require("lib/path")
local transaction = require("lib/transaction")

local plan = {}

function plan.target(id, record)
  return record and record.installTarget or ("apps/lua/" .. id)
end

function plan.under(filename, target)
  local fileKey, targetKey = path.caseKey(filename), path.caseKey(target)
  return fileKey and targetKey and fileKey:sub(1, #targetKey + 1) == targetKey .. "/"
end

function plan.overlaps(a, b)
  return path.caseKey(a) == path.caseKey(b) or plan.under(a, b) or plan.under(b, a)
end

function plan.snapshots(fs, record, target, blocked, checkpoint)
  local files, byKey = {}, {}
  for _, filename in ipairs(record and record.files or {}) do
    if checkpoint then checkpoint() end
    if not plan.under(filename, target) or blocked(filename) then
      return nil, "installed ownership record contains a path outside its managed files"
    end
    local previous, err = transaction.read(fs, filename)
    if err then return nil, "backup " .. filename .. ": " .. err end
    local item = { name = filename, bytes = previous }
    files[#files + 1], byKey[path.caseKey(filename)] = item, item
  end
  return files, byKey
end

function plan.checkTarget(model, id, target)
  local targetKey = path.caseKey(target)
  for otherId, other in pairs(model.apps) do
    if otherId ~= id then
      if path.caseKey(plan.target(otherId, other)) == targetKey then
        return nil, "installation target is already managed by " .. otherId
      end
      for _, filename in ipairs(other.files) do
        if plan.overlaps(filename, target) then return nil, "target overlaps files managed by " .. otherId end
      end
    end
  end
  return true
end

function plan.install(fs, model, app, prepared, blocked, adopt, checkpoint)
  local record = model.apps[app.id]
  local target = app.install_target
  if record and path.caseKey(plan.target(app.id, record)) ~= path.caseKey(target) then
    return nil, "installed target differs from the update target"
  end
  local ok, err = plan.checkTarget(model, app.id, target)
  if not ok then return nil, err end
  local backups, before = plan.snapshots(fs, record, target, blocked, checkpoint)
  if not backups then return nil, before end
  local job = { deletes = {}, writes = {}, backups = backups }
  local after = {}
  local entry = path.caseKey(target .. "/" .. archive.target(target) .. ".lua")
  local descriptor = path.caseKey(target .. "/manifest.ini")

  for _, filename in ipairs(prepared.files) do
    if checkpoint then checkpoint() end
    if not plan.under(filename, target) or blocked(filename) then return nil, "archive touches companion state or an unrelated path" end
    local key = path.caseKey(filename)
    after[key] = filename
    local old = before[key]
    if not old then
      local existing
      existing, err = transaction.read(fs, filename)
      if err then return nil, "backup " .. filename .. ": " .. err end
      if existing ~= nil then
        if not adopt or not adopt[key] then return nil, "refusing to overwrite an unowned file: " .. filename end
        old = { name = filename, bytes = existing }
        backups[#backups + 1] = old
      end
    end
    local rank = key == descriptor and 3 or (key == entry and 2 or 1)
    local previous
    if old and old.name == filename then previous = old.bytes end
    job.writes[#job.writes + 1] = { name = filename, bytes = prepared.read(filename), previous = previous, rank = rank }
  end

  for key, old in pairs(before) do
    if old.bytes ~= nil and after[key] ~= old.name then job.deletes[#job.deletes + 1] = old end
  end
  table.sort(job.deletes, function(a, b) return a.name < b.name end)
  table.sort(job.writes, function(a, b)
    if a.rank == b.rank then return a.name < b.name end
    return a.rank < b.rank
  end)
  return job
end

-- Native uninstall recycles the directory. Require proof that the whole tree
-- consists of owned files and their parent directories before calling it.
function plan.canRecycle(fs, target, owned)
  local parents, present = {}, {}
  local expected = 0
  local targetKey = path.caseKey(target)
  for key, file in pairs(owned) do
    if file.bytes ~= nil then expected = expected + 1 end
    local parent = key:match("^(.*)/[^/]+$")
    while parent and parent ~= targetKey do
      parents[parent] = true
      parent = parent:match("^(.*)/[^/]+$")
    end
  end
  local pending, visited = { target }, 0
  while #pending > 0 do
    local directory = table.remove(pending)
    local entries = transaction.call(fs, "scanDir", directory)
    if type(entries) ~= "table" then return false end
    for _, item in ipairs(entries) do
      visited = visited + 1
      if visited > 10000 or type(item) ~= "table" or type(item.name) ~= "string"
        or item.name:find("/", 1, true) or path.normalize(item.name) ~= item.name
        or item.isReparsePoint ~= false or type(item.isDirectory) ~= "boolean" then return false end
      local child = directory .. "/" .. item.name
      local key = path.caseKey(child)
      if item.isDirectory then
        if not parents[key] then return false end
        pending[#pending + 1] = child
      elseif not owned[key] or owned[key].bytes == nil or present[key] then
        return false
      else
        present[key] = true
        expected = expected - 1
      end
    end
  end
  return expected == 0 and next(present) ~= nil
end

return plan

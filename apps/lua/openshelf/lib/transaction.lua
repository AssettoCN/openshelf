local transaction = {}

function transaction.call(fs, method, ...)
  local fn = fs[method]
  if type(fn) ~= "function" then return nil, method .. " is unavailable" end
  local ok, value, err = pcall(fn, ...)
  if not ok then return nil, method .. " failed: " .. tostring(value) end
  return value, err
end

function transaction.read(fs, filename)
  local value, err = transaction.call(fs, "read", filename)
  if value ~= nil and type(value) ~= "string" then return nil, "invalid file read result" end
  return value, err
end

function transaction.write(fs, filename, bytes)
  local ok, err = transaction.call(fs, "createFileDir", filename)
  if ok ~= true then return nil, err or "cannot create parent directory" end
  ok, err = transaction.call(fs, "writeAtomic", filename, bytes)
  if ok ~= true then return nil, err or "atomic write failed" end
  return true
end

function transaction.new(fs)
  local journal, job = {}, {}

  function job.remember(filename, previous)
    journal[#journal + 1] = { filename = filename, previous = previous }
  end

  function job.write(filename, bytes, previous)
    local ok, err = transaction.write(fs, filename, bytes)
    if not ok then return nil, "write " .. filename .. ": " .. err end
    job.remember(filename, previous)
    return true
  end

  function job.delete(filename, previous)
    if previous == nil then return true end
    local ok, err = transaction.call(fs, "delete", filename)
    if ok ~= true then return nil, "delete " .. filename .. ": " .. (err or "file removal failed") end
    job.remember(filename, previous)
    return true
  end

  function job.rollback(checkpoint)
    local errors = {}
    for i = #journal, 1, -1 do
      if checkpoint then checkpoint() end
      local change = journal[i]
      local ok, err
      if change.previous ~= nil then
        ok, err = transaction.write(fs, change.filename, change.previous)
      else
        ok, err = transaction.call(fs, "delete", change.filename)
      end
      if ok ~= true then errors[#errors + 1] = change.filename .. ": " .. (err or "rollback failed") end
    end
    return errors
  end

  return job
end

return transaction

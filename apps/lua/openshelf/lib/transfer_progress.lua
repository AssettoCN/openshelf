local transfer = { holdSeconds = 1 }
local stages = {
  downloading = { 0.15, "下载安装包", true },
  verifying = { 0.72, "校验文件（SHA-256）", true },
  extracting = { 0.84, "解压中", true },
  staging = { 0.94, "写入并热加载", false },
  writing = { 0.94, "写入并热加载", false },
  complete = { 1, "更新完成", false },
  failed = { nil, "操作失败", false },
  cancelled = { nil, "已取消", false },
}

function transfer.record(stage, status)
  local phase = stages[stage]
  if not phase then return { stage = stage, label = "处理中", cancellable = false } end
  local label = stage == "complete" and status == "installed" and "安装完成" or phase[2]
  return { stage = stage, fraction = phase[1], label = label, cancellable = phase[3] }
end

function transfer.fromBytes(loaded, total)
  if type(loaded) ~= "number" or loaded ~= loaded or type(total) ~= "number" or not (total > 0 and total < math.huge) then
    return nil
  end
  local received = math.max(0, math.min(1, loaded / total))
  return (15 + 55 * received) / 100
end

function transfer.elapsed(seconds)
  local elapsed = math.max(0, seconds - 0.25)
  return 0.15 + 0.47 * elapsed / (elapsed + 3)
end

function transfer.percent(fraction)
  return math.floor(fraction * 100 + 0.5 + 1e-9)
end

return transfer

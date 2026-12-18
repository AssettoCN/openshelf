local registry = require("lib/registry")
local schema = require("lib/schema")

local feedback = {}
local progressLabels = {
  downloading = "下载中", verifying = "校验中", extracting = "解压中", staging = "备份与暂存",
  writing = "写入中", complete = "完成", failed = "操作失败", cancelled = "已取消",
}
local fragments = {
  { "rollback incomplete", "部分文件未能恢复，请检查备份。" },
  { "target app is running", "请先关闭目标插件。" },
  { "updates require its original source", "只能从插件的原安装来源更新。" },
  { "web redirect policy is unconfigured", "当前 CSP 网络接口无法限制重定向，联网请求已停用。" },
  { "running-state", "目前无法确认插件是否已关闭。" },
  { "running state is unknown", "目前无法确认插件是否已关闭。" },
  { "self-update lock", "伴侣更新锁已占用或无法释放。" },
  { "restart manually", "请手动重新打开伴侣。" },
  { "did not reload", "文件已写入，下次打开游戏时会重新加载。" },
  { "noticeNewApp", "文件已写入，下次打开游戏时会重新加载。" },
  { "unowned file", "目标目录中有不归商店管理的文件。" },
  { "archive manifest.ini", "压缩包缺少有效的插件入口配置。" },
  { "self-update manifest.ini VERSION does not match", "伴侣更新包的版本与目录不一致。" },
  { "self-update manifest.ini requires", "伴侣更新包缺少有效的版本号。" },
  { "self-update package", "伴侣更新包缺少必要的运行文件或配置无效。" },
  { "Lua source compiler is unavailable", "当前运行环境无法检查 Lua 入口。" },
  { "archive Lua entry", "压缩包的 Lua 入口无效。" },
  { "manifest", "本地插件记录读取或保存失败。" },
  { "SHA-256 mismatch", "压缩包校验失败。" },
  { "size mismatch", "下载文件大小与目录记录不一致。" },
  { "size limit", "压缩包超过大小限制。" },
  { "archive", "压缩包未通过安全检查。" },
  { "ZIP", "压缩包无法读取。" },
  { "network timeout", "网络请求超时。" },
  { "unavailable", "当前 CSP 或网络未提供所需能力。" },
  { "in progress", "已有操作正在进行。" },
  { "protected", "请使用伴侣自更新入口。" },
  { "disabled", "该功能已关闭。" },
  { "cancelled", "操作已取消。" },
}
local statuses = {
  redirect_follow = "重定向由 CSP 跟随，仅校验初始网址。",
  stale = "市场暂不可用，已读取上次同步的目录。",
  hit = "目录未变化，已使用本地缓存。",
  fallback = "无法读取在线镜像列表，已尝试默认设置。",
  circuit_open = "镜像连续失败，已暂时停用。",
  cooldown = "镜像冷却中，已跳过。",
  updated = "市场目录已更新。",
  invalid = "已跳过无效配置或缓存。",
  disallowed = "网址未通过白名单检查。",
  write_error = "目录缓存保存失败。",
  icon_local = "无法读取本地图标，已使用默认图标。",
  icon_disallowed = "图标地址未通过白名单检查。",
  icon_network = "当前传输未能读取货架图标。",
  icon_hash = "图标校验失败，已使用默认图标。",
  icon_format = "货架图标格式无效或过大。",
  icon_cache = "无法读取或保存图标缓存。",
}

function feedback.reason(err, default)
  if type(err) == "string" then
    local location = err:match("recovery files kept at (apps/%.openshelf%-work/self%-[a-f0-9]+)")
    if location then return "部分文件未能恢复。备份位置 " .. location end
    local status = err:match("HTTP ([1-5][0-9][0-9])")
    if status then return "服务器返回 HTTP " .. status .. "。" end
    for _, pair in ipairs(fragments) do
      if err:find(pair[1], 1, true) then return pair[2] end
    end
  end
  return default or "操作未能完成，请稍后重试。"
end

function feedback.event(event)
  if type(event) ~= "table" then return nil end
  local label = statuses[event.status]
  if event.status == "redirect_follow" and event.action == "install-event" then
    local app = schema.id(event.appId, 64) and ("（" .. event.appId .. "）") or ""
    label = "安装事件" .. app .. "的重定向由 CSP 跟随，仅校验初始网址。"
  end
  if not label and event.level == "warn" then
    label = feedback.reason(event.message, event.action == "download" and "镜像下载失败。" or "市场请求未能完成。")
  end
  if not label then return nil end
  local host = type(event.host) == "string" and registry.host("https://" .. event.host)
  return host and (host .. " · " .. label) or label
end

function feedback.progress(record)
  return { stage = record.stage, fraction = record.fraction,
    label = progressLabels[record.stage] or "处理中", cancellable = record.cancellable }
end

return feedback

local download = require("lib/download")
local progress = require("lib/transfer_progress")

return {
  futureByteEventsCanMapLinearlyIntoDownloading = function(t)
    local values, onProgress = {}, nil
    local mirror = { fetchWithMirrors = function(_, _, _, _, request)
      onProgress = request.onProgress
      return function() end
    end }
    local cancel = download.prepare({}, mirror, {}, {}, {
      progress = function(record) values[#values + 1] = record end,
    }, function() error("unexpected completed download") end)
    t.equal(values[1].fraction, 0.15)
    onProgress(2, 4)
    t.equal(values[2].stage, "downloading")
    t.equal(values[2].fraction, 0.425)
    t.equal(values[2].hasBytes, true)
    onProgress(4, 4)
    t.equal(values[3].fraction, 0.70)
    t.equal(progress.fromBytes(10, 4), 0.70)
    onProgress(1, 0)
    cancel()
    onProgress(4, 4)
    t.equal(#values, 3)
  end,

  elapsedProgressWaitsThenIncreasesWithinDownloadRange = function(t)
    t.equal(progress.elapsed(0), 0.15)
    t.equal(progress.elapsed(0.25), 0.15)
    local last = 0.15
    for _, seconds in ipairs({ 0.26, 0.3, 1, 2, 3, 5, 10, 60, 10000 }) do
      local nextFraction = progress.elapsed(seconds)
      assert(nextFraction > last and nextFraction < 0.62)
      last = nextFraction
    end
  end,
}

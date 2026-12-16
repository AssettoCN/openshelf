local semver = require("lib/semver")

return {
  coreAndBuild = function(t)
    local version = assert(semver.parse("1.2.3-alpha.1+build.01"))
    t.equal(version.major, "1")
    t.equal(version.minor, "2")
    t.equal(version.patch, "3")
    t.equal(version.prerelease[2], "1")
    t.equal(version.build[2], "01")
    t.equal(semver.compare("0.1.0", "0.1.0"), 0)
    t.equal(semver.compare("1.2.0", "1.2.1"), -1)
    t.equal(semver.compare("1.2.3+1", "1.2.3+2"), 0)
    t.equal(semver.isNewer("1.2.1", "1.2.0"), true)
    t.equal(semver.isNewer("1.2.0", "1.2.0+new"), false)
  end,

  prereleasePrecedence = function(t)
    local sequence = {
      "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta",
      "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0",
    }
    for i = 2, #sequence do
      t.equal(semver.compare(sequence[i - 1], sequence[i]), -1)
      t.equal(semver.compare(sequence[i], sequence[i - 1]), 1)
    end
    t.equal(semver.compare("1.0.0-12", "1.0.0-A"), -1)
    t.equal(semver.compare("1.0.0-A", "1.0.0-a"), -1)
    t.equal(semver.compare("1.0.0-9007199254740992", "1.0.0-9007199254740993"), -1)
    t.equal(semver.compare("9007199254740993.0.0", "9007199254740992.99.99"), 1)
    assert(semver.parse("1.0.0-001a"))
  end,

  rejectsInvalidVersions = function(t)
    for _, version in ipairs({
      "", "1", "1.2", "01.2.3", "1.02.3", "1.2.03", "v1.2.3", "1.2.3 ",
      "1.2.3-", "1.2.3+", "1.2.3-01", "1.2.3-00.a", "1.2.3-rc..1", "1.2.3-.rc",
      "1.2.3+build.", "1.2.3+x+y", "1.2.3-雪", "1.2.3\0",
    }) do
      t.reject("SemVer", semver.parse(version))
    end
    t.reject("left version", semver.compare(nil, "1.0.0"))
    t.reject("right version", semver.isNewer("1.0.0", {}))
  end,
}

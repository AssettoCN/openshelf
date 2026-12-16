local json = require("lib/json")

return {
  roundTrip = function(t)
    local input = [[{"z":[true,false,null,1.25e2,-0.5,"\b\f\n\r\t\/\\\"","\u4e2d\uD83D\uDE80","\u0000"],"ä":"雪","a":{}}]]
    local value = assert(json.decode(input))
    t.equal(json.kind(value), "object")
    t.equal(json.kind(value.z), "array")
    t.equal(value.z[2], false)
    t.equal(value.z[3], json.null)
    t.equal(value.z[4], 125)
    t.equal(value.z[5], -0.5)
    t.equal(value.z[6], "\b\f\n\r\t/\\\"")
    t.equal(value.z[7], "中🚀")
    t.equal(value.z[8], "\0")
    t.equal(value["ä"], "雪")
    t.equal(json.kind(value.a), "object")
    local stable = assert(json.encode(value))
    t.equal(stable:sub(1, 7), '{"a":{}')
    t.equal(json.encode(json.decode(stable)), stable)
  end,

  containersAndScalars = function(t)
    t.equal(json.encode(json.object()), "{}")
    t.equal(json.encode(json.array()), "[]")
    t.equal(json.kind(json.decode(" []\n")), "array")
    t.equal(json.kind(json.decode("{}")), "object")
    t.equal(json.encode({ "a", "b" }), '["a","b"]')
    t.equal(json.encode({ b = 1, a = 2 }), '{"a":2,"b":1}')
    t.equal(json.decode("false"), false)
    t.equal(json.encode(false), "false")
    t.equal(json.decode("null"), json.null)
    t.equal(json.encode(json.null), "null")
    t.equal(json.decode("-1.125e-2"), -0.01125)
  end,

  rejectsMalformedInput = function(t)
    for _, input in ipairs({
      "", " ", "nul", "true false", "[1,]", "[1 2]", "[", '{"a":0,}', '{"a" 0}', '{"a":}',
      '{"a":1,"\\u0061":2}', "00", "-01", "1.", "1e+", "+1", "0x20", "NaN", "1e309",
      [["\q"]], [["\uZZZZ"]], [["\ud800\u0041"]], [["\udfff"]], [["\ud800"]], '"x',
      '"\n"', '"\0"', '"\192\128"', '"\237\160\128"', '"\244\144\128\128"', '"\240\144\128"',
    }) do
      t.reject("JSON byte", json.decode(input))
    end
    t.reject("string", json.decode(nil))
    t.reject("nesting limit", json.decode(string.rep("[", 129) .. string.rep("]", 129)))
  end,

  rejectsUnencodableValues = function(t)
    local cycle = {}
    cycle.self = cycle
    t.reject("cyclic", json.encode(cycle))
    t.reject("non-finite", json.encode(math.huge))
    t.reject("non-finite", json.encode(0 / 0))
    t.reject("UTF-8", json.encode("\255"))
    t.reject("dense", json.encode(json.array({ [2] = 5 })))
    t.reject("keys", json.encode({ [1] = "a", x = "b" }))
    t.reject("nil", json.encode(nil))
  end,
}

local hash = require("lib/hash")
local json = require("lib/json")

return {
  crc32StandardVectorAndByteRange = function(t)
    for _, crc32 in ipairs({ hash.crc32, hash.pure.crc32 }) do
      t.equal(crc32("123456789"), 0xcbf43926)
      t.equal(crc32("prefix123456789tail", 7, 15), 0xcbf43926)
      t.equal(crc32(""), 0)
    end
  end,

  standardAndBinaryVectors = function(t)
    local vectors = {
      { "", "d41d8cd98f00b204e9800998ecf8427e", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
      { "abc", "900150983cd24fb0d6963f7d28e17f72", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
      { string.rep("1234567890", 8), "57edf4a22be3c955ac49da2e2107b67a", "f371bc4a311f2b009eef952dd83ca80e2b60026c8e935592d0f9c308453c813e" },
      { string.rep("a", 56), "3b0c8ac703f828b04c6c197006d17218", "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a" },
      { string.rep("a", 64), "014842d480b571495a4a0363793f7367", "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb" },
      { "a\0b", "70350f6027bce3713f6b76473084309b", "59b271ae1bbcb1d31d41929817f4b16fb439eb4f31520b5ad1d5ce98920a7138" },
    }
    for _, vector in ipairs(vectors) do
      t.equal(hash.pure.md5(vector[1]), vector[2])
      t.equal(hash.pure.sha256(vector[1]), vector[3])
      t.equal(hash.md5(vector[1]), vector[2])
      t.equal(hash.sha256(vector[1]), vector[3])
    end
    t.reject("byte string", hash.md5({}))
    t.reject("byte string", hash.sha256(false))
  end,

  indexFingerprint = function(t)
    local index = t.read("contracts/examples/index.json")
    local descriptor = assert(json.decode(t.read("contracts/examples/index-md5.json")))
    t.equal(#index, descriptor.size)
    t.equal(hash.md5(index), descriptor.md5)
    t.equal(hash.pure.md5(index), descriptor.md5)
  end,
}

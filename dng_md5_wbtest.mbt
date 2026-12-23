// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "DNG MD5 agrees with RFC 1321 and handles padding across block boundaries" {
  for
    (data, expected) in [
      (b"", "d41d8cd98f00b204e9800998ecf8427e"),
      (b"abc", "900150983cd24fb0d6963f7d28e17f72"),
      (b"message digest", "f96b697d7cb7938d525a2f31aaf161d0"),
      (
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "d174ab98d277d9f5a5611c2c9f419d9f",
      ),
      (Bytes::make(55, 97), "ef1772b6dff9a122358552954ad0df65"),
      (Bytes::make(56, 97), "3b0c8ac703f828b04c6c197006d17218"),
      (Bytes::make(64, 97), "014842d480b571495a4a0363793f7367"),
    ] {
    assert_eq(@hex.encode(dng_md5(data)), expected)
    for i in 0..<=data.length() {
      let ctx = DngMd5::new()
      ctx.update(data[:i])
      ctx.update(data[i:])
      assert_eq(@hex.encode(ctx.finish()), expected)
    }
  }
}

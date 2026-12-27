// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Capture the linear input to the editor's color transform, immediately
// after its existing luminance/chroma denoiser. Keep the display pass out
// of the pixel comparison. Its cost is included in both editor timings.
fn editor(
  rgb : FixedArray[Float],
  width : Int32,
  height : Int32,
  strength : Double,
) -> FixedArray[Float] raise {
  let scene = @edit.Scene::new(width, height, rgb)
  let n = @edit.NOISE_TILE
  let tiles = scene.flat_parts(width, height)
  let sample = FixedArray::makei(tiles.length() * n * n * 3, i => {
    let (x, y) = tiles[i / (n * n * 3)]
    let row = i / (n * 3) % n
    rgb[((y + row) * width + x) * 3 + i % (n * 3)]
  })
  guard @edit.NoiseSample::new(sample) is Some(noise) else {
    fail("no usable flat tiles")
  }
  let result = FixedArray::make(rgb.length(), 0.0F)
  let capture = fn(
    row : FixedArray[Float],
    len : Int32,
    x : Double,
    y : Double,
    _dx : Double,
    _dy : Double,
  ) {
    if len == width && x == 0.5 && y >= 0.0 && y < height.to_double() {
      row.blit_to(result, len=width * 3, dst_offset=y.to_int() * width * 3)
    }
  }
  let photo = @edit.Photo::new(width, height, noise~, to_linear=capture)
  let renderer = @edit.Renderer::new(
    photo,
    @edit.Analysis::new(scene, photo),
    scene,
    width,
    height,
  )
  ignore(
    renderer.render({
      ..@edit.Edits::new(),
      noise: strength,
      color_noise: strength,
    }),
  )
  result
}

///|
async fn main {
  guard @env.args()[1:] is [input, output, mode] else {
    fail("expected input.dng output.ppm mode")
  }
  let raw = @dng.decode(@fs.read_binary(input))
  let m = raw.linearize()
  let (w, h) = (m.width, m.height)
  guard w == 256 && h == 256 && raw.meta.cfa_plane_color == [0, 1, 2] else {
    fail("expected a 256 by 256 Bayer test crop in RGB plane order")
  }
  match mode {
    "raw" => clean(m, raw.meta.hints.noise_profile)
    "estimate" => clean(m, [])
    "none" | "edit" | "edit0" => ()
    _ => fail("mode: none raw estimate edit edit0")
  }
  let data = FixedArray::make(w * h * 3, 0.0F)
  for y in 0..<h {
    for x in 0..<w {
      let (r, g, b) = m.bilinear(x, y).unwrap()
      let i = 3 * (y * w + x)
      data[i] = Float::from_double(r)
      data[i + 1] = Float::from_double(g)
      data[i + 2] = Float::from_double(b)
    }
  }
  let rgb = match mode {
    "edit" => editor(data, w, h, 50.0)
    "edit0" => editor(data, w, h, 0.0)
    _ => data
  }
  let ppm = @buffer.Buffer()
  ppm.write_string_utf8("P6\n\{w} \{h}\n65535\n")
  for v in rgb {
    let code = (v.clamp(min=0.0F, max=1.0F) * 65535.0F + 0.5F).to_int()
    ppm.write_byte((code >> 8).to_byte())
    ppm.write_byte((code & 255).to_byte())
  }
  @fs.write_binary(output, ppm.to_bytes(), create_mode=CreateNew)
}

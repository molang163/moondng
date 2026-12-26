///|
/// Renders a Modular frame. XYB and floating-point color channels are
/// expanded before restoration, features, resampling or blending.
pub fn render_modular(
  frame : IndexedFrame,
  cache : RenderCache,
  region : Region,
) -> ImageWithRegion raise @bitstream.JxlError {
  let image_header = frame.image_header()
  let frame_header = frame.header()
  let tracker = frame.alloc_tracker()
  let xyb_encoded = image_header.metadata.xyb_encoded
  let lf_global = match cache.lf_global {
    Some(x) => x
    None => {
      guard frame.try_parse_lf_global() is Some(lf_global) else {
        raise incomplete_frame()
      }
      cache.lf_global = Some(lf_global)
      lf_global
    }
  }
  let gmodular = lf_global.gmodular.try_clone()
  let modular_region = compute_modular_region(
    frame_header, gmodular, region, false,
  )
  let modular_image = gmodular.modular.image_mut().unwrap()
  let groups = modular_image.prepare_groups(frame.pass_shifts())
  let lf_group_image = groups.lf_groups
  let pass_group_image = groups.pass_groups
  let mut result : @bitstream.JxlError? = None
  // Decode
  ignore(
    load_lf_groups(
      frame,
      lf_global,
      cache.lf_groups,
      lf_group_image,
      modular_region.downsample(3),
    ),
  ) catch {
    e => result = Some(e)
  }
  let group_dim = frame_header.group_dim()
  let groups_per_row = frame_header.groups_per_row()
  for pass_idx, pass_image in pass_group_image {
    for group_idx, modular in pass_image {
      let group_x = group_idx % groups_per_row
      let group_y = group_idx / groups_per_row
      let group_region : Region = {
        left: group_x * group_dim,
        top: group_y * group_dim,
        width: group_dim,
        height: group_dim,
      }
      if group_region.intersection(modular_region).is_empty() {
        continue
      }
      let bitstream = frame.pass_group_bitstream(pass_idx, group_idx) catch {
        e => {
          result = Some(e)
          continue
        }
      }
      guard bitstream is Some(bitstream) else { continue }
      let allow_partial = bitstream.partial
      let global_ma_config = gmodular.ma_config
      @frame.decode_pass_group_modular(
        bitstream.bitstream,
        frame_header,
        global_ma_config,
        pass_idx,
        group_idx,
        modular,
        allow_partial,
        tracker,
      ) catch {
        e => if !allow_partial { result = Some(e) }
      }
    }
  }
  if result is Some(e) {
    raise e
  }
  // Inverse Modular transform
  ignore(modular_image.prepare_subimage().finish())
  let fb = ImageWithRegion::new(frame_header.encoded_color_channels(), tracker)
  fb.extend_from_gmodular(gmodular)
  if xyb_encoded {
    // Dequant XYB
    fb.convert_modular_xyb(lf_global.lf_dequant)
  } else if image_header.metadata.bit_depth is FloatSample(..) {
    // ISO/IEC 18181-1 D.3.5. Apply the float interpretation after the
    // inverse Modular transforms in every frame, including reference and
    // LF frames. Check the decoded inputs before a filter can hide a NaN.
    let depth = image_header.metadata.bit_depth
    for c in 0..<fb.color_channels {
      guard fb.buffer[c] is I32(grid) else {
        raise @bitstream.Render("ExpectedModularChannel")
      }
      let dst = @grid.Grid::with_alloc_tracker(
        grid.width(),
        grid.height(),
        0.0F,
        tracker,
      )
      let values = dst.buf()
      for i, code in grid.buf() {
        let value = depth.parse_integer_sample(code)
        guard value.is_finite() else { raise @bitstream.InvalidFloat }
        values[i] = value
      }
      fb.buffer[c] = F32(dst)
    }
  }
  fb
}

///|
pub fn compute_modular_region(
  frame_header : @frame.FrameHeader,
  gmodular : @frame.GlobalModular,
  region : Region,
  is_lf : Bool,
) -> Region {
  if gmodular.modular.has_palette() || gmodular.modular.has_squeeze() {
    let mut width = frame_header.color_sample_width()
    let mut height = frame_header.color_sample_height()
    if is_lf {
      width = (width + 7) / 8
      height = (height + 7) / 8
    }
    let width = max_int(width, region.width + region.left)
    let height = max_int(height, region.height + region.top)
    Region::with_size(width, height)
  } else {
    region
  }
}

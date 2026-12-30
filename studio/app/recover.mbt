// SPDX-License-Identifier: Apache-2.0

///|
let restore_curve : Ref[() -> Unit] = Ref(() => ())

///|
let processing_size : Ref[String] = Ref("")

///|
fn processing(size : String) -> Unit {
  processing_size.val = size
  store_processing(size)
}

///|
fn recover_camera() -> Unit {
  if camera.offered && camera.picture.lost_picture() {
    (camera.restore)()
  }
}

///|
/// Reload only the missing layers, preserving zoom, history and selection.
/// A full overview refresh already repaints the histogram and visible curve.
fn recover_view(interrupted~ : Bool = false) -> Unit {
  recover_camera()
  if !view.ready {
    return
  }
  let base = view.base_area is Some(_) && view.base.lost_picture()
  let detail = !view.fit &&
    view.detail_area is Some(_) &&
    view.detail.lost_picture()
  if !base && !interrupted {
    let chart = by_id("histogram")
    if chart.empty_bitmap() {
      draw_histogram(chart)
    }
    (restore_curve.val)()
  }
  if interrupted {
    view.redraw()
  } else if base || detail {
    view.want_base = view.want_base || base
    view.want_detail = view.want_detail || detail
    view.draft = false
    view.pump()
  }
}

///|
fn recover_screen() -> Unit {
  if exporter.running {
    return
  }
  if app.current is None {
    hero.recover()
  } else {
    recover_strip()
    recover_view()
    if inspection.val is Some(v) {
      v.recover()
    }
  }
}

///|
/// Safari may discard the backing stores without firing contextlost. The
/// visibility and page-cache events often arrive together on foregrounding.
fn watch_screen() -> Unit {
  let doc = window().get("document")
  let scheduled = Ref(false)
  fn check_screen(_ : Js) {
    if scheduled.val || doc.flag("hidden") {
      return
    }
    scheduled.val = true
    next_frame(() => {
      scheduled.val = false
      if !doc.flag("hidden") {
        recover_screen()
      }
    })
  }
  doc.on("visibilitychange", check_screen)
  // A normal navigation is not a crash. Back can resume a suspended job.
  window().on("pagehide", _ => store_processing(""))
  window().on("pageshow", event => {
    if event.flag("persisted") {
      store_processing(processing_size.val)
    }
    check_screen(event)
  })
}

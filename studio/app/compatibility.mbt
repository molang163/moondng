// SPDX-License-Identifier: Apache-2.0

///|
/// The same tag may have several different problems. Match common parser
/// messages first, then the DNG requirements for this particular field.
fn issue_summary(field : String, message : String) -> String {
  if !app.chinese {
    return message
  }
  match message {
    "duplicate tag, using the last entry" =>
      "标签重复，已采用最后一项"
    "ignoring unexpected nonzero Exif NextIFD" =>
      "已忽略异常的 Exif 后续目录指针"
    "ignoring NextIFD inside a numeric tag value" =>
      "后续目录指针落在数值标签内，已忽略该指针"
    "zero over zero, using the default 0 EV" =>
      "基准曝光写成了 0/0，已采用默认值 0 EV"
    "expected RATIONAL, read SRATIONAL" =>
      "拍摄参数类型不标准，已按有符号分数读取"
    "expected DOUBLE, read rational noise coefficients" =>
      "噪声参数类型不标准，已按分数读取"
    "zero denominator in tag 50738" =>
      "抗混叠强度分母为零，已采用默认值 1"
    "expected BYTE, using 16 UNDEFINED bytes" =>
      "摘要类型不标准，已按 16 字节读取"
    "extra version bytes, using the first four" =>
      "版本号含多余字节，已读取前四个字节"
    "empty tag, treating it as absent" => "已忽略空标签"
    "reset value scales at zero saturation to 1" =>
      "已修正色彩表中灰色的亮度倍率"
    _ =>
      match field {
        "DNGVersion" => "以下功能在更高版本中引入"
        "DNGBackwardVersion" =>
          "声明的最低版本偏低，旧软件可能无法读取主图"
        "Orientation" =>
          "方向信息缺失、未知或格式有误。可在「裁剪」中设置画面方向"
        "UniqueCameraModel" => "相机型号标识缺失或格式有误"
        "ColorMatrix1" => "彩色相机配置缺少颜色矩阵"
        "SemanticName" => "语义蒙版名称缺失或格式有误"
        "EnhanceParams" => "增强图处理参数缺失或格式有误"
        "PhotometricInterpretation" => "附图的颜色类型与用途不符"
        "BlackLevel" => "有遮光像素，缺少黑电平估计值"
        "GPSLatitude" => "纬度无效，已忽略"
        "GPSLongitude" => "经度无效，已忽略"
        "ExposureTime" => "曝光时间无效，已忽略"
        "FNumber" => "光圈值无效，已忽略"
        _ => "元数据格式异常"
      }
  }
}

///|
fn show_compatibility(panel : Js, report : Json) -> Unit {
  let issues = entries(report, "issues")
  let title = say("兼容性", "Compatibility")
  let count = issues.length()
  panel.add(
    item(
      "h3",
      if count == 0 {
        title
      } else {
        title + " · " + say("\{count} 项提示", "\{count} notices")
      },
    ),
  )
  let groups : Map[String, Js] = Map([])
  for issue in issues {
    let field = text_of(issue, "field")
    let message = text_of(issue, "message")
    let summary = issue_summary(field, message)
    if !groups.contains(summary) {
      let group = item("p", summary, css="warning")
      panel.add(group)
      groups[summary] = group
    }
    groups[summary].add(
      item("small", if app.chinese { field + " · " + message } else { field }),
    )
  }
  let versions = create("dl", "")
  panel.add(versions)
  detail_row(versions, "DNG", text_of(report, "file_version"))
  let fallback = if field_of(report, "backward_version_explicit") is False {
    say("（默认）", " (default)")
  } else {
    ""
  }
  detail_row(
    versions,
    say("兼容版本", "Backward version"),
    text_of(report, "backward_version") + fallback,
  )
  detail_row(
    versions,
    say("实际最低版本", "Minimum reader"),
    text_of(report, "minimum_reader"),
  )
  for requirement in entries(report, "requirements") {
    let feature = match text_of(requirement, "feature") {
      "masked pixels" => say("遮光像素", "Masked pixels")
      "floating-point samples" => say("浮点采样", "Floating-point samples")
      "lossy JPEG" => say("有损 JPEG", "Lossy JPEG")
      name => name
    }
    detail_row(versions, feature, text_of(requirement, "version"))
  }
}

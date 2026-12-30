// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let rdf_ns = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

///|
let camera_ns = "http://ns.adobe.com/camera-raw-settings/1.0/"

///|
let recipe_ns = "https://github.com/molang163/moondng/ns/1.0/"

///|
let blank_xmp =
  $|<?xpacket begin="\{'\u{FEFF}'}" id="W5M0MpCehiHzreSzNTczkc9d"?>
  #|<x:xmpmeta xmlns:x="adobe:ns:meta/">
  #| <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  #|  <rdf:Description rdf:about=""/>
  #| </rdf:RDF>
  #|</x:xmpmeta>
  #|<?xpacket end="w"?>

///|
// Keep all text outside the selected RDF properties verbatim. Flattening
// the whole packet into a key/value map would lose localized strings,
// arrays, camera profiles, edit history and private namespaces.
priv struct XmlAttr {
  start : Int32
  end : Int32
  name : String
  value : String
}

///|
priv struct XmlTag {
  name : String
  attrs : Array[XmlAttr]
  close : Int32
  empty : Bool
}

///|
priv struct PacketReader {
  text : String
  mut pos : Int32
}

///|
fn PacketReader::advance_until(
  self : PacketReader,
  stop : StringView,
) -> Int32 raise @dng.DngError {
  let start = self.pos
  guard self.text[start:].find(stop) is Some(n) else {
    raise @dng.Invalid("unfinished XMP markup")
  }
  self.pos = start + n + stop.length()
  start + n
}

///|
fn PacketReader::space(self : PacketReader) -> Unit {
  let s = self.text
  while self.pos < s.length() && s[self.pos] is (9 | 10 | 13 | 32) {
    self.pos += 1
  }
}

///|
fn PacketReader::name(self : PacketReader) -> String raise @dng.DngError {
  let s = self.text
  let start = self.pos
  while self.pos < s.length() &&
        !(s[self.pos] is (9 | 10 | 13 | 32 | 47 | 61 | 62)) {
    self.pos += 1
  }
  guard start < self.pos else { raise @dng.Invalid("missing XMP name") }
  s[start:self.pos].to_owned()
}

///|
fn PacketReader::tag(self : PacketReader) -> XmlTag raise @dng.DngError {
  let s = self.text
  let name = self.name()
  let attrs = []
  for ;; {
    let start = self.pos
    self.space()
    let close = self.pos
    let empty = s[close:].has_prefix("/>")
    if empty || s[close:].has_prefix(">") {
      self.pos += if empty { 2 } else { 1 }
      return { name, attrs, close, empty, }
    }
    let key = self.name()
    self.space()
    guard s[self.pos:].has_prefix("=") else {
      raise @dng.Invalid("invalid XMP attribute")
    }
    self.pos += 1
    self.space()
    guard self.pos < s.length() && s[self.pos] is (34 | 39) else {
      raise @dng.Invalid("unquoted XMP attribute")
    }
    let quote = s[self.pos:self.pos + 1]
    self.pos += 1
    let at = self.pos
    let end = self.advance_until(quote)
    attrs.push(XmlAttr::{
      start,
      end: self.pos,
      name: key,
      value: s[at:end].to_owned(),
    })
  }
}

///|
// Expand references once in namespace bindings and property values we
// read. Keep the original declarations and unrelated XMP text untouched.
fn xml_value(value : String) -> String raise @dng.DngError {
  if !value.contains("&") {
    return value
  }
  let invalid = @dng.Invalid("invalid XMP character reference")
  fn numeric(digits : StringView, radix : Int32) -> Char raise @dng.DngError {
    let n = @string.parse_int(digits, radix~) catch { _ => raise invalid }
    guard n is (9 | 10 | 13 | 32..<=0xfffd | 0x10000..<=0x10ffff) &&
      n.to_char() is Some(c) else {
      raise invalid
    }
    c
  }
  let out = StringBuilder()
  let mut rest = value[:]
  while rest.split_once("&") is Some((prefix, after)) {
    out.write_stringview(prefix)
    let (c, tail) = lexmatch after with longest {
      (re"^#x" + (re"[0-9A-Fa-f]+" as digits) + re";", after=tail) =>
        (numeric(digits, 16), tail)
      (re"^#" + (re"[0-9]+" as digits) + re";", after=tail) =>
        (numeric(digits, 10), tail)
      (re"^amp;", after=tail) => ('&', tail)
      (re"^quot;", after=tail) => ('"', tail)
      (re"^apos;", after=tail) => ('\'', tail)
      (re"^lt;", after=tail) => ('<', tail)
      (re"^gt;", after=tail) => ('>', tail)
      _ => raise invalid
    }
    out.write_char(c)
    rest = tail
  }
  out.write_stringview(rest)
  out.to_string()
}

///|
fn qualified(
  name : String,
  ns : Map[String, String],
  attribute~ : Bool = false,
) -> (String, String) {
  match name.split_once(":") {
    Some((prefix, key)) =>
      (ns.get(prefix.to_owned()).unwrap_or(""), key.to_owned())
    None => (if attribute { "" } else { ns.get("").unwrap_or("") }, name)
  }
}

///|
fn settings_attributes(
  ns : Map[String, String],
  props : Map[String, String],
  recipe : String,
) -> String {
  let out = StringBuilder()
  fn prefix(base : String, uri : String) -> String {
    for key, value in ns {
      if !key.is_empty() && value == uri {
        return key
      }
    }
    let mut key = base
    while ns.contains(key) {
      key += "_"
    }
    out.write_string(" xmlns:\{key}=\"\{uri}\"")
    key
  }
  let crs = prefix("crs", camera_ns)
  let md = prefix("moondng", recipe_ns)
  // Only numeric values, fixed keywords and Base64 enter the attributes.
  for key, value in props {
    out.write_string(" \{crs}:\{key}=\"\{value}\"")
  }
  out.write_string(" \{md}:Edits=\"\{recipe}\"")
  out.to_string()
}

///|
priv struct XmlElement {
  name : String
  ns : Map[String, String]
  rdf : Bool
  description : Bool
  start : Int32
  content : Int32
  remove : Bool
  value : StringBuilder?
}

///|
// Walk the top-level RDF descriptions. Replace both attribute and element
// forms, never properties under a nested Look, mask or saved snapshot.
// Prefixes are local to an element and need not be "rdf" or "crs".
fn xmp_settings(
  packet : BytesView,
  edits : @edit.Edits?,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
  expected? : @edit.Edits,
  remove_edits~ : Bool = false,
) -> (String, String?) raise @dng.DngError {
  let text = if packet.is_empty() {
    blank_xmp
  } else {
    @utf8.decode(packet, ignore_bom=false) catch {
      _ => raise @dng.Unsupported("editing XMP requires UTF-8")
    }
  }
  let reader = PacketReader::{ text, pos: 0, }
  let stack : Array[XmlElement] = []
  let out = StringBuilder()
  let mut cursor = 0
  let mut inserted = false
  let mut found = None
  let rewriting = edits is Some(_) || remove_edits
  let settings = match (edits, expected) {
    (Some(e), _) | (_, Some(e)) => camera_raw(e)
    _ => Map([])
  }
  let required = if expected is Some(_) { settings.copy() } else { Map([]) }
  let recipe = match edits {
    Some(e) => @base64.encode(recipe_bytes(e, sampling))
    None => ""
  }
  fn managed(uri : String, key : String) -> Bool {
    if remove_edits && uri == camera_ns {
      // A reset also removes active settings not written by moondng
      // (older process versions, crops, curves and local corrections).
      // Preserve camera/profile identity and saved, inactive snapshots.
      return !(key
        is ("RawFileName"
        | "CameraProfile"
        | "CameraProfileDigest"
        | "CameraModelRestriction"
        | "Snapshots"
        | "Version"
        | "AlreadyApplied"))
    }
    (uri == recipe_ns && key == "Edits") ||
    (
      uri == camera_ns &&
      (settings.contains(key) || key is ("Temperature" | "Tint" | "AutoTone"))
    )
  }
  // Read the private recipe, and check the corresponding Camera Raw fields
  // only when verifying a saved copy. Unrelated properties can be structured.
  fn reading(uri : String, key : String) -> Bool {
    !rewriting && (uri == recipe_ns || expected is Some(_)) && managed(uri, key)
  }
  fn read_property(
    uri : String,
    key : String,
    value : String,
  ) -> Unit raise @dng.DngError {
    if uri == recipe_ns {
      if found is Some(_) {
        raise @dng.Invalid("duplicate moondng XMP recipe")
      }
      found = Some(value)
    } else {
      guard required.get(key) is Some(want) && value == want else {
        raise @dng.Invalid("mismatched Camera Raw setting: \{key}")
      }
      required.remove(key)
    }
  }
  fn replace(start : Int32, end : Int32, value : String) -> Unit {
    out.write_stringview(text[cursor:start])
    out.write_string(value)
    cursor = end
  }
  fn finish(el : XmlElement, end : Int32) -> Unit raise @dng.DngError {
    // An empty RDF container is a valid packet. Only add a description if
    // it is genuinely empty, keeping the wrapper and its namespace bindings.
    if el.rdf &&
      !inserted &&
      edits is Some(_) &&
      text[el.content:end].trim().is_empty() {
      let attrs = settings_attributes(Map([]), settings, recipe)
      let desc = "<rdf:Description xmlns:rdf=\"\{rdf_ns}\" rdf:about=\"\"\{attrs}/>"
      if end == reader.pos {
        replace(end - 2, end, ">\{desc}</\{el.name}>")
      } else {
        replace(end, end, desc)
      }
      inserted = true
    }
    if el.value is Some(value) {
      let (uri, key) = qualified(el.name, el.ns)
      read_property(uri, key, value.to_string().trim().to_owned())
    }
    if el.remove {
      replace(el.start, reader.pos, "")
    }
  }
  while reader.pos < text.length() {
    guard text[reader.pos:].find("<") is Some(offset) else { break }
    let start = reader.pos + offset
    // Collect only direct character data. References are expanded in plain
    // text, never in CDATA. Comments and processing instructions add no text.
    let value = match stack.last() {
      Some(el) => el.value
      None => None
    }
    if value is Some(buf) && offset > 0 {
      buf.write_string(xml_value(text[reader.pos:start].to_owned()))
    }
    reader.pos = start + 1
    let tail = text[reader.pos:]
    if tail.has_prefix("?") {
      ignore(reader.advance_until("?>"))
      continue
    }
    if tail.has_prefix("!--") {
      ignore(reader.advance_until("-->"))
      continue
    }
    if tail.has_prefix("![CDATA[") {
      let content = reader.pos + "![CDATA[".length()
      let end = reader.advance_until("]]>")
      if value is Some(buf) {
        buf.write_stringview(text[content:end])
      }
      continue
    }
    guard !tail.has_prefix("!") else {
      raise @dng.Unsupported("unsupported XMP declaration")
    }
    if tail.has_prefix("/") {
      reader.pos += 1
      let name = reader.name()
      reader.space()
      guard text[reader.pos:].has_prefix(">") &&
        stack.pop() is Some(el) &&
        el.name == name else {
        raise @dng.Invalid("unmatched XMP closing tag")
      }
      reader.pos += 1
      finish(el, start)
      continue
    }
    if value is Some(_) {
      raise @dng.Invalid("nested element in simple XMP property")
    }
    let tag = reader.tag()
    let parent = stack.last()
    let ns = match parent {
      Some(el) => el.ns.copy()
      None => Map([])
    }
    for attr in tag.attrs {
      if attr.name.has_prefix("xmlns:") {
        ns[attr.name[6:].to_owned()] = xml_value(attr.value)
      } else if attr.name == "xmlns" {
        ns[""] = xml_value(attr.value)
      }
    }
    let (uri, key) = qualified(tag.name, ns)
    let rdf = uri == rdf_ns && key == "RDF" && stack.length() <= 1
    let description = uri == rdf_ns &&
      key == "Description" &&
      parent is Some({ rdf: true, .. })
    let property = parent is Some({ description: true, .. })
    let content = reader.pos
    let el = XmlElement::{
      name: tag.name,
      ns,
      rdf,
      description,
      start,
      content,
      remove: rewriting && property && managed(uri, key),
      value: if property && reading(uri, key) {
        Some(StringBuilder())
      } else {
        None
      },
    }
    if description {
      for attr in tag.attrs {
        let (uri, key) = qualified(attr.name, ns, attribute=true)
        if reading(uri, key) {
          read_property(uri, key, xml_value(attr.value))
        }
        if rewriting && managed(uri, key) {
          replace(attr.start, attr.end, "")
        }
      }
      if !inserted && edits is Some(_) {
        replace(tag.close, tag.close, settings_attributes(ns, settings, recipe))
        inserted = true
      }
    }
    if tag.empty {
      finish(el, content)
    } else {
      stack.push(el)
    }
  }
  guard stack.is_empty() && (inserted || edits is None) else {
    raise @dng.Invalid("incomplete XMP packet or missing RDF description")
  }
  if !required.is_empty() {
    raise @dng.Invalid("missing Camera Raw settings")
  }
  out.write_stringview(text[cursor:])
  (out.to_string(), found)
}

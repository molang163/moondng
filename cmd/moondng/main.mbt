// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let help =
  #|moondng — read Bayer DNG files
  #|
  #|  moondng info INPUT.dng
  #|  moondng raw INPUT.dng OUTPUT.raw
  #|
  #|info writes JSON. raw writes uncropped little-endian uint16 sensor values.
  #|Existing files are never overwritten.

///|
async fn read_input(path : String) -> Bytes {
  guard @fs.file_size(path) <= 536870912L else {
    fail("input exceeds the 512 MiB CLI limit")
  }
  @fs.read_binary(path)
}

///|
async fn save(path : String, data : Bytes) -> Unit {
  // Request exclusive creation from the OS, even when paths differ by symlink.
  let file = @fs.open(path, mode=WriteOnly, create_mode=CreateNew)
  defer file.close()
  file.write(data)
}

///|
async fn run(args : ArrayView[String]) -> Unit {
  match args {
    ["--help"] | ["-h"] => println(help)
    ["info", path] => {
      let info = @dng.inspect_dng(read_input(path))
      println(ToJson::to_json(info).stringify(indent=2))
    }
    ["raw", path, output] => {
      let raw = @dng.decode(read_input(path))
      save(output, raw.to_le_bytes())
    }
    _ => {
      @stdio.stderr.text.write("\{help}\n")
      @env.exit(2)
    }
  }
}

///|
async fn main {
  run(@env.args()[1:]) catch {
    e => {
      @stdio.stderr.text.write("moondng: \{e}\n")
      @env.exit(1)
    }
  }
}
